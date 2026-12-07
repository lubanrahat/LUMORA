//
//  LargeFileFinderView.swift
//  LUMORA
//
//  Finds the biggest files in chosen folders using real sizes from the file
//  system. Nothing is selected automatically; removal goes to the Trash.
//

import SwiftUI
import AppKit
import Combine
import os

@MainActor
final class LargeFileModel: ObservableObject {
    enum Phase: Equatable { case idle, scanning, results }
    enum SortOrder: String, CaseIterable, Identifiable {
        case size, name, modified
        var id: String { rawValue }
        var title: String {
            switch self {
            case .size: return "Largest first"
            case .name: return "Name"
            case .modified: return "Newest first"
            }
        }
    }

    @Published var roots: [URL] = LargeFileModel.defaultRoots()
    @Published var minSize: Int64 = 100_000_000
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var files: [FileEntry] = []
    @Published var selected: Set<String> = []
    @Published var search = ""
    @Published var sortOrder: SortOrder = .size
    @Published var progress = ScanProgress.phase("Ready")
    @Published private(set) var inaccessible = 0
    @Published private(set) var limitReached = false
    @Published private(set) var isCleaning = false
    @Published var showConfirmation = false
    @Published var lastReport: CleanupReport?
    @Published private(set) var volume = DiskInfo.mainVolume()

    private var scanTask: Task<Void, Never>?
    private var currentSession: String?

