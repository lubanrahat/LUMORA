//
//  StartupManagerView.swift
//  LUMORA
//
//  Lists launch agents and daemons discovered on this Mac, with real loaded and
//  disabled state. Only user-level agents can be toggled here.
//

import SwiftUI
import AppKit
import Combine
import os

@MainActor
final class StartupManagerModel: ObservableObject {
    enum Phase: Equatable { case idle, scanning, results }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var items: [StartupItem] = []
    @Published private(set) var inaccessible = 0
    @Published var search = ""
    @Published var scopeFilter: LaunchScope?
    @Published var showAppleItems = false
    @Published var onlyEnabled = false
    @Published private(set) var busyItemID: String?
    @Published var progress = ScanProgress.phase("Ready")
    @Published var errorMessage: String?

    private var scanTask: Task<Void, Never>?

    var filteredItems: [StartupItem] {
        let needle = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return items.filter { item in
            if !showAppleItems && item.isApple { return false }
            if let scopeFilter, item.scope != scopeFilter { return false }
            if onlyEnabled && item.disabled { return false }
            if needle.isEmpty { return true }
            return item.label.lowercased().contains(needle)
                || item.program.lowercased().contains(needle)
                || item.name.lowercased().contains(needle)
        }
    }

    var groupedItems: [(LaunchScope, [StartupItem])] {
        LaunchScope.allCases.compactMap { scope in
            let scoped = filteredItems.filter { $0.scope == scope }
            return scoped.isEmpty ? nil : (scope, scoped)
        }
    }

    var enabledCount: Int { items.filter { !$0.disabled }.count }
    var runningCount: Int { items.filter(\.loaded).count }
    var userCount: Int { items.filter { $0.scope == .userAgent }.count }

