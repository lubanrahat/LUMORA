//
//  PhotoAnalyzerView.swift
//  LUMORA
//
//  Review near-duplicate photos and quality problems found on-device. Photos
//  and feature prints never leave the Mac.
//

import SwiftUI
import AppKit
import Combine
import ImageIO
import os

@MainActor
enum PhotoThumbnails {
    private static let cache = NSCache<NSString, NSImage>()

    static func image(for url: URL, maxPixel: Int = 240) -> NSImage? {
        let key = "\(url.path)#\(maxPixel)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceShouldCacheImmediately: false
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let nsImage = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        cache.setObject(nsImage, forKey: key)
        return nsImage
    }
}

@MainActor
final class PhotoAnalyzerModel: ObservableObject {
    enum Phase: Equatable { case idle, scanning, results }
    enum Tab: String, CaseIterable, Identifiable {
        case duplicates, quality, all
        var id: String { rawValue }
        var title: String {
            switch self {
            case .duplicates: return "Near duplicates"
            case .quality: return "Quality issues"
            case .all: return "All photos"
            }
        }
    }

    @Published var roots: [URL] = PhotoAnalyzerModel.defaultRoots()
    @Published var tab: Tab = .duplicates
    @Published var search = ""
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var result: PhotoScanResult?
    @Published private(set) var keepers: [String: String] = [:]
    @Published var selected: Set<String> = []
    @Published var progress = ScanProgress.phase("Ready")
    @Published private(set) var isCleaning = false
    @Published var showConfirmation = false
    @Published var lastReport: CleanupReport?

    private var scanTask: Task<Void, Never>?
    private var currentSession: String?

