//
//  DuplicateFinderView.swift
//  LUMORA
//
//  Exact duplicate review. Every group keeps at least one copy, and removal is
//  reversible through the Trash.
//

import SwiftUI
import AppKit
import Combine
import os

@MainActor
final class DuplicateFinderModel: ObservableObject {
    enum Phase: Equatable { case idle, scanning, results }

    @Published var roots: [URL] = DuplicateFinderModel.defaultRoots()
    @Published var minSize: Int64 = 1_048_576
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var result: DuplicateScanResult?
    @Published private(set) var keepers: [String: String] = [:]
    @Published var selected: Set<String> = []
    @Published var search = ""
    @Published var expandedGroups: Set<String> = []
    @Published var progress = ScanProgress.phase("Ready")
    @Published private(set) var isCleaning = false
    @Published var showConfirmation = false
    @Published var lastReport: CleanupReport?

    private var scanTask: Task<Void, Never>?
    private var currentSession: String?

    static func defaultRoots() -> [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return ["Desktop", "Documents", "Downloads", "Pictures"]
            .map { home.appendingPathComponent($0, isDirectory: true) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    var groups: [DuplicateGroup] {
        guard let result else { return [] }
        let needle = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return result.groups }
        return result.groups.filter { group in
            group.files.contains { $0.name.lowercased().contains(needle) || $0.path.lowercased().contains(needle) }
        }
    }

    var selectedFiles: [FileEntry] {
        guard let result else { return [] }
        return result.groups.flatMap { group in
            group.files.filter { selected.contains($0.path) }
        }
    }

    var selectedBytes: Int64 { selectedFiles.reduce(0) { $0 + $1.size } }

    var totalWasted: Int64 { result?.wastedBytes ?? 0 }

    func addRoot() {
        let panel = NSOpenPanel()
        panel.title = "Choose a folder to scan for duplicates"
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
        result = nil
        selected = []
        keepers = [:]
        lastReport = nil
        progress = .phase("Preparing duplicate scan")
        let session = try? scanStore.startSession(kind: .duplicateFinder, note: "Minimum size \(Format.bytes(minSize))")
        currentSession = session

        scanTask = Task { [weak self] in
            guard let self else { return }
            let rootsSnapshot = self.roots.map { $0.standardizedFileURL }
            let minimum = max(self.minSize, 1)
            do {
                let output = try await Task.detached(priority: .userInitiated) {
                    try DuplicateService.scan(
                        roots: rootsSnapshot,
                        minSize: minimum,
                        exclusions: exclusions
                    ) { [weak self] progress in
                        Task { @MainActor [weak self] in self?.progress = progress }
                    }
                }.value
                guard !Task.isCancelled else { return }
                self.result = output
                self.phase = .results
                self.expandedGroups = Set(output.groups.prefix(8).map(\.id))
                var newKeepers: [String: String] = [:]
                var newSelection: Set<String> = []
                for group in output.groups {
                    guard let keeper = group.files.first else { continue }
                    newKeepers[group.id] = keeper.path
                    newSelection.formUnion(group.files.dropFirst().map(\.path))
                }
                self.keepers = newKeepers
                self.selected = newSelection
                self.progress = ScanProgress(
                    phase: output.groups.isEmpty ? "No duplicates found" : "Scan complete",
                    itemsScanned: output.scannedFiles,
                    bytesFound: output.wastedBytes,
                    fraction: 1
                )
                if let session {
                    try? scanStore.finishSession(
                        id: session,
                        status: .completed,
                        itemsFound: output.duplicateFiles,
                        bytesFound: output.wastedBytes,
                        note: output.truncated ? "File limit reached" : nil
                    )
                    let records = output.groups.prefix(150).map { group in
                        ScanResultRecord(
                            id: UUID().uuidString,
                            sessionID: session,
                            category: .storage,
                            title: "\(group.files.count) copies of \(group.name)",
                            detail: group.files.map(\.path).joined(separator: "\n"),
                            path: group.files.first?.path,
                            sizeBytes: group.wastedBytes,
                            risk: .medium,
                            actionable: true
                        )
                    }
                    try? scanStore.addResults(Array(records), sessionID: session)
                }
                AppLog.scanner.info("Duplicate scan found \(output.groups.count, privacy: .public) groups")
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
                AppLog.scanner.error("Duplicate scan failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func cancelScan() {
        scanTask?.cancel()
        scanTask = nil
        phase = .idle
        progress = .phase("Scan cancelled")
    }

    // MARK: - Selection

    func isKeeper(_ file: FileEntry, in group: DuplicateGroup) -> Bool {
        keepers[group.id] == file.path
    }

    func setKeeper(_ file: FileEntry, in group: DuplicateGroup) {
        if let previous = keepers[group.id], previous != file.path {
            selected.insert(previous)
        }
        keepers[group.id] = file.path
        selected.remove(file.path)
    }

    func toggle(_ file: FileEntry, in group: DuplicateGroup) {
        guard !isKeeper(file, in: group) else { return }
        if selected.contains(file.path) {
            selected.remove(file.path)
        } else {
            selected.insert(file.path)
        }
    }

    func selectAllDuplicates() {
        guard let result else { return }
        selected = Set(result.groups.flatMap { group in
            group.files.filter { $0.path != keepers[group.id] }.map(\.path)
        })
    }

    func deselectAll() {
        selected.removeAll()
    }

    // MARK: - Clean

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
            let removed = Set(targets.map(\.path).filter { !failed.contains($0) })
            if var result = self.result {
                result.groups = result.groups.compactMap { group in
                    var updated = group
                    updated.files.removeAll { removed.contains($0.path) }
                    return updated.files.count > 1 ? updated : nil
                }
                self.result = result
            }
            self.selected = failed
            self.lastReport = report
            self.isCleaning = false
            self.progress = ScanProgress(
                phase: report.removedItems > 0 ? "Moved \(report.removedItems) duplicate\(report.removedItems == 1 ? "" : "s") to the Trash" : "Nothing removed",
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
            activity?.log(
                "cleanup",
                "Moved \(report.removedItems) duplicate file\(report.removedItems == 1 ? "" : "s") to the Trash",
                details: "Recovered \(Format.bytes(report.freedBytes))"
            )
            if report.removedItems > 0 {
                appState?.show(.success("Duplicates moved to Trash", message: "\(Format.bytes(report.freedBytes)) can be recovered until the Trash is emptied."))
            }
            if !report.failures.isEmpty {
                appState?.show(.warning("Some duplicates were not removed", message: "\(report.failures.count) file\(report.failures.count == 1 ? "" : "s") could not be moved."))
            }
        }
    }
}

struct DuplicateFinderView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var appState: AppState
    @StateObject private var model = DuplicateFinderModel()

    var body: some View {
        ModulePage {
            ModuleHeader(
                "Duplicate Finder",
                subtitle: "Byte-identical copies confirmed with SHA-256, never by name.",
                icon: "doc.on.doc"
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

            InlineNotice(
                kind: .info,
                message: "Every group keeps at least one copy. LUMORA compares file contents, so two files with the same name are not treated as duplicates unless their bytes match."
            )

            rootsCard

            if model.phase == .scanning {
                ProgressBanner(
                    message: model.progress.phase,
                    detail: "\(Format.number(model.progress.itemsScanned)) files · \(Format.bytes(model.progress.bytesFound))",
                    fraction: model.progress.fraction,
                    onCancel: { model.cancelScan() }
                )
            }

            if model.phase == .idle {
                EmptyStateView(
                    icon: "doc.on.doc",
                    title: "Find real duplicates",
                    message: "Choose the folders you care about, then scan. Only files at least \(Format.bytes(model.minSize)) are considered.",
                    actionTitle: "Scan for Duplicates",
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
                if let result = model.result, !result.groups.isEmpty {
                    resultsCard
                } else {
                    EmptyStateView(
                        icon: "checkmark.seal",
                        title: "No duplicates found",
                        message: "No byte-identical files larger than \(Format.bytes(model.minSize)) were found in the selected folders."
                    )
                    .lumoraCard()
                }
            }
        }
        .confirmationDialog(
            "Move \(model.selected.count) duplicate file\(model.selected.count == 1 ? "" : "s") to the Trash?",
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
            Text("The kept copy in each group is never removed. Everything else can be recovered from the Trash until it is emptied.")
        }
    }

    private var rootsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(title: "Folders", subtitle: "Only these locations are scanned")
            HStack(spacing: 8) {
                ForEach(model.roots, id: \.self) { root in
                    HStack(spacing: 5) {
                        Image(systemName: "folder")
                            .font(.system(size: 9))
                        Text(Format.abbreviatedPath(root.path))
                            .font(.caption)
                            .lineLimit(1)
                        Button {
                            model.removeRoot(root)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 10))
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
                Stepper(
                    "Minimum \(Format.bytes(model.minSize))",
                    value: $model.minSize,
                    in: 0...5_000_000_000,
                    step: 1_048_576
                )
                .font(.caption)
                .monospacedDigit()
            }
        }
        .lumoraCard()
    }

    private var summary: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 178), spacing: 12)], spacing: 12) {
            StatTile(
                title: "Files scanned",
                value: model.result.map { Format.number($0.scannedFiles) } ?? "—",
                detail: "\(model.roots.count) folder\(model.roots.count == 1 ? "" : "s")",
                symbol: "doc.text.magnifyingglass",
                tint: Palette.sky
            )
            StatTile(
                title: "Groups",
                value: model.result.map { Format.number($0.groups.count) } ?? "—",
                detail: "Byte-identical sets",
                symbol: "doc.on.doc",
                tint: Palette.violet
            )
            StatTile(
                title: "Reclaimable",
                value: Format.bytes(model.totalWasted),
                detail: "Keeping one copy per group",
                symbol: "arrow.down.circle",
                tint: Palette.mint
            )
            StatTile(
                title: "Selected",
                value: Format.bytes(model.selectedBytes),
                detail: "\(model.selected.count) file\(model.selected.count == 1 ? "" : "s")",
                symbol: "checkmark.circle",
                tint: Palette.cyan
            )
        }
    }

    private var resultsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle(title: "Duplicate groups", subtitle: "Largest reclaimable groups first")
            HStack(spacing: 8) {
                SearchField(text: $model.search, placeholder: "Filter by file name")
                    .frame(maxWidth: 300)
                Button("Select All Duplicates") { model.selectAllDuplicates() }
                    .buttonStyle(SecondaryActionButtonStyle(compact: true))
                Button("Deselect All") { model.deselectAll() }
                    .buttonStyle(SecondaryActionButtonStyle(compact: true))
                Spacer()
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
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(model.groups) { group in
                        groupCard(group)
                    }
                }
            }
            .frame(maxHeight: 620)
        }
        .lumoraCard()
    }

    private func groupCard(_ group: DuplicateGroup) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "doc.on.doc.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.violet)
                VStack(alignment: .leading, spacing: 1) {
                    Text(group.name)
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                    Text("\(group.files.count) copies · \(Format.bytes(group.size)) each · \(Format.bytes(group.wastedBytes)) reclaimable")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    if model.expandedGroups.contains(group.id) {
                        model.expandedGroups.remove(group.id)
                    } else {
                        model.expandedGroups.insert(group.id)
                    }
                } label: {
                    Image(systemName: model.expandedGroups.contains(group.id) ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel(model.expandedGroups.contains(group.id) ? "Collapse group" : "Expand group")
            }
            .padding(10)

            if model.expandedGroups.contains(group.id) {
                DividerLine()
                VStack(spacing: 0) {
                    ForEach(group.files) { file in
                        fileRow(file, group: group)
                        if file.id != group.files.last?.id { DividerLine() }
                    }
                }
                .padding(.horizontal, 10)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Palette.fill.opacity(0.5))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Palette.separator.opacity(0.4), lineWidth: 0.75)
        )
    }

    private func fileRow(_ file: FileEntry, group: DuplicateGroup) -> some View {
        let isKeeper = model.isKeeper(file, in: group)
        let isSelected = model.selected.contains(file.path)
        return HStack(spacing: 9) {
            Button {
                model.setKeeper(file, in: group)
            } label: {
                Image(systemName: isKeeper ? "star.circle.fill" : "star.circle")
                    .font(.system(size: 13))
                    .foregroundStyle(isKeeper ? Palette.amber : Palette.tertiaryText)
            }
            .buttonStyle(.plain)
            .help("Keep this copy")
            .accessibilityLabel(isKeeper ? "Kept copy" : "Keep this copy")

            Button {
                model.toggle(file, in: group)
            } label: {
                Image(systemName: isKeeper ? "minus.circle" : (isSelected ? "checkmark.circle.fill" : "circle"))
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(isKeeper ? Palette.tertiaryText : (isSelected ? Palette.accent : Palette.tertiaryText))
            }
            .buttonStyle(.plain)
            .disabled(isKeeper)
            .accessibilityLabel(isSelected ? "Deselect \(file.name)" : "Select \(file.name)")

            VStack(alignment: .leading, spacing: 1) {
                Text(file.name)
                    .font(.callout)
                    .lineLimit(1)
                Text(Format.abbreviatedPath(file.path))
                    .font(.caption2.monospaced())
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 6)
            if let modified = file.modified {
                Text(Format.relative(modified))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            if isKeeper { Badge(text: "Kept", tint: Palette.amber) }
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([file.url])
            } label: {
                Image(systemName: "arrow.right.circle")
                    .font(.system(size: 12))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel("Reveal \(file.name) in Finder")
        }
        .padding(.vertical, 6)
        .opacity(isKeeper ? 0.85 : 1)
    }
}
