//
//  CleanClutterView.swift
//  LUMORA
//
//  Scans only reclaimable locations (caches, logs, crash reports, developer
//  build data) and moves the reviewed selection to the Trash. Every deletion is
//  re-validated by CleanupEngine immediately before it happens.
//

import SwiftUI
import AppKit
import Combine
import os

@MainActor
final class CleanClutterModel: ObservableObject {
    enum Phase: Equatable {
        case idle
        case scanning
        case results
    }

    enum SortOrder: String, CaseIterable, Identifiable {
        case size
        case name
        case modified
        var id: String { rawValue }
        var title: String {
            switch self {
            case .size: return "Largest first"
            case .name: return "Name"
            case .modified: return "Oldest first"
            }
        }
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var items: [JunkItem] = []
    @Published var selected: Set<String> = []
    @Published var progress = ScanProgress.phase("Ready")
    @Published var search = ""
    @Published var categoryFilter: JunkCategory?
    @Published var sortOrder: SortOrder = .size
    @Published private(set) var inaccessible = 0
    @Published private(set) var truncated = false
    @Published private(set) var isCleaning = false
    @Published var lastReport: CleanupReport?
    @Published var showCleaningConfirmation = false

    private var scanTask: Task<Void, Never>?
    private var currentSession: String?

    var filteredItems: [JunkItem] {
        let needle = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var result = items.filter { item in
            if let categoryFilter, item.category != categoryFilter { return false }
            if needle.isEmpty { return true }
            return item.name.lowercased().contains(needle) || item.path.lowercased().contains(needle)
        }
        switch sortOrder {
        case .size:
            result.sort { $0.size > $1.size }
        case .name:
            result.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .modified:
            result.sort { ($0.modified ?? .distantPast) < ($1.modified ?? .distantPast) }
        }
        return result
    }

    var selectedItems: [JunkItem] { items.filter { selected.contains($0.path) } }
    var selectedBytes: Int64 { selectedItems.reduce(0) { $0 + $1.size } }
    var totalBytes: Int64 { items.reduce(0) { $0 + $1.size } }

    func count(for category: JunkCategory) -> Int {
        items.filter { $0.category == category }.count
    }

    func bytes(for category: JunkCategory) -> Int64 {
        items.filter { $0.category == category }.reduce(0) { $0 + $1.size }
    }

    // MARK: - Scan