    func scan() {
        scanTask?.cancel()
        phase = .scanning
        errorMessage = nil
        progress = .phase("Reading startup items")
        scanTask = Task { [weak self] in
            guard let self else { return }
            do {
                let snapshot = try await Task.detached(priority: .userInitiated) {
                    try StartupService.scan { [weak self] progress in
                        Task { @MainActor [weak self] in self?.progress = progress }
                    }
                }.value
                guard !Task.isCancelled else { return }
                self.items = snapshot.items
                self.inaccessible = snapshot.inaccessible
                self.phase = .results
                self.progress = ScanProgress(
                    phase: "Found \(snapshot.items.count) startup items",
                    itemsScanned: snapshot.items.count,
                    fraction: 1
                )
            } catch is CancellationError {
                self.phase = .idle
            } catch {
                self.phase = .idle
                self.progress = .phase("Could not read startup items")
                self.errorMessage = error.localizedDescription
                AppLog.scanner.error("Startup scan failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func cancel() {
        scanTask?.cancel()
        scanTask = nil
        phase = .idle
    }

    func toggle(_ item: StartupItem) {
        guard item.canToggle, busyItemID == nil else { return }
        busyItemID = item.id
        let enable = item.disabled
        Task {
            do {
                _ = try await Task.detached(priority: .userInitiated) {
                    try StartupService.setEnabled(item, enabled: enable)
                }.value
                let snapshot = try await Task.detached(priority: .userInitiated) {
                    try StartupService.scan { _ in }
                }.value
                self.items = snapshot.items
                self.inaccessible = snapshot.inaccessible
            } catch {
                self.errorMessage = error.localizedDescription
            }
            self.busyItemID = nil
        }
    }
}

struct StartupManagerView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var appState: AppState
    @StateObject private var model = StartupManagerModel()

    var body: some View {
        ModulePage {
            ModuleHeader(
                "Startup Manager",
                subtitle: "See what runs at login and in the background, from real launchd jobs.",
                icon: "power"
            ) {
                if model.phase == .scanning {
                    Button("Cancel") { model.cancel() }
                        .buttonStyle(SecondaryActionButtonStyle(compact: true))
                } else {
                    Button {
                        model.scan()
                    } label: {
                        Label(model.phase == .results ? "Rescan" : "Scan", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(PrimaryActionButtonStyle(compact: true))
                }
            }

            InlineNotice(
                kind: .info,
                message: "LUMORA reads the LaunchAgents and LaunchDaemons folders and asks launchd for live status. Apple jobs and administrator-level items are shown read-only. Nothing is uninstalled or deleted here."
            )

            if let errorMessage = model.errorMessage {
                InlineNotice(kind: .error, message: errorMessage)
            }

            if model.phase == .scanning {
                ProgressBanner(
                    message: model.progress.phase,
                    detail: model.progress.currentPath.map(Format.abbreviatedPath) ?? "\(Format.number(model.progress.itemsScanned)) items read",
                    fraction: model.progress.fraction,
                    onCancel: { model.cancel() }
                )
            }

            if model.phase == .idle {
                EmptyStateView(
                    icon: "power",
                    title: "Review startup items",
                    message: "LUMORA lists the background jobs launchd knows about and shows whether each one is running, loaded, or disabled.",
                    actionTitle: "Scan Startup Items",
                    action: { model.scan() }
                )
                .lumoraCard()
            }

            if model.phase == .results {
                summary
                launchAtLoginCard
                listCard
            }
        }
        .task {
            if model.phase == .idle { model.scan() }
        }
    }

    private var summary: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 176), spacing: 12)], spacing: 12) {
            StatTile(
                title: "Discovered",
                value: Format.number(model.items.count),
                detail: "\(model.userCount) user agents · \(model.items.count - model.userCount) system-level",
                symbol: "list.bullet.rectangle",
                tint: Palette.sky
            )
            StatTile(
                title: "Running now",
                value: Format.number(model.runningCount),
                detail: "Loaded jobs with a live process",
                symbol: "bolt",
                tint: Palette.mint
            )
            StatTile(
                title: "Enabled",
                value: Format.number(model.enabledCount),
                detail: "\(model.items.count - model.enabledCount) disabled",
                symbol: "checkmark.circle",
                tint: Palette.cyan
            )
            StatTile(
                title: "Unreadable",
                value: Format.number(model.inaccessible),
                detail: model.inaccessible == 0 ? "Every plist parsed" : "Protected or malformed plists",
                symbol: "exclamationmark.triangle",
                tint: model.inaccessible == 0 ? Palette.mint : Palette.amber
            )
        }
    }

    private var launchAtLoginCard: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Palette.accent.opacity(0.12))
                Image(systemName: "sparkles")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.accent)
            }
            .frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text("LUMORA at login")
                    .font(.callout.weight(.semibold))
                Text("Registers LUMORA with the native login-item service. You can turn it off here or in System Settings.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Toggle("Open LUMORA at login", isOn: Binding(
                get: { environment.settings.launchAtLogin },
                set: { environment.settings.toggleLaunchAtLogin($0) }
            ))
            .toggleStyle(.switch)
            .controlSize(.small)
        }
        .lumoraCard(padding: 13)
    }

    private var listCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle(title: "Startup items", subtitle: "\(model.filteredItems.count) shown")
            HStack(spacing: 8) {
                SearchField(text: $model.search, placeholder: "Filter by label or program")
                    .frame(maxWidth: 300)
                Picker("Scope", selection: $model.scopeFilter) {
                    Text("All scopes").tag(LaunchScope?.none)
                    ForEach(LaunchScope.allCases) { scope in
                        Text(scope.title).tag(Optional(scope))
                    }
                }
                .labelsHidden()
                .frame(width: 180)
                Toggle("Enabled only", isOn: $model.onlyEnabled)
                    .toggleStyle(.checkbox)
                    .font(.caption)
                Toggle("Apple items", isOn: $model.showAppleItems)
                    .toggleStyle(.checkbox)
                    .font(.caption)
                Spacer()
                Button("Open Login Items Settings") {
                    StartupService.openLoginItemsSettings()
                }
                .buttonStyle(SecondaryActionButtonStyle(compact: true))
            }

            if !model.showAppleItems {
                Text("Apple background jobs are hidden by default. Turn on “Apple items” to inspect them; they are never toggled.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            DividerLine()

            if model.filteredItems.isEmpty {
                Text("No startup items match this filter.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 26)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        ForEach(LaunchScope.allCases) { scope in
                            let scoped = model.filteredItems.filter { $0.scope == scope }
                            if !scoped.isEmpty {
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack(spacing: 6) {
                                        Image(systemName: scope.icon)
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(Palette.secondaryText)
                                        Text(scope.title)
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.secondary)
                                        Text("\(scoped.count)")
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(.tertiary)
                                        if scope.requiresAdmin {
                                            Badge(text: "Read-only", tint: Palette.secondaryText)
                                        }
                                    }
                                    ForEach(scoped) { item in
                                        row(item)
                                    }
                                }
                            }
                        }
                    }
                    .padding(.bottom, 6)
                }
                .frame(maxHeight: 540)
            }
        }
        .lumoraCard()
    }

    private func row(_ item: StartupItem) -> some View {
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(stateColor(item).opacity(0.14))
                Circle()
                    .fill(stateColor(item))
                    .frame(width: 6, height: 6)
            }
            .frame(width: 20, height: 20)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(item.label)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                    if item.isApple { Badge(text: "Apple", tint: Palette.secondaryText) }
                    if item.requiresAdmin { Badge(text: "Admin", tint: Palette.amber) }
                }
                HStack(spacing: 5) {
                    Text(item.stateTitle)
                        .font(.caption2)
                        .foregroundStyle(stateColor(item))
                    Text("·")
                        .foregroundStyle(.tertiary)
                    Text(Format.abbreviatedPath(item.path))
                        .font(.caption2.monospaced())
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                if !item.program.isEmpty {
                    Text(Format.abbreviatedPath(item.program))
                        .font(.system(size: 9).monospaced())
                        .foregroundStyle(.quaternary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 8)
            if item.runAtLoad { Badge(text: "At login", tint: Palette.sky) }
            if item.keepAlive { Badge(text: "Keep alive", tint: Palette.violet) }
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([item.url])
            } label: {
                Image(systemName: "arrow.right.circle")
                    .font(.system(size: 12))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Reveal the launchd plist in Finder")
            .accessibilityLabel("Reveal \(item.label) in Finder")

            if item.canToggle {
                Button {
                    model.toggle(item)
                } label: {
                    if model.busyItemID == item.id {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(item.disabled ? "Enable" : "Disable")
                            .font(.caption.weight(.semibold))
                    }
                }
                .buttonStyle(SecondaryActionButtonStyle(compact: true))
                .disabled(model.busyItemID != nil)
            } else {
                Text(item.disabled ? "Disabled" : "Managed")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 7)
        .background(
            RoundedRectangle(cornerRadius: 7)
                .fill(Palette.fill.opacity(0.35))
        )
        .opacity(item.isApple ? 0.8 : 1)
    }

    private func stateColor(_ item: StartupItem) -> Color {
        if item.disabled { return Palette.tertiaryText }
        if item.loaded { return Palette.mint }
        return Palette.sky
    }
}
