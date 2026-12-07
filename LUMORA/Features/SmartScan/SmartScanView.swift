//
//  SmartScanView.swift
//  LUMORA
//
//  One guided scan across the real engines. Findings are measured on-device,
//  nothing is removed without confirmation, and deep findings hand off to the
//  dedicated module for careful review.
//

import SwiftUI
import AppKit
import Combine
import os

@MainActor
final class SmartScanModel: ObservableObject {
    enum Phase: Equatable { case idle, scanning, results }

    @Published private(set) var plan: SmartScanPlan = .quick
    @Published private(set) var options: SmartScanOptions = .quick
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var result: SmartScanResult?
    @Published private(set) var progress = ScanProgress.phase("Ready")
    @Published var selectedJunk: Set<String> = []
    @Published var selectedBrowser: Set<String> = []
    @Published var showCleanConfirmation = false
    @Published private(set) var isCleaning = false
    @Published private(set) var lastReport: CleanupReport?
    @Published var errorMessage: String?

    private var scanTask: Task<Void, Never>?
    private var currentSession: String?

    var selectedJunkItems: [JunkItem] {
        (result?.junk?.items ?? []).filter { selectedJunk.contains($0.path) }
    }

    var selectedBrowserArtifacts: [BrowserArtifact] {
        (result?.browserCaches ?? []).filter { selectedBrowser.contains($0.path) }
    }

    var selectedCount: Int { selectedJunkItems.count + selectedBrowserArtifacts.count }
    var selectedBytes: Int64 {
        selectedJunkItems.reduce(0) { $0 + $1.size } + selectedBrowserArtifacts.reduce(0) { $0 + $1.size }
    }

    func setPlan(_ newPlan: SmartScanPlan) {
        guard phase != .scanning else { return }
        plan = newPlan
        options = SmartScanOptions.preset(for: newPlan)
    }

    func setOption(_ keyPath: WritableKeyPath<SmartScanOptions, Bool>, _ value: Bool) {
        guard plan == .custom else { return }
        options[keyPath: keyPath] = value
    }

