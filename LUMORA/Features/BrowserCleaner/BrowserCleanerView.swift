//
//  BrowserCleanerView.swift
//  LUMORA
//
//  Review browser caches and privacy traces per browser and per profile. Only
//  caches are preselected. Running browsers are protected until the user quits
//  them, because writing to a live profile can corrupt it.
//

import SwiftUI
import AppKit
import Combine
import os

@MainActor
final class BrowserCleanerModel: ObservableObject {
    enum Phase: Equatable { case idle, scanning, results }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var artifacts: [BrowserArtifact] = []
    @Published private(set) var installed: Set<BrowserKind> = []
    @Published private(set) var running: Set<BrowserKind> = []
    @Published var selected: Set<String> = []
    @Published var search = ""
    @Published var browserFilter: BrowserKind?
    @Published var categoryFilter: BrowserArtifactCategory?
    @Published var progress = ScanProgress.phase("Ready")
    @Published private(set) var isCleaning = false
    @Published var showConfirmation = false
    @Published var lastReport: CleanupReport?

    private var scanTask: Task<Void, Never>?
    private var currentSession: String?

    var filteredArtifacts: [BrowserArtifact] {
        let needle = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return artifacts.filter { artifact in
            if let browserFilter, artifact.browser != browserFilter { return false }
            if let categoryFilter, artifact.category != categoryFilter { return false }
            if needle.isEmpty { return true }
            return artifact.name.lowercased().contains(needle)
                || artifact.path.lowercased().contains(needle)
                || artifact.profile.lowercased().contains(needle)
        }
    }

    var displayedBrowsers: [BrowserKind] {
        BrowserKind.allCases.filter { browser in
            installed.contains(browser) || artifacts.contains { $0.browser == browser }
        }
    }

    var selectedArtifacts: [BrowserArtifact] { artifacts.filter { selected.contains($0.id) } }
    var selectedBytes: Int64 { selectedArtifacts.reduce(0) { $0 + $1.size } }
    var cacheBytes: Int64 { artifacts.filter { $0.category == .cache }.reduce(0) { $0 + $1.size } }
    var privacyCount: Int { artifacts.filter { $0.category != .cache }.count }

    func bytes(for browser: BrowserKind) -> Int64 {
        artifacts.filter { $0.browser == browser }.reduce(0) { $0 + $1.size }
    }

    func cacheBytes(for browser: BrowserKind) -> Int64 {
        artifacts.filter { $0.browser == browser && $0.category == .cache }.reduce(0) { $0 + $1.size }
    }

    func count(for browser: BrowserKind) -> Int {
        artifacts.filter { $0.browser == browser }.count
    }

    func isRunning(_ browser: BrowserKind) -> Bool { running.contains(browser) }

    func allCachesSelected(for browser: BrowserKind) -> Bool {
        let caches = artifacts.filter { $0.browser == browser && $0.category == .cache }
        return !caches.isEmpty && caches.allSatisfy { selected.contains($0.id) }
    }

    // MARK: - Scan

