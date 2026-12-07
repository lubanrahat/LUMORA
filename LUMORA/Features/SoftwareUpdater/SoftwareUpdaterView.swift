//
//  SoftwareUpdaterView.swift
//  LUMORA
//
//  Checks only update sources published by installed apps and by Homebrew.
//  Opening a vendor download page is explicit; LUMORA never installs silently.
//

import SwiftUI
import AppKit
import Combine
import os

@MainActor
final class SoftwareUpdaterModel: ObservableObject {
    enum Phase: Equatable { case idle, checking, results }
    enum Tab: String, CaseIterable, Identifiable {
        case apps, homebrew
        var id: String { rawValue }
        var title: String { self == .apps ? "Applications" : "Homebrew" }
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var result: UpdateCheckResult?
    @Published var tab: Tab = .apps
    @Published var selectedBrew: Set<String> = []
    @Published var progress = ScanProgress.phase("Ready")
    @Published private(set) var isUpgrading = false
    @Published private(set) var upgradeLog: String?
    @Published var showUpgradeConfirmation = false
    @Published var errorMessage: String?

    private var checkTask: Task<Void, Never>?

    var appCandidates: [AppUpdateCandidate] { result?.appCandidates ?? [] }
    var brewPackages: [HomebrewPackage] { result?.homebrewPackages ?? [] }
    var selectedBrewPackages: [HomebrewPackage] {
        brewPackages.filter { selectedBrew.contains($0.id) }
    }

    func check(settings: SettingsStore) {
        checkTask?.cancel()
        phase = .checking
        result = nil
        errorMessage = nil
        upgradeLog = nil
        progress = .phase("Reading installed applications")
        let ignored = Set(settings.ignoredUpdates)
        checkTask = Task { [weak self] in
            guard let self else { return }
            let output = await SoftwareUpdaterService.check(ignoredBundleIDs: ignored) { progress in
                Task { @MainActor in self.progress = progress }
            }
            guard !Task.isCancelled else { return }
            self.result = output
            self.selectedBrew = Set(output.homebrewPackages.map(\.id))
            self.phase = .results
            self.tab = output.appCandidates.isEmpty && !output.homebrewPackages.isEmpty ? .homebrew : .apps
            self.progress = ScanProgress(
                phase: output.updateCount == 0 ? "Everything is current" : "\(output.updateCount) updates available",
                itemsScanned: output.appsChecked,
                fraction: 1
            )
        }
    }

    func cancel() {
        checkTask?.cancel()
        checkTask = nil
        phase = .idle
        progress = .phase("Check cancelled")
    }

    func ignore(_ candidate: AppUpdateCandidate, settings: SettingsStore) {
        guard let bundleID = candidate.bundleIdentifier else { return }
        settings.ignoreUpdate(bundleID)
        if var output = result {
            output.appCandidates.removeAll { $0.id == candidate.id }
            result = output
        }
    }

    func openDownload(_ candidate: AppUpdateCandidate, history: UpdateHistoryStore, activity: ActivityCenter) {
        guard let url = candidate.downloadPage else {
            errorMessage = "This feed did not publish a download or release-notes link."
            return
        }
        NSWorkspace.shared.open(url)
        try? history.record(UpdateRecord(
            id: UUID().uuidString,
            appPath: candidate.appPath,
            appName: candidate.appName,
            fromVersion: candidate.currentVersion,
            toVersion: candidate.latestVersion,
            source: URL(string: candidate.feedURL)?.host,
            action: "opened-download",
            date: Date()
        ))
        activity.log("updates", "Opened download for \(candidate.appName)", details: "\(candidate.currentVersion) → \(candidate.latestVersion)")
    }

    func requestUpgrade() {
        guard !selectedBrew.isEmpty else { return }
        showUpgradeConfirmation = true
    }