    func scan(settings: SettingsStore, exclusions: [String], scanStore: ScanStore) {
        guard phase != .scanning else { return }
        scanTask?.cancel()
        phase = .scanning
        result = nil
        selectedJunk = []
        selectedBrowser = []
        lastReport = nil
        errorMessage = nil
        progress = .phase("Preparing \(plan.title) Smart Scan")

        let planSnapshot = plan
        let optionsSnapshot = options
        let sensitivity = settings.sensitivity
        let duplicateMinSize = settings.duplicateMinSize
        let largeFileMinSize = settings.largeFileMinSize
        let blurThreshold = settings.photoBlurThreshold
        let darkThreshold = settings.photoDarkThreshold
        let running = BrowserService.runningBrowsers()
        let session = try? scanStore.startSession(kind: planSnapshot.scanKind, note: "Plan: \(planSnapshot.title)")
        currentSession = session

        scanTask = Task { [weak self] in
            guard let self else { return }
            do {
                let output = try await Task.detached(priority: .userInitiated) {
                    try SmartScanService.scan(
                        plan: planSnapshot,
                        options: optionsSnapshot,
                        sensitivity: sensitivity,
                        exclusions: exclusions,
                        runningBrowsers: running,
                        duplicateMinSize: duplicateMinSize,
                        largeFileMinSize: largeFileMinSize,
                        blurThreshold: blurThreshold,
                        darkThreshold: darkThreshold
                    ) { progress in
                        Task { @MainActor in self.progress = progress }
                    }
                }.value

                guard !Task.isCancelled else { return }
                self.result = output
                self.selectedJunk = Set(output.junkDefaults.map(\.path))
                self.selectedBrowser = Set(output.browserCaches.map(\.path))
                self.phase = .results
                self.progress = ScanProgress(
                    phase: output.itemsFound == 0 ? "Nothing found" : "Scan complete",
                    itemsScanned: output.itemsFound,
                    bytesFound: output.bytesFound,
                    fraction: 1
                )
                if let session {
                    self.record(output, session: session, scanStore: scanStore)
                }
                AppLog.scanner.info("Smart Scan finished in \(output.duration, privacy: .public)s")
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
                self.errorMessage = error.localizedDescription
                AppLog.scanner.error("Smart Scan failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func cancel() {
        scanTask?.cancel()
        scanTask = nil
        phase = .idle
        progress = .phase("Scan cancelled")
    }

    func toggleJunk(_ item: JunkItem) {
        if selectedJunk.contains(item.path) {
            selectedJunk.remove(item.path)
        } else {
            selectedJunk.insert(item.path)
        }
    }

    func toggleBrowser(_ artifact: BrowserArtifact) {
        if selectedBrowser.contains(artifact.path) {
            selectedBrowser.remove(artifact.path)
        } else {
            selectedBrowser.insert(artifact.path)
        }
    }

    func selectAllCleanable() {
        selectedJunk = Set((result?.junkDefaults ?? []).map(\.path))
        selectedBrowser = Set((result?.browserCaches ?? []).map(\.path))
    }

    func deselectAllCleanable() {
        selectedJunk.removeAll()
        selectedBrowser.removeAll()
    }

    func requestClean() {
        guard selectedCount > 0, !isCleaning else { return }
        showCleanConfirmation = true
    }

    func performClean(scanStore: ScanStore, activity: ActivityCenter, appState: AppState) {
        guard selectedCount > 0, !isCleaning else { return }
        let junkTargets = selectedJunkItems
        let browserTargets = selectedBrowserArtifacts
        let targets = junkTargets.map(\.url) + browserTargets.map(\.url)
        var roots = Set<URL>()
        for item in junkTargets {
            for root in item.category.allowedRoots { roots.insert(root.standardizedFileURL) }
        }
        for root in BrowserService.allowedRoots(for: browserTargets) { roots.insert(root.standardizedFileURL) }
        guard !targets.isEmpty, !roots.isEmpty else { return }

        isCleaning = true
        let session = currentSession
        let targetPaths = Set(targets.map { $0.standardizedFileURL.path })
        let rootList = Array(roots)

        Task {
            let report = await Task.detached(priority: .userInitiated) {
                CleanupEngine.trash(targets, allowedRoots: rootList, allowPersonalData: false)
            }.value

            let failed = Set(report.failures.map(\.path))
            let removedPaths = targetPaths.subtracting(failed)

            if var junk = self.result?.junk {
                junk.items.removeAll { removedPaths.contains(URL(fileURLWithPath: $0.path).standardizedFileURL.path) }
                self.result?.junk = junk
            }
            if var browser = self.result?.browser {
                browser.artifacts.removeAll { removedPaths.contains(URL(fileURLWithPath: $0.path).standardizedFileURL.path) }
                self.result?.browser = browser
            }
            self.selectedJunk = self.selectedJunk.filter { !removedPaths.contains(URL(fileURLWithPath: $0).standardizedFileURL.path) }
            self.selectedBrowser = self.selectedBrowser.filter { !removedPaths.contains(URL(fileURLWithPath: $0).standardizedFileURL.path) }
            self.lastReport = report
            self.isCleaning = false

            try? scanStore.recordCleanup(
                sessionID: session,
                items: report.removedItems,
                bytes: report.freedBytes,
                status: report.succeeded ? .cleaned : .completed,
                details: report.failures.isEmpty ? nil : report.failures.prefix(20).map { "\($0.path): \($0.message)" }.joined(separator: "\n")
            )
            activity.log(
                "cleanup",
                "Smart Scan cleaned \(report.removedItems) item\(report.removedItems == 1 ? "" : "s")",
                details: "Recovered \(Format.bytes(report.freedBytes))"
            )
            if report.removedItems > 0 {
                appState.show(.success(
                    "Moved to Trash",
                    message: "\(Format.bytes(report.freedBytes)) can be recovered from the Trash."
                ))
            }
            if !report.failures.isEmpty {
                appState.show(.warning(
                    "Some items were not removed",
                    message: "\(report.failures.count) item\(report.failures.count == 1 ? "" : "s") could not be moved."
                ))
            }
        }
    }

    // MARK: - History

    private func record(_ result: SmartScanResult, session: String, scanStore: ScanStore) {
        var records: [ScanResultRecord] = []

        for item in (result.junk?.items ?? []).prefix(150) {
            records.append(ScanResultRecord(
                id: UUID().uuidString,
                sessionID: session,
                category: .junk,
                title: item.name,
                detail: item.category.title,
                path: item.path,
                sizeBytes: item.size,
                risk: item.risk,
                actionable: true
            ))
        }
        for artifact in (result.browser?.artifacts ?? []).prefix(80) where artifact.size > 0 {
            records.append(ScanResultRecord(
                id: UUID().uuidString,
                sessionID: session,
                category: .privacy,
                title: artifact.name,
                detail: "\(artifact.browser.shortTitle) · \(artifact.category.title)",
                path: artifact.path,
                sizeBytes: artifact.size,
                risk: artifact.category.risk,
                actionable: true
            ))
        }
        for item in (result.trash?.items ?? []).prefix(50) {
            records.append(ScanResultRecord(
                id: UUID().uuidString,
                sessionID: session,
                category: .storage,
                title: item.name,
                detail: "In the Trash",
                path: item.path,
                sizeBytes: item.size,
                risk: .medium,
                actionable: false
            ))
        }
        for item in (result.startup?.items ?? []).prefix(50) {
            records.append(ScanResultRecord(
                id: UUID().uuidString,
                sessionID: session,
                category: .performance,
                title: item.label,
                detail: "\(item.scope.title) · \(item.stateTitle)",
                path: item.path,
                sizeBytes: 0,
                risk: .low,
                actionable: false
            ))
        }
        for group in (result.duplicates?.groups ?? []).prefix(80) {
            records.append(ScanResultRecord(
                id: UUID().uuidString,
                sessionID: session,
                category: .storage,
                title: group.name,
                detail: "\(group.files.count) identical copies",
                path: group.files.first?.path,
                sizeBytes: group.wastedBytes,
                risk: .medium,
                actionable: false
            ))
        }
        for file in (result.largeFiles ?? []).prefix(50) {
            records.append(ScanResultRecord(
                id: UUID().uuidString,
                sessionID: session,
                category: .storage,
                title: file.name,
                detail: Format.abbreviatedPath(file.path),
                path: file.path,
                sizeBytes: file.size,
                risk: .low,
                actionable: false
            ))
        }
        for asset in (result.photos?.assets ?? []).prefix(80) where !asset.issues.isEmpty {
            records.append(ScanResultRecord(
                id: UUID().uuidString,
                sessionID: session,
                category: .photos,
                title: asset.name,
                detail: asset.issues.map(\.title).sorted().joined(separator: ", "),
                path: asset.path,
                sizeBytes: asset.size,
                risk: .low,
                actionable: false
            ))
        }

        try? scanStore.addResults(records, sessionID: session)
        try? scanStore.finishSession(
            id: session,
            status: .completed,
            itemsFound: result.itemsFound,
            bytesFound: result.bytesFound,
            note: "Plan: \(result.plan.title)\(result.truncated ? " · item limit reached" : "")"
        )
    }
}

// MARK: - View

struct SmartScanView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var appState: AppState
    @StateObject private var model = SmartScanModel()

    var body: some View {
        ModulePage {
            ModuleHeader(
                "Smart Scan",
                subtitle: "One pass across the real cleaners, with every finding measured on this Mac.",
                icon: "sparkles"
            ) {
                if model.phase == .scanning {
                    Button("Cancel") { model.cancel() }
                        .buttonStyle(SecondaryActionButtonStyle(compact: true))
                } else {
                    Button {
                        model.scan(
                            settings: environment.settings,
                            exclusions: environment.exclusions.paths,
                            scanStore: environment.scanStore
                        )
                    } label: {
                        Label(model.phase == .results ? "Scan Again" : "Start Scan", systemImage: "sparkles")
                    }
                    .buttonStyle(PrimaryActionButtonStyle(compact: true))
                }
            }

            InlineNotice(
                kind: .info,
                message: "Smart Scan runs the same engines as Clean Clutter, Browser Cleaner, Duplicate Finder, Large File Finder, and Photo Analyzer. It measures and reports; no file is removed until you review and confirm."
            )

            if let errorMessage = model.errorMessage {
                InlineNotice(kind: .error, message: errorMessage)
            }

            planCard

            if model.phase == .scanning {
                ProgressBanner(
                    message: model.progress.phase,
                    detail: model.progress.currentPath.map(Format.abbreviatedPath)
                        ?? "\(Format.number(model.progress.itemsScanned)) items · \(Format.bytes(model.progress.bytesFound))",
                    fraction: model.progress.fraction,
                    onCancel: { model.cancel() }
                )
            }

            if model.phase == .results, let result = model.result {
                summary(result)
                if result.trashBytes > 0 {
                    trashCard(result)
                }
                if result.startup != nil {
                    startupCard(result)
                }
                cleanableCard(result)
                if result.options.duplicates || result.options.largeFiles || result.options.photos {
                    deepCard(result)
                }
                if result.truncated {
                    InlineNotice(kind: .info, message: "One or more engines reached an item limit. Sizes reflect what was read; open the dedicated module to scan a narrower folder.")
                }
                if let report = model.lastReport {
                    resultCard(report)
                }
            }
        }
        .confirmationDialog(
            "Move \(model.selectedCount) selected item\(model.selectedCount == 1 ? "" : "s") to the Trash?",
            isPresented: $model.showCleanConfirmation,
            titleVisibility: .visible
        ) {
            Button("Move to Trash") {
                model.performClean(
                    scanStore: environment.scanStore,
                    activity: environment.activity,
                    appState: appState
                )
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(Format.bytes(model.selectedBytes)) will be recoverable from the Trash until you empty it. Files in the Trash, duplicate groups, large files, and photos are not removed by Smart Scan.")
        }
    }

    // MARK: - Plan

    private var planCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker("Plan", selection: Binding(
                    get: { model.plan },
                    set: { model.setPlan($0) }
                )) {
                    ForEach(SmartScanPlan.allCases) { plan in
                        Text(plan.title).tag(plan)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 320)
                Spacer()
                Text(model.plan.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 420, alignment: .trailing)
            }

            DividerLine()

            if model.plan == .custom {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: 10)], spacing: 8) {
                    optionToggle("Junk files", symbol: "trash.slash", keyPath: \.junk)
                    optionToggle("Browser caches", symbol: "safari", keyPath: \.browser)
                    optionToggle("Trash size", symbol: "trash", keyPath: \.trash)
                    optionToggle("Startup items", symbol: "power", keyPath: \.startup)
                    optionToggle("Duplicates", symbol: "doc.on.doc", keyPath: \.duplicates)
                    optionToggle("Large files", symbol: "doc", keyPath: \.largeFiles)
                    optionToggle("Photo quality", symbol: "photo.on.rectangle", keyPath: \.photos)
                }
            } else {
                HStack(spacing: 14) {
                    planFeature("Junk files", symbol: "trash.slash", included: model.options.junk)
                    planFeature("Browser caches", symbol: "safari", included: model.options.browser)
                    planFeature("Trash", symbol: "trash", included: model.options.trash)
                    planFeature("Startup", symbol: "power", included: model.options.startup)
                    if model.plan == .deep {
                        planFeature("Duplicates", symbol: "doc.on.doc", included: model.options.duplicates)
                        planFeature("Large files", symbol: "doc", included: model.options.largeFiles)
                        planFeature("Photos", symbol: "photo.on.rectangle", included: model.options.photos)
                    }
                    Spacer()
                }
            }