    static func defaultRoots() -> [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return ["Downloads", "Desktop", "Documents", "Movies", "Pictures", "Music"]
            .map { home.appendingPathComponent($0, isDirectory: true) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    var filteredFiles: [FileEntry] {
        let needle = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var result = files.filter { needle.isEmpty || $0.name.lowercased().contains(needle) || $0.path.lowercased().contains(needle) }
        switch sortOrder {
        case .size:
            result.sort { $0.size > $1.size }
        case .name:
            result.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .modified:
            result.sort { ($0.modified ?? .distantPast) > ($1.modified ?? .distantPast) }
        }
        return result
    }

    var selectedFiles: [FileEntry] { files.filter { selected.contains($0.path) } }
    var selectedBytes: Int64 { selectedFiles.reduce(0) { $0 + $1.size } }
    var totalBytes: Int64 { files.reduce(0) { $0 + $1.size } }

    var typeSummary: [(String, Int64)] {
        var totals: [String: Int64] = [:]
        for file in files {
            let key = file.url.pathExtension.isEmpty ? (file.contentType ?? "Other") : file.url.pathExtension.uppercased()
            totals[key, default: 0] += file.size
        }
        return totals.sorted { $0.value > $1.value }.prefix(5).map { ($0.key, $0.value) }
    }

    func addRoot() {
        let panel = NSOpenPanel()
        panel.title = "Choose a folder to search for large files"
        panel.prompt = "Add Folder"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = false
        if panel.runModal() == .OK {
            for url in panel.urls where !roots.contains(where: { $0.standardizedFileURL == url.standardizedFileURL }) {
                roots.append(url)
            }
        }
    }

    func removeRoot(_ url: URL) {
        roots.removeAll { $0.standardizedFileURL == url.standardizedFileURL }
    }

    func scan(settings: SettingsStore, exclusions: [String], scanStore: ScanStore) {
        guard !roots.isEmpty else { return }
        scanTask?.cancel()
        phase = .scanning
        files = []
        selected = []
        limitReached = false
        inaccessible = 0
        lastReport = nil
        volume = DiskInfo.mainVolume()
        progress = .phase("Preparing scan")
        let session = try? scanStore.startSession(kind: .largeFiles, note: "Minimum size \(Format.bytes(minSize))")
        currentSession = session

        scanTask = Task { [weak self] in
            guard let self else { return }
            let rootsSnapshot = self.roots.map { $0.standardizedFileURL }
            let minimum = max(self.minSize, 1)
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try FileScanner.scan(
                        options: FileScanOptions(
                            roots: rootsSnapshot,
                            minSize: minimum,
                            skipHidden: true,
                            skipPackages: true,
                            maxItems: 200_000,
                            exclusions: exclusions,
                            includeDirectories: false
                        )
                    ) { [weak self] progress in
                        Task { @MainActor [weak self] in self?.progress = progress }
                    }
                }.value
                guard !Task.isCancelled else { return }
                self.files = result.files.sorted { $0.size > $1.size }
                self.inaccessible = result.inaccessible
                self.limitReached = result.limitReached
                self.phase = .results
                self.volume = DiskInfo.mainVolume()
                self.progress = ScanProgress(
                    phase: "Scan complete",
                    itemsScanned: result.files.count,
                    bytesFound: result.files.reduce(0) { $0 + $1.size },
                    fraction: 1
                )
                if let session {
                    try? scanStore.finishSession(
                        id: session,
                        status: .completed,
                        itemsFound: result.files.count,
                        bytesFound: result.files.reduce(0) { $0 + $1.size },
                        note: result.limitReached ? "File limit reached" : nil
                    )
                    let records = result.files.prefix(250).map { file in
                        ScanResultRecord(
                            id: UUID().uuidString,
                            sessionID: session,
                            category: .storage,
                            title: file.name,
                            detail: file.kind,
                            path: file.path,
                            sizeBytes: file.size,
                            risk: .medium,
                            actionable: false
                        )
                    }
                    try? scanStore.addResults(Array(records), sessionID: session)
                }
            } catch is CancellationError {
                if let session {
                    try? scanStore.finishSession(id: session, status: .cancelled, itemsFound: 0, bytesFound: 0)
                }
                if self.phase == .scanning { self.phase = .idle }
            } catch {
                if let session {
                    try? scanStore.finishSession(id: session, status: .failed, itemsFound: 0, bytesFound: 0, note: error.localizedDescription)
                }
                self.phase = .idle
                self.progress = .phase("Scan failed")
                AppLog.scanner.error("Large file scan failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func cancelScan() {
        scanTask?.cancel()
        scanTask = nil
        phase = .idle
        progress = .phase("Scan cancelled")
    }

    func toggle(_ file: FileEntry) {
        if selected.contains(file.path) { selected.remove(file.path) } else { selected.insert(file.path) }
    }

    func selectAll() { selected = Set(files.map(\.path)) }
    func deselectAll() { selected.removeAll() }

    func requestClean(settings: SettingsStore) {
        guard !selected.isEmpty else { return }
        if settings.confirmBeforeCleaning { showConfirmation = true } else { performClean(settings: settings, scanStore: nil, activity: nil, appState: nil) }
    }

    func performClean(settings: SettingsStore, scanStore: ScanStore?, activity: ActivityCenter?, appState: AppState?) {
        guard !selected.isEmpty, !isCleaning else { return }
        let targets = selectedFiles
        let rootsSnapshot = roots.map { $0.standardizedFileURL }
        let session = currentSession
        isCleaning = true
        Task {
            let report = await Task.detached(priority: .userInitiated) {
                CleanupEngine.trash(
                    targets.map(\.url),
                    allowedRoots: rootsSnapshot,
                    allowPersonalData: true
                )
            }.value
            let failed = Set(report.failures.map(\.path))
            self.files.removeAll { path in targets.contains(where: { $0.path == path.path }) && !failed.contains(path.path) }
            self.selected = failed
            self.lastReport = report
            self.isCleaning = false
            self.volume = DiskInfo.mainVolume()
            self.progress = ScanProgress(
                phase: report.removedItems > 0 ? "Moved \(report.removedItems) file\(report.removedItems == 1 ? "" : "s") to the Trash" : "Nothing removed",
                itemsScanned: report.removedItems,
                bytesFound: report.freedBytes,
                fraction: 1
            )
            if let scanStore {
                try? scanStore.recordCleanup(
                    sessionID: session,
                    items: report.removedItems,
                    bytes: report.freedBytes,
                    status: report.succeeded ? .cleaned : .completed,
                    details: report.failures.prefix(20).map { "\($0.path): \($0.message)" }.joined(separator: "\n")
                )
            }
            activity?.log("cleanup", "Moved \(report.removedItems) large file\(report.removedItems == 1 ? "" : "s") to the Trash", details: "Recovered \(Format.bytes(report.freedBytes))")
            if report.removedItems > 0 {
                appState?.show(.success("Moved to Trash", message: "\(Format.bytes(report.freedBytes)) freed once the Trash is emptied."))
            }
        }
    }
}

struct LargeFileFinderView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var appState: AppState
    @StateObject private var model = LargeFileModel()

    var body: some View {
        ModulePage {
            ModuleHeader(
                "Large File Finder",
                subtitle: "See exactly which files take up the most space, then decide what to keep.",
                icon: "externaldrive.badge.exclamationmark"
            ) {
                if model.phase == .scanning {
                    Button("Cancel") { model.cancelScan() }
                        .buttonStyle(SecondaryActionButtonStyle(compact: true))
                } else {
                    Button {
                        model.scan(
                            settings: environment.settings,
                            exclusions: environment.exclusions.paths,
                            scanStore: environment.scanStore
                        )
                    } label: {
                        Label(model.phase == .results ? "Scan Again" : "Scan", systemImage: "magnifyingglass")
                    }
                    .buttonStyle(PrimaryActionButtonStyle(compact: true))
                    .disabled(model.roots.isEmpty)
                }
            }

            rootsCard

            if model.phase == .scanning {
                ProgressBanner(
                    message: model.progress.phase,
                    detail: model.progress.currentPath.map(Format.abbreviatedPath) ?? "\(Format.number(model.progress.itemsScanned)) files checked",
                    fraction: model.progress.fraction,
                    onCancel: { model.cancelScan() }
                )
            }

            if model.phase == .idle {
                EmptyStateView(
                    icon: "externaldrive.badge.exclamationmark",
                    title: "Find what is using space",
                    message: "LUMORA lists files larger than \(Format.bytes(model.minSize)) in the folders below. It never removes anything without your selection.",
                    actionTitle: "Scan for Large Files",
                    action: {
                        model.scan(
                            settings: environment.settings,
                            exclusions: environment.exclusions.paths,
                            scanStore: environment.scanStore
                        )
                    }
                )
                .lumoraCard()
            }

            if model.phase == .results {
                summary
                if model.limitReached {
                    InlineNotice(kind: .info, message: "LUMORA stopped after 200,000 files. Narrow the folders or raise the minimum size for a complete picture of one location.")
                }
                if model.inaccessible > 0 {
                    InlineNotice(kind: .warning, message: "\(model.inaccessible) locations could not be read. Grant access only if you want LUMORA to include them.")
                }
                if model.files.isEmpty {
                    EmptyStateView(
                        icon: "checkmark.seal",
                        title: "No large files found",
                        message: "Nothing above \(Format.bytes(model.minSize)) was found in the selected folders."
                    )
                    .lumoraCard()
                } else {
                    resultsCard
                }
            }
        }
        .confirmationDialog(
            "Move \(model.selected.count) file\(model.selected.count == 1 ? "" : "s") to the Trash?",
            isPresented: $model.showConfirmation,
            titleVisibility: .visible
        ) {
            Button("Move \(Format.bytes(model.selectedBytes)) to Trash") {
                model.performClean(
                    settings: environment.settings,
                    scanStore: environment.scanStore,
                    activity: environment.activity,
                    appState: appState
                )
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Files move to the Trash and can be restored until it is emptied. LUMORA does not delete personal files automatically.")
        }
    }

    private var rootsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(title: "Folders", subtitle: "The scan is limited to these locations")
            HStack(spacing: 8) {
                ForEach(model.roots, id: \.self) { root in
                    HStack(spacing: 5) {
                        Image(systemName: "folder").font(.system(size: 9))
                        Text(Format.abbreviatedPath(root.path)).font(.caption).lineLimit(1)
                        Button {
                            model.removeRoot(root)
                        } label: {
                            Image(systemName: "xmark.circle.fill").font(.system(size: 10))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Palette.fill))
                }
                Button {
                    model.addRoot()
                } label: {
                    Label("Add Folder", systemImage: "plus")
                }
                .buttonStyle(SecondaryActionButtonStyle(compact: true))
                Spacer()
                Stepper("Minimum \(Format.bytes(model.minSize))", value: $model.minSize, in: 1_000_000...20_000_000_000, step: 50_000_000)
                    .font(.caption)
                    .monospacedDigit()
            }
        }
        .lumoraCard()
    }

    private var summary: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 172), spacing: 12)], spacing: 12) {
            StatTile(
                title: "Large files",
                value: Format.number(model.files.count),
                detail: "Above \(Format.bytes(model.minSize))",
                symbol: "doc",
                tint: Palette.amber
            )
            StatTile(
                title: "Total size",
                value: Format.bytes(model.totalBytes),
                detail: "Across \(model.roots.count) folder\(model.roots.count == 1 ? "" : "s")",
                symbol: "internaldrive",
                tint: Palette.sky
            )
            StatTile(
                title: "Selected",
                value: Format.bytes(model.selectedBytes),
                detail: "\(model.selected.count) file\(model.selected.count == 1 ? "" : "s")",
                symbol: "checkmark.circle",
                tint: Palette.mint
            )
            StatTile(
                title: "Free space",
                value: Format.bytes(model.volume.availableBytes),
                detail: "\(Format.bytes(model.volume.importantAvailableBytes)) available for important use",
                symbol: "externaldrive.badge.checkmark",
                tint: Palette.cyan
            )
        }
    }

    private var resultsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle(title: "Files", subtitle: "You choose what moves to the Trash")
            HStack(spacing: 8) {
                SearchField(text: $model.search, placeholder: "Filter by name or path")
                    .frame(maxWidth: 300)
                Picker("Sort", selection: $model.sortOrder) {
                    ForEach(LargeFileModel.SortOrder.allCases) { order in
                        Text(order.title).tag(order)
                    }
                }
                .labelsHidden()
                .frame(width: 150)
                Spacer()
                Menu {
                    Button("Select All") { model.selectAll() }
                    Button("Deselect All") { model.deselectAll() }
                } label: {
                    Label("Selection", systemImage: "checklist")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                Button {
                    model.requestClean(settings: environment.settings)
                } label: {
                    if model.isCleaning {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Moving…")
                        }
                    } else {
                        Label("Move \(model.selected.count) to Trash", systemImage: "trash")
                    }
                }
                .buttonStyle(PrimaryActionButtonStyle(compact: true))
                .disabled(model.selected.isEmpty || model.isCleaning)
            }
            DividerLine()
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(model.filteredFiles) { file in
                        row(file)
                        DividerLine()
                    }
                }
            }
            .frame(maxHeight: 560)
        }
        .lumoraCard()
    }

    private func row(_ file: FileEntry) -> some View {
        let isSelected = model.selected.contains(file.path)
        return HStack(spacing: 11) {
            Button {
                model.toggle(file)
            } label: {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(isSelected ? Palette.accent : Palette.tertiaryText)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isSelected ? "Deselect \(file.name)" : "Select \(file.name)")

            Image(systemName: icon(for: file))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Palette.sky)
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 2) {
                Text(file.name)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(Format.abbreviatedPath(file.path))
                        .font(.caption2.monospaced())
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let type = file.contentType {
                        Text(type)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Spacer(minLength: 8)
            if let modified = file.modified {
                Text(Format.shortDate(modified))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            Text(Format.bytes(file.size))
                .font(.caption.weight(.semibold).monospacedDigit())
                .frame(width: 82, alignment: .trailing)
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([file.url])
            } label: {
                Image(systemName: "arrow.right.circle").font(.system(size: 12))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel("Reveal \(file.name) in Finder")
            Button {
                NSWorkspace.shared.open(file.url)
            } label: {
                Image(systemName: "arrow.up.forward.app").font(.system(size: 12))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel("Open \(file.name)")
        }
        .padding(.vertical, 7)
    }

    private func icon(for file: FileEntry) -> String {
        let ext = file.url.pathExtension.lowercased()
        switch ext {
        case "mov", "mp4", "mkv", "avi", "m4v": return "film"
        case "zip", "dmg", "pkg", "rar", "7z", "tar", "gz": return "archivebox"
        case "jpg", "jpeg", "png", "heic", "tiff", "raw", "psd": return "photo"
        case "pdf": return "doc.richtext"
        case "app": return "app"
        default: return "doc"
        }
    }
}