    func scan(
        settings: SettingsStore,
        exclusions: [String],
        scanStore: ScanStore
    ) {
        scanTask?.cancel()
        phase = .scanning
        items = []
        selected = []
        lastReport = nil
        inaccessible = 0
        truncated = false
        progress = .phase("Preparing scan")

        let session = try? scanStore.startSession(kind: .cleanClutter, note: "Sensitivity: \(settings.sensitivity.rawValue)")
        currentSession = session

        scanTask = Task { [weak self] in
            guard let self else { return }
            let sensitivity = settings.sensitivity
            let started = Date()
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try JunkScanner.scan(sensitivity: sensitivity, exclusions: exclusions) { [weak self] progress in
                        Task { @MainActor [weak self] in
                            self?.progress = progress
                        }
                    }
                }.value

                if Task.isCancelled { return }
                self.items = result.items
                self.selected = result.selectedDefaults
                self.inaccessible = result.inaccessible
                self.truncated = result.truncated
                self.phase = .results
                self.progress = ScanProgress(
                    phase: result.truncated ? "Stopped at item limit" : "Scan complete",
                    itemsScanned: result.items.count,
                    bytesFound: result.totalBytes,
                    fraction: 1
                )

                if let session {
                    try? scanStore.finishSession(
                        id: session,
                        status: .completed,
                        itemsFound: result.items.count,
                        bytesFound: result.totalBytes,
                        note: result.truncated ? "Item limit reached" : nil
                    )
                    let records = result.items.prefix(250).map { item in
                        ScanResultRecord(
                            id: UUID().uuidString,
                            sessionID: session,
                            category: .junk,
                            title: item.name,
                            detail: item.category.title,
                            path: item.path,
                            sizeBytes: item.size,
                            risk: item.risk,
                            actionable: true
                        )
                    }
                    try? scanStore.addResults(Array(records), sessionID: session)
                }
                AppLog.scanner.info("Clean Clutter scan finished in \(Date().timeIntervalSince(started), privacy: .public)s")
            } catch is CancellationError {
                if let session {
                    try? scanStore.finishSession(id: session, status: .cancelled, itemsFound: 0, bytesFound: 0)
                }
                if self.phase == .scanning {
                    self.phase = .idle
                    self.progress = .phase("Scan cancelled")
                }
            } catch {
                if let session {
                    try? scanStore.finishSession(id: session, status: .failed, itemsFound: 0, bytesFound: 0, note: error.localizedDescription)
                }
                self.phase = .idle
                self.progress = .phase("Scan failed")
                AppLog.scanner.error("Clean Clutter scan failed: \(error.localizedDescription, privacy: .public)")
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

    func toggle(_ item: JunkItem) {
        if selected.contains(item.path) {
            selected.remove(item.path)
        } else {
            selected.insert(item.path)
        }
    }

    func selectAll(in category: JunkCategory? = nil) {
        let matching = items.filter { category == nil || $0.category == category }
        selected.formUnion(matching.map(\.path))
    }

    func deselectAll() {
        selected.removeAll()
    }

    func selectSafe() {
        selected = Set(items.filter { $0.risk == .low || $0.risk == .medium }.map(\.path))
    }

    func setAll(_ isOn: Bool, category: JunkCategory) {
        if isOn {
            selected.formUnion(items.filter { $0.category == category }.map(\.path))
        } else {
            let paths = Set(items.filter { $0.category == category }.map(\.path))
            selected.subtract(paths)
        }
    }

    // MARK: - Clean

    func requestClean(settings: SettingsStore, scanStore: ScanStore, activity: ActivityCenter, appState: AppState) {
        guard !selected.isEmpty else { return }
        if settings.confirmBeforeCleaning {
            showCleaningConfirmation = true
        } else {
            performClean(scanStore: scanStore, activity: activity, appState: appState)
        }
    }

    func performClean(scanStore: ScanStore, activity: ActivityCenter, appState: AppState) {
        guard !selected.isEmpty, !isCleaning else { return }
        let targets = selectedItems
        let roots = Array(Set(targets.flatMap { $0.category.allowedRoots.map(\.standardizedFileURL) }))
        isCleaning = true
        let session = currentSession
        let paths = targets.map { $0.path }

        Task {
            let report = await Task.detached(priority: .userInitiated) {
                CleanupEngine.trash(
                    targets.map(\.url),
                    allowedRoots: roots,
                    allowPersonalData: true
                ) { [weak self] _, _ in
                    Task { @MainActor [weak self] in
                        self?.progress = ScanProgress(phase: "Moving items to the Trash")
                    }
                }
            }.value

            let failedPaths = Set(report.failures.map(\.path))
            self.items.removeAll { paths.contains($0.path) && !failedPaths.contains($0.path) }
            self.selected = failedPaths
            self.lastReport = report
            self.isCleaning = false
            self.progress = ScanProgress(
                phase: report.removedItems > 0 ? "Cleaned \(report.removedItems) item\(report.removedItems == 1 ? "" : "s")" : "Nothing removed",
                itemsScanned: report.removedItems,
                bytesFound: report.freedBytes,
                fraction: 1
            )

            try? scanStore.recordCleanup(
                sessionID: session,
                items: report.removedItems,
                bytes: report.freedBytes,
                status: report.succeeded ? .cleaned : .completed,
                details: report.failures.isEmpty ? nil : report.failures.prefix(20).map { "\($0.path): \($0.message)" }.joined(separator: "\n")
            )
            activity.log(
                "cleanup",
                "Moved \(report.removedItems) junk item\(report.removedItems == 1 ? "" : "s") to the Trash",
                details: "Recovered \(Format.bytes(report.freedBytes))"
            )

            if report.removedItems > 0 {
                appState.show(.success(
                    "Moved to Trash",
                    message: "\(Format.bytes(report.freedBytes)) can be recovered from the Trash until you empty it."
                ))
            }
            if !report.failures.isEmpty {
                appState.show(.warning(
                    "Some items were not removed",
                    message: "\(report.failures.count) item\(report.failures.count == 1 ? "" : "s") could not be moved. Review the list for details."
                ))
            }
        }
    }
}

struct CleanClutterView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var appState: AppState
    @StateObject private var model = CleanClutterModel()