    func performUpgrade(history: UpdateHistoryStore, activity: ActivityCenter, appState: AppState, settings: SettingsStore) {
        let packages = selectedBrewPackages
        guard !packages.isEmpty, !isUpgrading else { return }
        isUpgrading = true
        upgradeLog = nil
        let packagesSnapshot = packages
        Task {
            let output = await Task.detached(priority: .userInitiated) {
                SoftwareUpdaterService.upgrade(packages: packagesSnapshot) { message in
                    Task { @MainActor in self.progress = .phase(message) }
                }
            }.value
            self.isUpgrading = false
            switch output {
            case .success(let log):
                self.upgradeLog = log
                for package in packagesSnapshot {
                    try? history.record(UpdateRecord(
                        id: UUID().uuidString,
                        appPath: "",
                        appName: package.name,
                        fromVersion: package.installedVersion,
                        toVersion: package.currentVersion,
                        source: "homebrew",
                        action: "upgraded",
                        date: Date()
                    ))
                }
                activity.log("updates", "Upgraded \(packagesSnapshot.count) Homebrew package\(packagesSnapshot.count == 1 ? "" : "s")")
                appState.show(.success(
                    "Homebrew upgraded",
                    message: "\(packagesSnapshot.count) package\(packagesSnapshot.count == 1 ? "" : "s") updated. Checking again for remaining updates."
                ))
                self.check(settings: settings)
            case .failure(let error):
                self.upgradeLog = error.localizedDescription
                self.errorMessage = error.localizedDescription
                appState.show(.error("Homebrew upgrade failed", message: error.localizedDescription))
            }
        }
    }

    func openAppStoreUpdates() {
        NSWorkspace.shared.open(URL(string: "macappstore://showUpdatesPage")!)
    }

    func openSystemUpdates() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Software-Update-Settings.extension")!)
    }
}