            HStack {
                Text(model.plan == .deep
                     ? "Deep adds duplicate hashing, large-file listing, and on-device Vision analysis. It can take several minutes on a large library."
                     : "Quick is read-only until you confirm the cleanup step.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Spacer()
                if model.phase != .scanning {
                    Button {
                        model.scan(
                            settings: environment.settings,
                            exclusions: environment.exclusions.paths,
                            scanStore: environment.scanStore
                        )
                    } label: {
                        Label("Start \(model.plan.title) Scan", systemImage: "sparkles")
                    }
                    .buttonStyle(PrimaryActionButtonStyle(compact: true))
                }
            }
        }
        .lumoraCard()
    }

    private func optionToggle(
        _ title: String,
        symbol: String,
        keyPath: WritableKeyPath<SmartScanOptions, Bool>
    ) -> some View {
        let binding = Binding(
            get: { model.options[keyPath: keyPath] },
            set: { model.setOption(keyPath, $0) }
        )
        return Toggle(isOn: binding) {
            Label(title, systemImage: symbol)
                .font(.callout)
        }
        .toggleStyle(.switch)
        .controlSize(.small)
    }

    private func planFeature(_ title: String, symbol: String, included: Bool) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(included ? Palette.accent : Palette.tertiaryText)
            Text(title)
                .font(.caption)
                .foregroundStyle(included ? Palette.secondaryText : Palette.tertiaryText)
        }
    }

    // MARK: - Summary

    private func summary(_ result: SmartScanResult) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 176), spacing: 12)], spacing: 12) {
            StatTile(
                title: "Cleanable now",
                value: Format.bytes(result.cleanableBytes),
                detail: "\(Format.number(result.cleanableCount)) safe junk items",
                symbol: "sparkles",
                tint: Palette.mint
            )
            StatTile(
                title: "Junk found",
                value: Format.bytes(result.junkBytes),
                detail: "\(Format.number(result.junk?.items.count ?? 0)) items in caches, logs, and build data",
                symbol: "trash.slash",
                tint: Palette.cyan
            )
            StatTile(
                title: "Browser data",
                value: Format.bytes(result.browserBytes),
                detail: "Caches selected; history and cookies left alone",
                symbol: "safari",
                tint: Palette.violet
            )
            StatTile(
                title: "Trash",
                value: Format.bytes(result.trashBytes),
                detail: "\(Format.number(result.trash?.items.count ?? 0)) items, emptied only by you",
                symbol: "trash",
                tint: Palette.amber
            )
            if result.options.duplicates {
                StatTile(
                    title: "Duplicates",
                    value: Format.bytes(result.duplicateBytes),
                    detail: "\(Format.number(result.duplicates?.duplicateFiles ?? 0)) extra copies",
                    symbol: "doc.on.doc",
                    tint: Palette.sky
                )
            }
            if result.options.largeFiles {
                StatTile(
                    title: "Large files",
                    value: Format.bytes(result.largeFileBytes),
                    detail: "\(Format.number(result.largeFiles?.count ?? 0)) files above your threshold",
                    symbol: "doc",
                    tint: Palette.sky
                )
            }
            if result.options.photos {
                StatTile(
                    title: "Photo issues",
                    value: Format.number(result.photoIssues),
                    detail: "\(Format.number(result.photos?.assets.count ?? 0)) photos analyzed on-device",
                    symbol: "photo.on.rectangle",
                    tint: Palette.mint
                )
            }
            StatTile(
                title: "Duration",
                value: Format.duration(result.duration),
                detail: result.plan.title + " scan",
                symbol: "clock",
                tint: Palette.secondaryText
            )
        }
    }

    private func trashCard(_ result: SmartScanResult) -> some View {
        HStack(alignment: .top, spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Palette.amber.opacity(0.13))
                Image(systemName: "trash")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.amber)
            }
            .frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 5) {
                Text("\(Format.bytes(result.trashBytes)) in the Trash")
                    .font(.callout.weight(.semibold))
                Text("Smart Scan never empties the Trash. Review the items in Trash Manager first; emptying is permanent.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button("Open Trash Manager") {
                appState.navigate(to: .trashManager)
            }
            .buttonStyle(SecondaryActionButtonStyle(compact: true))
        }
        .lumoraCard()
    }

    private func startupCard(_ result: SmartScanResult) -> some View {
        HStack(alignment: .top, spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Palette.violet.opacity(0.13))
                Image(systemName: "power")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.violet)
            }
            .frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 5) {
                Text("\(result.startup?.items.count ?? 0) startup items")
                    .font(.callout.weight(.semibold))
                Text("\(result.startup?.runningCount ?? 0) running · \(result.startup?.userAgentCount ?? 0) user agents. Review and disable them individually in Startup Manager.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button("Open Startup Manager") {
                appState.navigate(to: .startupManager)
            }
            .buttonStyle(SecondaryActionButtonStyle(compact: true))
        }
        .lumoraCard()
    }

    // MARK: - Cleanable

    private func cleanableCard(_ result: SmartScanResult) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                SectionTitle(
                    title: "Safe to clean",
                    subtitle: "\(Format.number(model.selectedCount)) selected · \(Format.bytes(model.selectedBytes))"
                )
                Spacer()
                Button("Select All") { model.selectAllCleanable() }
                    .buttonStyle(SecondaryActionButtonStyle(compact: true))
                Button("Deselect All") { model.deselectAllCleanable() }
                    .buttonStyle(SecondaryActionButtonStyle(compact: true))
                Button {
                    model.requestClean()
                } label: {
                    if model.isCleaning {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Cleaning…")
                        }
                    } else {
                        Label("Move to Trash", systemImage: "trash")
                    }
                }
                .buttonStyle(PrimaryActionButtonStyle(compact: true))
                .disabled(model.selectedCount == 0 || model.isCleaning)
            }
            DividerLine()

            let junkDefaults = result.junkDefaults
            let caches = result.browserCaches

            if junkDefaults.isEmpty && caches.isEmpty {
                Text("No default-safe junk or browser cache was found.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(junkDefaults) { item in
                            cleanRow(
                                title: item.name,
                                detail: item.category.title,
                                path: item.path,
                                size: item.size,
                                symbol: item.category.icon,
                                tint: Palette.cyan,
                                isOn: model.selectedJunk.contains(item.path),
                                toggle: { model.toggleJunk(item) }
                            )
                            DividerLine()
                        }
                        ForEach(caches) { artifact in
                            cleanRow(
                                title: artifact.name,
                                detail: "\(artifact.browser.shortTitle) · Cache",
                                path: artifact.path,
                                size: artifact.size,
                                symbol: "safari",
                                tint: artifact.browser.accent,
                                isOn: model.selectedBrowser.contains(artifact.path),
                                toggle: { model.toggleBrowser(artifact) }
                            )
                            DividerLine()
                        }
                    }
                }
                .frame(maxHeight: 420)
            }

            if !result.browserCaches.isEmpty {
                Text("Browsers that are currently running are excluded from cache cleanup until they quit.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .lumoraCard()
    }

    private func cleanRow(
        title: String,
        detail: String,
        path: String,
        size: Int64,
        symbol: String,
        tint: Color,
        isOn: Bool,
        toggle: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 9) {
            Button(action: toggle) {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 14))
                    .foregroundStyle(isOn ? Palette.accent : Palette.tertiaryText)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isOn ? "Deselect \(title)" : "Select \(title)")

            Image(systemName: symbol)
                .font(.system(size: 10))
                .foregroundStyle(tint)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.callout)
                    .lineLimit(1)
                HStack(spacing: 4) {
                    Text(detail)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    Text("·")
                        .foregroundStyle(.tertiary)
                    Text(Format.abbreviatedPath(path))
                        .font(.caption2.monospaced())
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 6)
            Text(Format.bytes(size))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
            } label: {
                Image(systemName: "arrow.right.circle")
                    .font(.system(size: 10))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.tertiary)
            .accessibilityLabel("Reveal \(title) in Finder")
        }
        .padding(.vertical, 5)
    }

    // MARK: - Deep findings

    private func deepCard(_ result: SmartScanResult) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle(title: "Deep findings", subtitle: "Advisory only — review in the dedicated module")
            DividerLine()
            if result.options.duplicates {
                deepRow(
                    symbol: "doc.on.doc",
                    tint: Palette.sky,
                    title: "\(Format.bytes(result.duplicateBytes)) in duplicate files",
                    detail: "\(Format.number(result.duplicates?.duplicateFiles ?? 0)) extra copies across \(Format.number(result.duplicates?.groups.count ?? 0)) groups. Nothing was removed.",
                    button: "Open Duplicate Finder",
                    action: { appState.navigate(to: .duplicateFinder) }
                )
                DividerLine()
            }
            if result.options.largeFiles {
                let largest = result.largeFiles?.first
                deepRow(
                    symbol: "doc",
                    tint: Palette.violet,
                    title: "\(Format.number(result.largeFiles?.count ?? 0)) large files",
                    detail: largest.map { "Largest: \($0.name) at \(Format.bytes($0.size))." } ?? "No files above your threshold.",
                    button: "Open Large File Finder",
                    action: { appState.navigate(to: .largeFiles) }
                )
                DividerLine()
            }
            if result.options.photos {
                deepRow(
                    symbol: "photo.on.rectangle",
                    tint: Palette.mint,
                    title: "\(Format.number(result.photoIssues)) possible photo issues",
                    detail: "\(Format.number(result.photos?.blurry ?? 0)) soft focus · \(Format.number(result.photos?.dark ?? 0)) dark · \(Format.number(result.photos?.lowContrast ?? 0)) low contrast. Analysis stayed on this Mac.",
                    button: "Open Photo Analyzer",
                    action: { appState.navigate(to: .photoAnalyzer) }
                )
            }
        }
        .lumoraCard()
    }

    private func deepRow(
        symbol: String,
        tint: Color,
        title: String,
        detail: String,
        button: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(tint.opacity(0.13))
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(tint)
            }
            .frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.callout.weight(.medium))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button(button, action: action)
                .buttonStyle(SecondaryActionButtonStyle(compact: true))
        }
        .padding(.vertical, 3)
    }

    // MARK: - Report

    private func resultCard(_ report: CleanupReport) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: report.succeeded ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(report.succeeded ? Palette.mint : Palette.amber)
                Text(report.removedItems > 0
                     ? "Moved \(Format.number(report.removedItems)) item\(report.removedItems == 1 ? "" : "s") to the Trash"
                     : "Nothing was removed")
                    .font(.callout.weight(.semibold))
                Spacer()
                if report.freedBytes > 0 {
                    Text(Format.bytes(report.freedBytes))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            if !report.failures.isEmpty {
                Text("\(report.failures.count) item\(report.failures.count == 1 ? "" : "s") could not be moved. \(report.failures.prefix(3).map(\.message).joined(separator: " · "))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .lumoraCard()
    }
}