    static func defaultRoots() -> [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return ["Pictures", "Desktop", "Downloads"]
            .map { home.appendingPathComponent($0, isDirectory: true) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    var duplicateGroups: [PhotoDuplicateGroup] {
        guard let result else { return [] }
        let needle = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return result.duplicateGroups }
        return result.duplicateGroups.filter { group in
            group.assets.contains { $0.name.lowercased().contains(needle) }
        }
    }

    var qualityAssets: [PhotoAsset] {
        guard let result else { return [] }
        let needle = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return result.assets.filter { asset in
            guard !asset.issues.isEmpty else { return false }
            return needle.isEmpty || asset.name.lowercased().contains(needle)
        }
    }

    var allAssets: [PhotoAsset] {
        guard let result else { return [] }
        let needle = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = needle.isEmpty ? result.assets : result.assets.filter { $0.name.lowercased().contains(needle) }
        return Array(filtered.prefix(600))
    }

    var selectedAssets: [PhotoAsset] {
        guard let result else { return [] }
        return result.assets.filter { selected.contains($0.path) }
    }

    var selectedBytes: Int64 { selectedAssets.reduce(0) { $0 + $1.size } }

    func isKeeper(_ asset: PhotoAsset) -> Bool {
        keepers.values.contains(asset.path)
    }

    func addRoot() {
        let panel = NSOpenPanel()
        panel.title = "Choose a folder with photos"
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
        progress = .phase("Finding photos")
        let session = try? scanStore.startSession(kind: .photos)
        currentSession = session
        let blur = settings.photoBlurThreshold
        let dark = settings.photoDarkThreshold

        scanTask = Task { [weak self] in
            guard let self else { return }
            let rootsSnapshot = self.roots.map { $0.standardizedFileURL }
            do {
                let output = try await Task.detached(priority: .userInitiated) {
                    try PhotoScanner.scan(
                        roots: rootsSnapshot,
                        exclusions: exclusions,
                        blurThreshold: blur,
                        darkThreshold: dark
                    ) { [weak self] progress in
                        Task { @MainActor [weak self] in self?.progress = progress }
                    }
                }.value
                guard !Task.isCancelled else { return }
                self.result = output
                self.phase = .results
                self.tab = output.duplicateGroups.isEmpty ? .quality : .duplicates
                var newKeepers: [String: String] = [:]
                var newSelection: Set<String> = []
                for group in output.duplicateGroups {
                    guard let keeper = group.assets.first else { continue }
                    newKeepers[group.id] = keeper.path
                    newSelection.formUnion(group.assets.dropFirst().map(\.path))
                }
                self.keepers = newKeepers
                self.selected = newSelection
                self.progress = ScanProgress(
                    phase: "Analysis complete",
                    itemsScanned: output.scanned,
                    bytesFound: output.duplicateGroups.reduce(0) { $0 + $1.wastedBytes },
                    fraction: 1
                )
                if let session {
                    try? scanStore.finishSession(
                        id: session,
                        status: .completed,
                        itemsFound: output.assets.count,
                        bytesFound: output.duplicateGroups.reduce(0) { $0 + $1.wastedBytes },
                        note: output.truncated ? "Photo limit reached" : nil
                    )
                    let records = output.duplicateGroups.prefix(120).map { group in
                        ScanResultRecord(
                            id: UUID().uuidString,
                            sessionID: session,
                            category: .photos,
                            title: "\(group.assets.count) similar photos",
                            detail: group.assets.map(\.path).joined(separator: "\n"),
                            path: group.assets.first?.path,
                            sizeBytes: group.wastedBytes,
                            risk: .medium,
                            actionable: true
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
                self.progress = .phase("Analysis failed")
                AppLog.scanner.error("Photo analysis failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func cancelScan() {
        scanTask?.cancel()
        scanTask = nil
        phase = .idle
        progress = .phase("Analysis cancelled")
    }

    func toggle(_ asset: PhotoAsset) {
        guard !isKeeper(asset) else { return }
        if selected.contains(asset.path) {
            selected.remove(asset.path)
        } else {
            selected.insert(asset.path)
        }
    }

    func setKeeper(_ asset: PhotoAsset, in group: PhotoDuplicateGroup) {
        if let previous = keepers[group.id], previous != asset.path {
            selected.insert(previous)
        }
        keepers[group.id] = asset.path
        selected.remove(asset.path)
    }

    func selectDuplicates() {
        guard let result else { return }
        selected = Set(result.duplicateGroups.flatMap { group in
            group.assets.filter { $0.path != keepers[group.id] }.map(\.path)
        })
    }

    func deselectAll() { selected.removeAll() }

    func requestClean(settings: SettingsStore) {
        guard !selected.isEmpty else { return }
        if settings.confirmBeforeCleaning { showConfirmation = true } else { performClean(settings: settings, scanStore: nil, activity: nil, appState: nil) }
    }

    func performClean(settings: SettingsStore, scanStore: ScanStore?, activity: ActivityCenter?, appState: AppState?) {
        guard !selected.isEmpty, !isCleaning else { return }
        // Never remove a file that is the designated keeper of a duplicate group.
        let keepersSnapshot = Set(keepers.values)
        let targets = selectedAssets.filter { !keepersSnapshot.contains($0.path) }
        guard !targets.isEmpty else { return }
        let rootsSnapshot = roots.map { $0.standardizedFileURL }
        let session = currentSession
        isCleaning = true
        let paths = Set(targets.map(\.path))

        Task {
            let report = await Task.detached(priority: .userInitiated) {
                CleanupEngine.trash(
                    targets.map(\.url),
                    allowedRoots: rootsSnapshot,
                    allowPersonalData: true
                )
            }.value
            let failed = Set(report.failures.map(\.path))
            let removed = paths.subtracting(failed)
            if var result = self.result {
                result.assets.removeAll { removed.contains($0.path) }
                result.duplicateGroups = result.duplicateGroups.compactMap { group in
                    let remaining = group.assets.filter { !removed.contains($0.path) }
                    guard remaining.count > 1 else { return nil }
                    return PhotoDuplicateGroup(id: group.id, assets: remaining, maxDistance: group.maxDistance)
                }
                self.result = result
            }
            self.selected = failed
            self.lastReport = report
            self.isCleaning = false
            self.progress = ScanProgress(
                phase: report.removedItems > 0 ? "Moved \(report.removedItems) photo\(report.removedItems == 1 ? "" : "s") to the Trash" : "Nothing removed",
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
            activity?.log("cleanup", "Moved \(report.removedItems) photo\(report.removedItems == 1 ? "" : "s") to the Trash", details: "Recovered \(Format.bytes(report.freedBytes))")
            if report.removedItems > 0 {
                appState?.show(.success("Photos moved to Trash", message: "\(Format.bytes(report.freedBytes)) can be recovered until the Trash is emptied."))
            }
            if !report.failures.isEmpty {
                appState?.show(.warning("Some photos were not moved", message: "\(report.failures.count) item\(report.failures.count == 1 ? "" : "s") could not be moved."))
            }
        }
    }
}

struct PhotoAnalyzerView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var appState: AppState
    @StateObject private var model = PhotoAnalyzerModel()

    var body: some View {
        ModulePage {
            ModuleHeader(
                "Analyze Photos",
                subtitle: "Find near-duplicates and soft, dark, or low-contrast photos on this Mac.",
                icon: "photo.on.rectangle.angled"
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
                        Label(model.phase == .results ? "Analyze Again" : "Analyze", systemImage: "sparkles")
                    }
                    .buttonStyle(PrimaryActionButtonStyle(compact: true))
                    .disabled(model.roots.isEmpty)
                }
            }

            InlineNotice(
                kind: .info,
                message: "Photos are decoded at thumbnail size and compared with Vision feature prints entirely on this Mac. LUMORA never uploads, indexes in the cloud, or reads photo metadata beyond size and date."
            )

            setupCard

            if model.phase == .scanning {
                ProgressBanner(
                    message: model.progress.phase,
                    detail: model.progress.currentPath.map(Format.abbreviatedPath) ?? "\(Format.number(model.progress.itemsScanned)) photos analyzed",
                    fraction: model.progress.fraction,
                    onCancel: { model.cancelScan() }
                )
            }

            if model.phase == .idle {
                EmptyStateView(
                    icon: "photo.on.rectangle.angled",
                    title: "Analyze your photo folders",
                    message: "LUMORA looks at \(model.roots.count) folders and groups visually similar images. It never changes, crops, or uploads a photo.",
                    actionTitle: "Analyze Photos",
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

            if model.phase == .results, let result = model.result {
                summary(result)
                if result.truncated {
                    InlineNotice(kind: .info, message: "LUMORA analyzed the first \(Format.number(PhotoScanner.maxAnalyzed)) photos to keep the scan responsive. Narrow the folders for complete coverage.")
                }
                resultsCard(result)
            }
        }
        .confirmationDialog(
            "Move \(model.selected.count) photo\(model.selected.count == 1 ? "" : "s") to the Trash?",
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
            Text("The designated keeper in every duplicate group is never removed. Photos move to the Trash and can be restored until it is emptied.")
        }
    }

    private var blurBinding: Binding<Double> {
        Binding(
            get: { environment.settings.photoBlurThreshold },
            set: { environment.settings.photoBlurThreshold = $0 }
        )
    }

    private var darkBinding: Binding<Double> {
        Binding(
            get: { environment.settings.photoDarkThreshold },
            set: { environment.settings.photoDarkThreshold = $0 }
        )
    }

    private var setupCard: some View {        VStack(alignment: .leading, spacing: 12) {
            SectionTitle(title: "Folders and detection", subtitle: "Tune what counts as a problem")
            HStack(spacing: 8) {
                ForEach(model.roots, id: \.self) { root in
                    HStack(spacing: 5) {
                        Image(systemName: "folder").font(.system(size: 9))
                        Text(Format.abbreviatedPath(root.path)).font(.caption).lineLimit(1)
                        Button { model.removeRoot(root) } label: {
                            Image(systemName: "xmark.circle.fill").font(.system(size: 10))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Palette.fill))
                }
                Button { model.addRoot() } label: {
                    Label("Add Folder", systemImage: "plus")
                }
                .buttonStyle(SecondaryActionButtonStyle(compact: true))
                Spacer()
            }
            DividerLine()
            HStack(spacing: 24) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Soft-focus threshold: \(Int(environment.settings.photoBlurThreshold))%")
                        .font(.caption.weight(.medium))
                    Slider(value: blurBinding, in: 10...95, step: 5)
                        .frame(width: 230)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Dark threshold: \(Int(environment.settings.photoDarkThreshold * 100))% luminance")
                        .font(.caption.weight(.medium))
                    Slider(value: darkBinding, in: 0.05...0.5, step: 0.01)
                        .frame(width: 230)
                }
                Spacer()
            }
        }
        .lumoraCard()
    }

    private func summary(_ result: PhotoScanResult) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 168), spacing: 12)], spacing: 12) {
            StatTile(
                title: "Analyzed",
                value: Format.number(result.scanned),
                detail: result.inaccessible > 0 ? "\(result.inaccessible) unreadable" : "All decoded on-device",
                symbol: "photo.on.rectangle",
                tint: Palette.sky
            )
            StatTile(
                title: "Near duplicates",
                value: Format.number(result.duplicateGroups.count),
                detail: "\(Format.bytes(result.duplicateGroups.reduce(0) { $0 + $1.wastedBytes })) reclaimable",
                symbol: "square.stack.3d.up",
                tint: Palette.violet
            )
            StatTile(
                title: "Soft focus",
                value: Format.number(result.blurry),
                detail: "Below \(Int(environment.settings.photoBlurThreshold))% sharpness",
                symbol: "camera.filters",
                tint: Palette.amber
            )
            StatTile(
                title: "Dark or flat",
                value: Format.number(result.dark + result.lowContrast),
                detail: "\(result.dark) dark · \(result.lowContrast) low contrast",
                symbol: "moon",
                tint: Palette.coral
            )
        }
    }