struct SoftwareUpdaterView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var appState: AppState
    @StateObject private var model = SoftwareUpdaterModel()

    var body: some View {
        ModulePage {
            ModuleHeader(
                "Software Updater",
                subtitle: "Updates from each app's own feed and from Homebrew, nothing invented.",
                icon: "arrow.triangle.2.circlepath"
            ) {
                if model.phase == .checking {
                    Button("Cancel") { model.cancel() }
                        .buttonStyle(SecondaryActionButtonStyle(compact: true))
                } else {
                    Button {
                        model.check(settings: environment.settings)
                    } label: {
                        Label(model.phase == .results ? "Check Again" : "Check for Updates", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(PrimaryActionButtonStyle(compact: true))
                }
            }

            InlineNotice(
                kind: .info,
                message: "A check reads the update feed URL declared inside installed apps and asks Homebrew for its outdated list. LUMORA sends no identifiers, installs nothing automatically, and only contacts these sources when you press Check."
            )

            if let errorMessage = model.errorMessage {
                InlineNotice(kind: .error, message: errorMessage)
            }

            if model.phase == .checking {
                ProgressBanner(
                    message: model.progress.phase,
                    detail: "\(Format.number(model.progress.itemsScanned)) checked",
                    fraction: model.progress.fraction,
                    onCancel: { model.cancel() }
                )
            }

            if model.phase == .idle {
                EmptyStateView(
                    icon: "arrow.triangle.2.circlepath",
                    title: "Check for published updates",
                    message: "LUMORA compares installed versions with the appcast feeds apps publish, and lists Homebrew packages that report a newer version.",
                    actionTitle: "Check for Updates",
                    action: { model.check(settings: environment.settings) }
                )
                .lumoraCard()
            }

            if model.phase == .results, let result = model.result {
                summary(result)
                if !result.failures.isEmpty {
                    DisclosureGroup {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(result.failures, id: \.self) { failure in
                                Text(failure)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                        }
                        .padding(.top, 6)
                    } label: {
                        Text("\(result.failures.count) feed\(result.failures.count == 1 ? "" : "s") could not be checked")
                            .font(.caption.weight(.medium))
                    }
                    .lumoraCard()
                }
                systemUpdatesCard(result)
                resultsCard(result)
            }
        }
        .confirmationDialog(
            "Upgrade \(model.selectedBrew.count) Homebrew package\(model.selectedBrew.count == 1 ? "" : "s")?",
            isPresented: $model.showUpgradeConfirmation,
            titleVisibility: .visible
        ) {
            Button("Run brew upgrade") {
                model.performUpgrade(
                    history: environment.updateHistory,
                    activity: environment.activity,
                    appState: appState,
                    settings: environment.settings
                )
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Homebrew downloads and installs the selected packages. This is a real system change and may take several minutes. You can cancel the check but not a running upgrade.")
        }
    }

    private func summary(_ result: UpdateCheckResult) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 176), spacing: 12)], spacing: 12) {
            StatTile(
                title: "App updates",
                value: Format.number(result.appCandidates.count),
                detail: result.appCandidates.isEmpty ? "All feeds report current" : "From Sparkle appcasts",
                symbol: "app.badge",
                tint: Palette.sky
            )
            StatTile(
                title: "Homebrew",
                value: Format.number(result.homebrewPackages.count),
                detail: result.brewAvailable ? "Outdated formulae and casks" : "Homebrew is not installed",
                symbol: "shippingbox",
                tint: Palette.violet
            )
            StatTile(
                title: "Apps checked",
                value: Format.number(result.appsChecked),
                detail: "\(result.appStoreApps.count) from Mac App Store",
                symbol: "magnifyingglass",
                tint: Palette.cyan
            )
            StatTile(
                title: "Checked",
                value: Format.relative(result.checkedAt),
                detail: "Local comparison only",
                symbol: "clock",
                tint: Palette.mint
            )
        }
    }

    private func systemUpdatesCard(_ result: UpdateCheckResult) -> some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Label("macOS and App Store updates", systemImage: "apple.logo")
                    .font(.callout.weight(.semibold))
                Text("macOS publishes system and App Store updates through Apple. LUMORA cannot inspect them offline and will not claim an update exists when it cannot verify one.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button("Open Software Update") { model.openSystemUpdates() }
                        .buttonStyle(SecondaryActionButtonStyle(compact: true))
                    Button("Open App Store Updates") { model.openAppStoreUpdates() }
                        .buttonStyle(SecondaryActionButtonStyle(compact: true))
                }
            }
            Spacer(minLength: 0)
            if !result.appStoreApps.isEmpty {
                VStack(alignment: .trailing, spacing: 4) {
                    Text("\(result.appStoreApps.count)")
                        .font(.system(size: 21, weight: .semibold, design: .rounded))
                    Text("App Store apps installed")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .lumoraCard(padding: 14)
    }

    private func resultsCard(_ result: UpdateCheckResult) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker("Source", selection: $model.tab) {
                    ForEach(SoftwareUpdaterModel.Tab.allCases) { tab in
                        Text(tab.title).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 300)
                Spacer()
                if model.tab == .homebrew && !model.brewPackages.isEmpty {
                    Menu {
                        Button("Select All") { model.selectedBrew = Set(model.brewPackages.map(\.id)) }
                        Button("Deselect All") { model.selectedBrew.removeAll() }
                    } label: {
                        Label("Selection", systemImage: "checklist")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    Button {
                        model.requestUpgrade()
                    } label: {
                        if model.isUpgrading {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text("Upgrading…")
                            }
                        } else {
                            Label("Upgrade \(model.selectedBrew.count)", systemImage: "arrow.up.circle")
                        }
                    }
                    .buttonStyle(PrimaryActionButtonStyle(compact: true))
                    .disabled(model.selectedBrew.isEmpty || model.isUpgrading)
                }
            }

            DividerLine()

            switch model.tab {
            case .apps:
                appList(result)
            case .homebrew:
                brewList(result)
            }

            if let upgradeLog = model.upgradeLog, !upgradeLog.isEmpty {
                DisclosureGroup("Last Homebrew output") {
                    ScrollView {
                        Text(upgradeLog)
                            .font(.system(size: 10).monospaced())
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 180)
                    .padding(.top, 6)
                }
                .font(.caption)
            }
        }
        .lumoraCard()
    }

    @ViewBuilder
    private func appList(_ result: UpdateCheckResult) -> some View {
        if result.appCandidates.isEmpty {
            EmptyStateView(
                icon: "checkmark.seal",
                title: "No published app updates",
                message: result.appsChecked == 0
                    ? "No applications with an update feed were found."
                    : "Every app with an update feed reports its installed version, or an update is ignored in Settings."
            )
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(result.appCandidates) { candidate in
                        appRow(candidate)
                        DividerLine()
                    }
                }
            }
            .frame(maxHeight: 540)
        }
    }

    private func appRow(_ candidate: AppUpdateCandidate) -> some View {
        HStack(spacing: 11) {
            AppIcon(path: candidate.appPath)
                .frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(candidate.appName)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(candidate.currentVersion)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Image(systemName: "arrow.right")
                        .font(.system(size: 8))
                        .foregroundStyle(.tertiary)
                    Text(candidate.latestVersion)
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(Palette.mint)
                    if let published = candidate.published {
                        Text("· \(Format.relative(published))")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    if let host = URL(string: candidate.feedURL)?.host {
                        Text("· \(host)")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }
            }
            Spacer(minLength: 8)
            Button {
                model.openDownload(candidate, history: environment.updateHistory, activity: environment.activity)
            } label: {
                Label("Download", systemImage: "arrow.down.circle")
            }
            .buttonStyle(SecondaryActionButtonStyle(compact: true))
            .disabled(candidate.downloadPage == nil)
            Button {
                model.ignore(candidate, settings: environment.settings)
            } label: {
                Text("Ignore").font(.caption)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Stop showing this app's updates")
        }
        .padding(.vertical, 6)
    }

    @ViewBuilder
    private func brewList(_ result: UpdateCheckResult) -> some View {
        if !result.brewAvailable {
            EmptyStateView(
                icon: "shippingbox",
                title: "Homebrew is not installed",
                message: "LUMORA checks Homebrew only when it exists on this Mac. Install it from brew.sh if you manage command-line tools there."
            )
        } else if result.homebrewPackages.isEmpty {
            EmptyStateView(
                icon: "checkmark.seal",
                title: "Homebrew is current",
                message: "Every formula and cask reports the latest version available to Homebrew."
            )
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(result.homebrewPackages) { package in
                        brewRow(package)
                        DividerLine()
                    }
                }
            }
            .frame(maxHeight: 540)
        }
    }

    private func brewRow(_ package: HomebrewPackage) -> some View {
        let isSelected = model.selectedBrew.contains(package.id)
        return HStack(spacing: 10) {
            Button {
                if isSelected { model.selectedBrew.remove(package.id) } else { model.selectedBrew.insert(package.id) }
            } label: {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(isSelected ? Palette.accent : Palette.tertiaryText)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isSelected ? "Deselect \(package.name)" : "Select \(package.name)")

            Image(systemName: package.kind == .cask ? "macwindow" : "terminal")
                .font(.system(size: 12))
                .foregroundStyle(Palette.violet)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(package.name)
                    .font(.callout.weight(.medium))
                Text("\(package.installedVersion) → \(package.currentVersion)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if package.pinned { Badge(text: "Pinned", tint: Palette.amber) }
            Badge(text: package.kind.title, tint: Palette.secondaryText)
        }
        .padding(.vertical, 6)
    }
}

private struct AppIcon: View {
    let path: String
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
            } else {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Palette.fill)
                    .overlay(Image(systemName: "app").foregroundStyle(.tertiary))
            }
        }
        .task(id: path) { image = NSWorkspace.shared.icon(forFile: path) }
        .accessibilityHidden(true)
    }
}