    var body: some View {
        ModulePage {
            ModuleHeader(
                "Clean Clutter",
                subtitle: "Caches, logs, crash reports, and build artifacts that apps recreate.",
                icon: "sparkle.magnifyingglass"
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
                }
            }

            if model.phase == .scanning {
                ProgressBanner(
                    message: model.progress.phase,
                    detail: model.progress.currentPath.map(Format.abbreviatedPath) ?? "\(Format.number(model.progress.itemsScanned)) items checked",
                    fraction: model.progress.fraction,
                    onCancel: { model.cancelScan() }
                )
            }

            if model.phase == .idle {
                EmptyStateView(
                    icon: "sparkle.magnifyingglass",
                    title: "Ready when you are",
                    message: "LUMORA only looks in standard cache, log, crash-report, and developer build locations. Nothing is removed until you review and confirm.",
                    actionTitle: "Start Scan",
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
                if model.truncated {
                    InlineNotice(
                        kind: .info,
                        message: "LUMORA stopped after 1,500 items. Clean this selection, then scan again for more."
                    )
                }
                if model.inaccessible > 0 {
                    InlineNotice(
                        kind: .warning,
                        message: "\(model.inaccessible) locations could not be read. This is normal for app-protected caches and does not affect the rest of the scan."
                    )
                }
                if model.lastReport.map({ !$0.failures.isEmpty }) == true, let report = model.lastReport {
                    failuresCard(report)
                }
                resultsCard
            }
        }
        .confirmationDialog(
            "Move \(model.selected.count) item\(model.selected.count == 1 ? "" : "s") to the Trash?",
            isPresented: $model.showCleaningConfirmation,
            titleVisibility: .visible
        ) {
            Button("Move \(Format.bytes(model.selectedBytes)) to Trash") {
                model.performClean(
                    scanStore: environment.scanStore,
                    activity: environment.activity,
                    appState: appState
                )
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Items can be recovered from the Trash until you empty it. App caches and logs are rebuilt automatically by the apps that own them.")
        }
    }

    private var summary: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 178), spacing: 12)], spacing: 12) {
            StatTile(
                title: "Found",
                value: Format.bytes(model.totalBytes),
                detail: "\(Format.number(model.items.count)) items in \(JunkCategory.allCases.filter { model.count(for: $0) > 0 }.count) categories",
                symbol: "sparkles",
                tint: Palette.cyan
            )
            StatTile(
                title: "Selected",
                value: Format.bytes(model.selectedBytes),
                detail: "\(model.selected.count) item\(model.selected.count == 1 ? "" : "s") ready to move to the Trash",
                symbol: "checkmark.circle",
                tint: Palette.mint
            )
            StatTile(
                title: "Sensitivity",
                value: environment.settings.sensitivity.title,
                detail: environment.settings.sensitivity.explanation,
                symbol: "dial.medium",
                tint: Palette.violet
            )
            ForEach(JunkCategory.allCases.filter { model.count(for: $0) > 0 }) { category in
                categoryTile(category)
            }
        }
    }

    private func categoryTile(_ category: JunkCategory) -> some View {
        let isSelected = model.categoryFilter == category
        let count = model.count(for: category)
        let bytes = model.bytes(for: category)
        let allSelected = count > 0 && model.items.filter { $0.category == category && model.selected.contains($0.path) }.count == count
        return Button {
            model.categoryFilter = isSelected ? nil : category
        } label: {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 7) {
                    Image(systemName: category.icon)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(isSelected ? Palette.accent : .secondary)
                    Text(category.title)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.primary)
                    Spacer(minLength: 0)
                    if isSelected {
                        Image(systemName: "line.3.horizontal.decrease.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Palette.accent)
                    }
                }
                Text(Format.bytes(bytes))
                    .font(.system(size: 20, weight: .semibold, design: .rounded))
                HStack {
                    Text("\(count) item\(count == 1 ? "" : "s")")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    Spacer()
                    Button {
                        model.setAll(!allSelected, category: category)
                    } label: {
                        Text(allSelected ? "Deselect" : "Select")
                            .font(.caption2.weight(.medium))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Palette.accent)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
                    .fill(isSelected ? Palette.accent.opacity(0.08) : Palette.card)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
                    .strokeBorder(isSelected ? Palette.accent.opacity(0.5) : Palette.separator.opacity(0.55), lineWidth: isSelected ? 1 : 0.75)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(category.title), \(Format.bytes(bytes)), \(count) items")
    }

    private var resultsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 10) {
                SectionTitle(
                    title: "Items",
                    subtitle: model.categoryFilter?.title ?? "All categories",
                    trailing: "\(model.filteredItems.count) shown"
                )
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                SearchField(text: $model.search, placeholder: "Filter by name or path")
                    .frame(maxWidth: 320)
                Picker("Sort", selection: $model.sortOrder) {
                    ForEach(CleanClutterModel.SortOrder.allCases) { order in
                        Text(order.title).tag(order)
                    }
                }
                .labelsHidden()
                .frame(width: 150)
                if model.categoryFilter != nil {
                    Button("Clear Filter") { model.categoryFilter = nil }
                        .buttonStyle(SecondaryActionButtonStyle(compact: true))
                }
                Spacer()
                Menu {
                    Button("Select Safe Items") { model.selectSafe() }
                    Button("Select All") { model.selectAll() }
                    Button("Deselect All") { model.deselectAll() }
                } label: {
                    Label("Selection", systemImage: "checklist")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                Button {
                    model.requestClean(
                        settings: environment.settings,
                        scanStore: environment.scanStore,
                        activity: environment.activity,
                        appState: appState
                    )
                } label: {
                    if model.isCleaning {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Cleaning…")
                        }
                    } else {
                        Label("Move \(model.selected.count) to Trash", systemImage: "trash")
                    }
                }
                .buttonStyle(PrimaryActionButtonStyle(compact: true))
                .disabled(model.selected.isEmpty || model.isCleaning)
            }

            DividerLine()

            if model.filteredItems.isEmpty {
                EmptyStateView(
                    icon: "checkmark.seal",
                    title: model.items.isEmpty ? "Nothing to clean" : "No matching items",
                    message: model.items.isEmpty
                        ? "LUMORA found no reclaimable junk in the standard locations."
                        : "Try a different search term or clear the category filter."
                )
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(model.filteredItems) { item in
                            itemRow(item)
                            DividerLine()
                        }
                    }
                }
                .frame(maxHeight: 520)
            }
        }
        .lumoraCard()
    }

    private func itemRow(_ item: JunkItem) -> some View {
        let isSelected = model.selected.contains(item.path)
        return HStack(spacing: 11) {
            Button {
                model.toggle(item)
            } label: {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(isSelected ? Palette.accent : Palette.tertiaryText)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isSelected ? "Deselect \(item.name)" : "Select \(item.name)")

            Image(systemName: item.category.icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Palette.cyan)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(Format.abbreviatedPath(item.path))
                        .font(.caption2.monospaced())
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(item.category.title)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            if let modified = item.modified {
                Text(Format.relative(modified))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .frame(width: 96, alignment: .trailing)
            }
            RiskBadge(risk: item.risk)
            Text(Format.bytes(item.size))
                .font(.caption.weight(.medium).monospacedDigit())
                .frame(width: 76, alignment: .trailing)
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([item.url])
            } label: {
                Image(systemName: "arrow.right.circle")
                    .font(.system(size: 12))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Reveal in Finder")
            .accessibilityLabel("Reveal \(item.name) in Finder")
        }
        .padding(.vertical, 7)
        .contentShape(Rectangle())
        .contextMenu {
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
            Button("Select") { model.selected.insert(item.path) }
                .disabled(isSelected)
            Button("Deselect") { model.selected.remove(item.path) }
                .disabled(!isSelected)
        }
    }

    private func failuresCard(_ report: CleanupReport) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(title: "Could not remove", subtitle: "These items are still in place.")
            ForEach(report.failures.prefix(8)) { failure in
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.amber)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(Format.abbreviatedPath(failure.path))
                            .font(.caption.monospaced())
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(failure.message)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
            }
            if report.failures.count > 8 {
                Text("+ \(report.failures.count - 8) more")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .lumoraCard()
    }
}