    func scan(scanStore: ScanStore) {
        scanTask?.cancel()
        phase = .scanning
        artifacts = []
        selected = []
        lastReport = nil
        progress = .phase("Looking for browser profiles")
        running = BrowserService.runningBrowsers()
        let session = try? scanStore.startSession(kind: .browserCleaner)
        currentSession = session

        scanTask = Task { [weak self] in
            guard let self else { return }
            let runningSnapshot = self.running
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try BrowserService.scan(running: runningSnapshot) { [weak self] progress in
                        Task { @MainActor [weak self] in
                            self?.progress = progress
                        }
                    }
                }.value
                guard !Task.isCancelled else { return }
                self.artifacts = result.artifacts
                self.installed = result.installed
                self.running = result.running
                self.selected = Set(result.artifacts.filter {
                    $0.defaultSelected && !result.running.contains($0.browser)
                }.map(\.id))
                self.phase = .results
                self.progress = ScanProgress(
                    phase: "Scan complete",
                    itemsScanned: result.artifacts.count,
                    bytesFound: result.totalBytes,
                    fraction: 1
                )
                if let session {
                    try? scanStore.finishSession(
                        id: session,
                        status: .completed,
                        itemsFound: result.artifacts.count,
                        bytesFound: result.totalBytes
                    )
                    let records = result.artifacts.prefix(200).map { artifact in
                        ScanResultRecord(
                            id: UUID().uuidString,
                            sessionID: session,
                            category: .privacy,
                            title: "\(artifact.browser.shortTitle) \(artifact.category.title)",
                            detail: artifact.profile,
                            path: artifact.path,
                            sizeBytes: artifact.size,
                            risk: artifact.category.risk,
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
                self.progress = .phase("Scan failed")
                AppLog.scanner.error("Browser scan failed: \(error.localizedDescription, privacy: .public)")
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

    func toggle(_ artifact: BrowserArtifact) {
        guard !running.contains(artifact.browser) else { return }
        if selected.contains(artifact.id) {
            selected.remove(artifact.id)
        } else {
            selected.insert(artifact.id)
        }
    }

    func toggleCaches(for browser: BrowserKind) {
        guard !running.contains(browser) else { return }
        let ids = Set(artifacts.filter { $0.browser == browser && $0.category == .cache }.map(\.id))
        if ids.isSubset(of: selected) {
            selected.subtract(ids)
        } else {
            selected.formUnion(ids)
        }
    }

    func selectCachesEverywhere() {
        let ids = Set(artifacts.filter { $0.category == .cache && !running.contains($0.browser) }.map(\.id))
        selected.formUnion(ids)
    }

    func selectAll() {
        selected = Set(artifacts.filter { !running.contains($0.browser) }.map(\.id))
    }

    func deselectAll() {
        selected.removeAll()
    }

    // MARK: - Quit

    func quit(_ browser: BrowserKind) {
        let apps = NSWorkspace.shared.runningApplications.filter { app in
            guard let bundle = app.bundleIdentifier else { return false }
            return browser.bundleIdentifiers.contains(bundle)
        }
        for app in apps { app.terminate() }
        Task {
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            self.running = BrowserService.runningBrowsers()
        }
    }

    // MARK: - Clean

    func requestClean(settings: SettingsStore) {
        guard !selected.isEmpty else { return }
        if settings.confirmBeforeCleaning {
            showConfirmation = true
        } else {
            performClean(settings: settings, scanStore: nil, activity: nil, appState: nil)
        }
    }

    func performClean(
        settings: SettingsStore,
        scanStore: ScanStore?,
        activity: ActivityCenter?,
        appState: AppState?
    ) {
        guard !selected.isEmpty, !isCleaning else { return }
        let targets = selectedArtifacts.filter { !running.contains($0.browser) }
        guard !targets.isEmpty else { return }
        let roots = BrowserService.allowedRoots(for: targets)
        let session = currentSession
        isCleaning = true
        let ids = Set(targets.map(\.id))

        Task {
            let report = await Task.detached(priority: .userInitiated) {
                CleanupEngine.trash(
                    targets.map(\.url),
                    allowedRoots: roots,
                    allowPersonalData: true
                ) { [weak self] _, _ in
                    Task { @MainActor [weak self] in
                        self?.progress = ScanProgress(phase: "Clearing browser data")
                    }
                }
            }.value

            let failed = Set(report.failures.map(\.path))
            self.artifacts.removeAll { ids.contains($0.id) && !failed.contains($0.path) }
            self.selected = self.selected.intersection(Set(self.artifacts.map(\.id)))
            self.lastReport = report
            self.isCleaning = false
            self.progress = ScanProgress(
                phase: report.removedItems > 0 ? "Cleared \(report.removedItems) item\(report.removedItems == 1 ? "" : "s")" : "Nothing removed",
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
                "privacy",
                "Cleared \(report.removedItems) browser item\(report.removedItems == 1 ? "" : "s")",
                details: "Recovered \(Format.bytes(report.freedBytes))"
            )
            if report.removedItems > 0 {
                appState?.show(.success(
                    "Browser data cleared",
                    message: "\(Format.bytes(report.freedBytes)) moved to the Trash. Passwords were never touched."
                ))
            }
            if !report.failures.isEmpty {
                appState?.show(.warning(
                    "Some browser files were locked",
                    message: "\(report.failures.count) item\(report.failures.count == 1 ? "" : "s") could not be removed. Quit the browser and try again."
                ))
            }
        }
    }
}

struct BrowserCleanerView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var appState: AppState
    @StateObject private var model = BrowserCleanerModel()

    var body: some View {
        ModulePage {
            ModuleHeader(
                "Browser Cleaner",
                subtitle: "Clear caches and browsing traces without touching passwords or Keychain data.",
                icon: "safari"
            ) {
                if model.phase == .scanning {
                    Button("Cancel") { model.cancelScan() }
                        .buttonStyle(SecondaryActionButtonStyle(compact: true))
                } else {
                    Button {
                        model.scan(scanStore: environment.scanStore)
                    } label: {
                        Label(model.phase == .results ? "Rescan" : "Scan", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(PrimaryActionButtonStyle(compact: true))
                }
            }

            InlineNotice(
                kind: .info,
                message: "Only caches are selected automatically. History, cookies, and site storage are opt-in because removing them can sign you out or change site behavior. LUMORA never reads or removes saved passwords."
            )

            if model.phase == .scanning {
                ProgressBanner(
                    message: model.progress.phase,
                    detail: model.progress.currentPath.map(Format.abbreviatedPath) ?? "\(Format.number(model.progress.itemsScanned)) artifacts measured",
                    fraction: model.progress.fraction,
                    onCancel: { model.cancelScan() }
                )
            }

            if model.phase == .idle {
                EmptyStateView(
                    icon: "safari",
                    title: "No browser scan yet",
                    message: "LUMORA reads only the local profile folders of browsers installed on this Mac. Nothing is uploaded.",
                    actionTitle: "Scan Browsers",
                    action: { model.scan(scanStore: environment.scanStore) }
                )
                .lumoraCard()
            }

            if model.phase == .results {
                if model.artifacts.isEmpty {
                    EmptyStateView(
                        icon: "checkmark.seal",
                        title: "Nothing to clean",
                        message: model.installed.isEmpty
                            ? "LUMORA did not find a supported browser on this Mac."
                            : "The supported browsers have no measurable local caches or traces."
                    )
                    .lumoraCard()
                } else {
                    summary
                    if !model.running.isEmpty {
                        runningNotice
                    }
                    browserCards
                    artifactList
                }
            }
        }
        .task {
            if model.phase == .idle {
                model.scan(scanStore: environment.scanStore)
            }
        }
        .confirmationDialog(
            "Clear \(model.selected.count) browser item\(model.selected.count == 1 ? "" : "s")?",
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
            Text("Caches rebuild automatically. Clearing history, cookies, or site storage can sign you out and reset site preferences. No passwords or Keychain entries are included.")
        }
    }

    private var summary: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: 12)], spacing: 12) {
            StatTile(
                title: "Browsers",
                value: "\(model.displayedBrowsers.count)",
                detail: model.displayedBrowsers.map(\.shortTitle).joined(separator: ", "),
                symbol: "safari",
                tint: Palette.sky
            )
            StatTile(
                title: "Cache",
                value: Format.bytes(model.cacheBytes),
                detail: "Safe to rebuild",
                symbol: "shippingbox",
                tint: Palette.cyan
            )
            StatTile(
                title: "Privacy traces",
                value: "\(model.privacyCount)",
                detail: "History, cookies, and site data",
                symbol: "hand.raised",
                tint: Palette.violet
            )
            StatTile(
                title: "Selected",
                value: Format.bytes(model.selectedBytes),
                detail: "\(model.selected.count) item\(model.selected.count == 1 ? "" : "s")",
                symbol: "checkmark.circle",
                tint: Palette.mint
            )
        }
    }

    private var runningNotice: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Palette.amber)
            VStack(alignment: .leading, spacing: 3) {
                Text(model.running.count == 1 ? "One browser is open" : "\(model.running.count) browsers are open")
                    .font(.callout.weight(.semibold))
                Text("LUMORA will not modify a live profile. Quit the browser from its card, or close it yourself, then rescan.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Palette.amber.opacity(0.09)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.amber.opacity(0.25), lineWidth: 0.75))
    }

    private var browserCards: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 238), spacing: 12)], spacing: 12) {
            ForEach(model.displayedBrowsers) { browser in
                browserCard(browser)
            }
        }
    }

    private func browserCard(_ browser: BrowserKind) -> some View {
        let isRunning = model.isRunning(browser)
        let cachesSelected = model.allCachesSelected(for: browser)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(browser.accent.opacity(0.13))
                    Image(systemName: browser.icon)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(browser.accent)
                }
                .frame(width: 32, height: 32)
                VStack(alignment: .leading, spacing: 1) {
                    Text(browser.shortTitle)
                        .font(.callout.weight(.semibold))
                    Text(isRunning ? "Open" : "\(model.count(for: browser)) artifacts")
                        .font(.caption2)
                        .foregroundStyle(isRunning ? Palette.amber : .secondary)
                }
                Spacer()
                if isRunning {
                    Button("Quit") { model.quit(browser) }
                        .buttonStyle(SecondaryActionButtonStyle(compact: true))
                        .controlSize(.small)
                }
            }
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(Format.bytes(model.bytes(for: browser)))
                        .font(.system(size: 19, weight: .semibold, design: .rounded))
                    Text("\(Format.bytes(model.cacheBytes(for: browser))) cache")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                Spacer()
                Button {
                    model.toggleCaches(for: browser)
                } label: {
                    Text(cachesSelected ? "Selected" : "Select cache")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(isRunning ? Palette.secondaryText : (cachesSelected ? Palette.accent : .secondary))
                }
                .buttonStyle(.plain)
                .disabled(isRunning || model.cacheBytes(for: browser) == 0)
            }
            .opacity(isRunning ? 0.6 : 1)
        }
        .padding(13)
        .background(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous).fill(Palette.card))
        .overlay(
            RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
                .strokeBorder(Palette.separator.opacity(0.55), lineWidth: 0.75)
        )
        .accessibilityElement(children: .contain)
    }

    private var artifactList: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle(
                title: "Details",
                subtitle: "Choose exactly what to clear",
                trailing: "\(model.filteredArtifacts.count) shown"
            )
            HStack(spacing: 8) {
                SearchField(text: $model.search, placeholder: "Filter artifacts")
                    .frame(maxWidth: 280)
                Picker("Browser", selection: $model.browserFilter) {
                    Text("All browsers").tag(BrowserKind?.none)
                    ForEach(model.displayedBrowsers) { browser in
                        Text(browser.shortTitle).tag(Optional(browser))
                    }
                }
                .labelsHidden()
                .frame(width: 145)
                Picker("Category", selection: $model.categoryFilter) {
                    Text("All categories").tag(BrowserArtifactCategory?.none)
                    ForEach(BrowserArtifactCategory.allCases) { category in
                        Text(category.title).tag(Optional(category))
                    }
                }
                .labelsHidden()
                .frame(width: 165)
                Spacer()
                Menu {
                    Button("Select Caches Everywhere") { model.selectCachesEverywhere() }
                    Button("Select Everything Cleanable") { model.selectAll() }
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
                            Text("Clearing…")
                        }
                    } else {
                        Label("Clear \(model.selected.count)", systemImage: "trash")
                    }
                }
                .buttonStyle(PrimaryActionButtonStyle(compact: true))
                .disabled(model.selected.isEmpty || model.isCleaning)
            }

            DividerLine()

            if model.filteredArtifacts.isEmpty {
                Text("No artifacts match this filter.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(model.filteredArtifacts) { artifact in
                            artifactRow(artifact)
                            DividerLine()
                        }
                    }
                }
                .frame(maxHeight: 480)
            }
        }
        .lumoraCard()
    }

    private func artifactRow(_ artifact: BrowserArtifact) -> some View {
        let isSelected = model.selected.contains(artifact.id)
        let isRunning = model.isRunning(artifact.browser)
        return HStack(spacing: 10) {
            Button {
                model.toggle(artifact)
            } label: {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(isRunning ? Palette.tertiaryText : (isSelected ? Palette.accent : Palette.tertiaryText))
            }
            .buttonStyle(.plain)
            .disabled(isRunning)
            .accessibilityLabel(isSelected ? "Deselect \(artifact.name)" : "Select \(artifact.name)")

            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(artifact.browser.accent.opacity(0.12))
                Image(systemName: artifact.category.icon)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(artifact.browser.accent)
            }
            .frame(width: 24, height: 24)

            VStack(alignment: .leading, spacing: 2) {
                Text(artifact.category.title)
                    .font(.callout.weight(.medium))
                Text("\(artifact.browser.shortTitle) · \(artifact.profile) · \(artifact.name)")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            if isRunning {
                Badge(text: "Quit to clean", tint: Palette.amber)
            }
            RiskBadge(risk: artifact.category.risk)
            Text(Format.bytes(artifact.size))
                .font(.caption.weight(.medium).monospacedDigit())
                .frame(width: 76, alignment: .trailing)
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([artifact.url])
            } label: {
                Image(systemName: "arrow.right.circle")
                    .font(.system(size: 12))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help(artifact.category.detail)
            .accessibilityLabel("Reveal in Finder")
        }
        .padding(.vertical, 7)
        .opacity(isRunning ? 0.7 : 1)
    }
}