    private func resultsCard(_ result: PhotoScanResult) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker("View", selection: $model.tab) {
                    ForEach(PhotoAnalyzerModel.Tab.allCases) { tab in
                        Text(tab.title).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 420)
                Spacer()
                SearchField(text: $model.search, placeholder: "Filter photos")
                    .frame(maxWidth: 240)
                Menu {
                    Button("Select Duplicate Copies") { model.selectDuplicates() }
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

            switch model.tab {
            case .duplicates:
                duplicateContent(result)
            case .quality:
                qualityContent
            case .all:
                allContent
            }
        }
        .lumoraCard()
    }

    @ViewBuilder
    private func duplicateContent(_ result: PhotoScanResult) -> some View {
        if model.duplicateGroups.isEmpty {
            EmptyStateView(
                icon: "checkmark.seal",
                title: "No near duplicates",
                message: "No visually similar photos were found in the selected folders."
            )
        } else {
            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(model.duplicateGroups) { group in
                        groupCard(group)
                    }
                }
            }
            .frame(maxHeight: 620)
        }
    }

    private func groupCard(_ group: PhotoDuplicateGroup) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "square.stack.3d.up.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.violet)
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(group.assets.count) similar photos")
                        .font(.callout.weight(.semibold))
                    Text("\(Format.bytes(group.wastedBytes)) reclaimable · similarity distance \(String(format: "%.2f", group.maxDistance))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Badge(text: "Review", tint: Palette.violet)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 10) {
                ForEach(group.assets) { asset in
                    photoCell(asset, group: group)
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Palette.fill.opacity(0.45)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.separator.opacity(0.4), lineWidth: 0.75))
    }

    private func photoCell(_ asset: PhotoAsset, group: PhotoDuplicateGroup) -> some View {
        let isKeeper = model.isKeeper(asset)
        let isSelected = model.selected.contains(asset.path)
        return VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topLeading) {
                PhotoThumbnailView(url: asset.url)
                    .frame(height: 110)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                HStack(spacing: 3) {
                    if isKeeper {
                        Badge(text: "Keep", tint: Palette.amber)
                    }
                    if !asset.issues.isEmpty {
                        Badge(text: "\(asset.issues.count)", tint: Palette.coral)
                    }
                }
                .padding(5)
                Spacer()
            }
            HStack(spacing: 5) {
                Text(asset.name)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                Spacer(minLength: 0)
                Button {
                    model.setKeeper(asset, in: group)
                } label: {
                    Image(systemName: isKeeper ? "star.circle.fill" : "star.circle")
                        .foregroundStyle(isKeeper ? Palette.amber : Palette.tertiaryText)
                }
                .buttonStyle(.plain)
                .help("Keep this photo")
                Button {
                    model.toggle(asset)
                } label: {
                    Image(systemName: isKeeper ? "minus.circle" : (isSelected ? "checkmark.circle.fill" : "circle"))
                        .foregroundStyle(isKeeper ? Palette.tertiaryText : (isSelected ? Palette.accent : Palette.tertiaryText))
                }
                .buttonStyle(.plain)
                .disabled(isKeeper)
                .accessibilityLabel(isSelected ? "Deselect \(asset.name)" : "Select \(asset.name)")
            }
            Text("\(asset.resolution) · \(Format.bytes(asset.size))")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(7)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(isSelected ? Palette.accent.opacity(0.08) : Palette.card)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(isSelected ? Palette.accent.opacity(0.45) : Palette.separator.opacity(0.35), lineWidth: 0.75)
        )
        .contextMenu {
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([asset.url]) }
            Button("Open") { NSWorkspace.shared.open(asset.url) }
            Button("Keep This Photo") { model.setKeeper(asset, in: group) }
        }
    }

    private var qualityContent: some View {
        Group {
            if model.qualityAssets.isEmpty {
                EmptyStateView(
                    icon: "checkmark.seal",
                    title: "No quality issues",
                    message: "No photos fell below the current soft-focus, brightness, or contrast threshold."
                )
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(model.qualityAssets) { asset in
                            qualityRow(asset)
                            DividerLine()
                        }
                    }
                }
                .frame(maxHeight: 620)
            }
        }
    }

    private func qualityRow(_ asset: PhotoAsset) -> some View {
        let isKeeper = model.isKeeper(asset)
        let isSelected = model.selected.contains(asset.path)
        return HStack(spacing: 11) {
            Button {
                model.toggle(asset)
            } label: {
                Image(systemName: isKeeper ? "minus.circle" : (isSelected ? "checkmark.circle.fill" : "circle"))
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(isKeeper ? Palette.tertiaryText : (isSelected ? Palette.accent : Palette.tertiaryText))
            }
            .buttonStyle(.plain)
            .disabled(isKeeper)

            PhotoThumbnailView(url: asset.url)
                .frame(width: 58, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 6))

            VStack(alignment: .leading, spacing: 2) {
                Text(asset.name)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                Text(Format.abbreviatedPath(asset.path))
                    .font(.caption2.monospaced())
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            HStack(spacing: 4) {
                ForEach(Array(asset.issues).sorted { $0.rawValue < $1.rawValue }) { issue in
                    Badge(text: issue.title, tint: palette(for: issue))
                }
            }
            MetricBar(label: "Light", value: asset.meanLuminance, tint: Palette.amber)
            MetricBar(label: "Sharp", value: asset.sharpness, tint: Palette.mint)
            Text(Format.bytes(asset.size))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 70, alignment: .trailing)
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([asset.url])
            } label: {
                Image(systemName: "arrow.right.circle").font(.system(size: 12))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel("Reveal \(asset.name) in Finder")
        }
        .padding(.vertical, 6)
        .opacity(isKeeper ? 0.8 : 1)
    }

    private func palette(for issue: PhotoIssue) -> Color {
        switch issue {
        case .blurry: return Palette.amber
        case .dark: return Palette.coral
        case .lowContrast: return Palette.violet
        }
    }

    private var allContent: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 132), spacing: 9)], spacing: 9) {
                ForEach(model.allAssets) { asset in
                    allCell(asset)
                }
            }
        }
        .frame(maxHeight: 620)
    }

    private func allCell(_ asset: PhotoAsset) -> some View {
        let isKeeper = model.isKeeper(asset)
        let isSelected = model.selected.contains(asset.path)
        return VStack(alignment: .leading, spacing: 4) {
            ZStack(alignment: .topLeading) {
                PhotoThumbnailView(url: asset.url)
                    .frame(height: 96)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                HStack(spacing: 3) {
                    Button {
                        model.toggle(asset)
                    } label: {
                        Image(systemName: isKeeper ? "minus.circle.fill" : (isSelected ? "checkmark.circle.fill" : "circle"))
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(isKeeper ? Palette.amber : (isSelected ? Palette.accent : .white))
                            .shadow(radius: 2)
                    }
                    .buttonStyle(.plain)
                    .disabled(isKeeper)
                    Spacer()
                    ForEach(Array(asset.issues).sorted { $0.rawValue < $1.rawValue }) { issue in
                        Image(systemName: issue.icon)
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(3)
                            .background(Circle().fill(palette(for: issue)))
                    }
                }
                .padding(5)
            }
            Text(asset.name)
                .font(.caption2.weight(.medium))
                .lineLimit(1)
            Text(Format.bytes(asset.size))
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(5)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isSelected ? Palette.accent.opacity(0.08) : Palette.fill.opacity(0.35))
        )
    }
}

private struct PhotoThumbnailView: View {
    let url: URL
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Rectangle()
                    .fill(Palette.fill)
                    .overlay(
                        Image(systemName: "photo")
                            .font(.system(size: 14))
                            .foregroundStyle(.tertiary)
                    )
            }
        }
        .clipped()
        .task(id: url.path) {
            image = PhotoThumbnails.image(for: url, maxPixel: 260)
        }
        .accessibilityLabel("Photo preview")
    }
}

private struct MetricBar: View {
    let label: String
    let value: Double
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(.tertiary)
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.fill)
                Capsule().fill(tint).frame(width: max(2, 42 * min(1, max(0, value))))
            }
            .frame(width: 42, height: 4)
        }
    }
}
