//
//  AppUninstallerView.swift
//  LUMORA
//
//  Removes user applications together with the leftovers that belong to them.
//  System and running apps are protected. Removal is reversible through the
//  Trash.
//

import SwiftUI
import AppKit
import Combine
import os

@MainActor
final class AppUninstallerModel: ObservableObject {
    enum Phase: Equatable { case idle, scanning, ready }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var apps: [InstalledApp] = []
    @Published var search = ""
    @Published var showSystemApps = false
    @Published var selectedAppID: String?
    @Published private(set) var leftovers: [AppLeftover] = []
    @Published var selectedLeftovers: Set<String> = []
    @Published private(set) var isLoadingLeftovers = false
    @Published private(set) var runningBundleIDs: Set<String> = []
    @Published private(set) var progress = ScanProgress.phase("Ready")
    @Published private(set) var isUninstalling = false
    @Published var showConfirmation = false
    @Published var lastReport: CleanupReport?

    private var scanTask: Task<Void, Never>?
    private var leftoverTask: Task<Void, Never>?

    var filteredApps: [InstalledApp] {
        let needle = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return apps.filter { app in
            if !showSystemApps && app.isSystem { return false }
            if needle.isEmpty { return true }
            return app.name.lowercased().contains(needle)
                || (app.bundleIdentifier?.lowercased().contains(needle) ?? false)
        }
    }

    var selectedApp: InstalledApp? {
        guard let selectedAppID else { return nil }
        return apps.first { $0.path == selectedAppID }
    }

    var selectedLeftoverSize: Int64 {
        leftovers.filter { selectedLeftovers.contains($0.id) }.reduce(0) { $0 + $1.size }
    }

    var totalLeftoverSize: Int64 { leftovers.reduce(0) { $0 + $1.size } }
    var userApps: [InstalledApp] { apps.filter { !$0.isSystem } }

    func isRunning(_ app: InstalledApp) -> Bool {
        guard let bundle = app.bundleIdentifier else { return false }
        return runningBundleIDs.contains(bundle)
    }

    func scan() {
        scanTask?.cancel()
        phase = .scanning
        apps = []
        selectedAppID = nil
        leftovers = []
        selectedLeftovers = []
        runningBundleIDs = AppInventoryService.runningBundleIdentifiers()
        progress = .phase("Looking for applications")
        scanTask = Task { [weak self] in
            guard let self else { return }
            do {
                let found = try await Task.detached(priority: .userInitiated) {
                    try AppInventoryService.installedApps { [weak self] progress in
                        Task { @MainActor [weak self] in self?.progress = progress }
                    }
                }.value
                guard !Task.isCancelled else { return }
                self.apps = found
                self.phase = .ready
                self.progress = ScanProgress(phase: "Found \(found.count) applications", itemsScanned: found.count, fraction: 1)
            } catch is CancellationError {
                self.phase = .idle
            } catch {
                self.phase = .idle
                self.progress = .phase("Could not read applications")
                AppLog.scanner.error("App inventory failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func cancel() {
        scanTask?.cancel()
        scanTask = nil
        phase = .idle
    }

    func select(_ app: InstalledApp) {
        selectedAppID = app.path
        selectedLeftovers = []
        leftovers = []
        isLoadingLeftovers = true
        leftoverTask?.cancel()
        leftoverTask = Task { [weak self] in
            guard let self else { return }
            let found = await Task.detached(priority: .utility) {
                AppInventoryService.leftovers(for: app)
            }.value
            guard !Task.isCancelled, self.selectedAppID == app.path else { return }
            self.leftovers = found
            self.selectedLeftovers = Set(found.filter(\.defaultSelected).map(\.id))
            self.isLoadingLeftovers = false
        }
    }

    func toggle(_ leftover: AppLeftover) {
        guard !leftover.requiresAdmin else { return }
        if selectedLeftovers.contains(leftover.id) {
            selectedLeftovers.remove(leftover.id)
        } else {
            selectedLeftovers.insert(leftover.id)
        }
    }

    func quit(_ app: InstalledApp) {
        guard let bundle = app.bundleIdentifier else { return }
        let running = NSWorkspace.shared.runningApplications.filter { $0.bundleIdentifier == bundle }
        for process in running { process.terminate() }
        Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            self.runningBundleIDs = AppInventoryService.runningBundleIdentifiers()
        }
    }

    func requestUninstall() {
        guard let app = selectedApp, app.canUninstall, !isRunning(app) else { return }
        showConfirmation = true
    }

    func performUninstall(scanStore: ScanStore, activity: ActivityCenter, appState: AppState) {
        guard let app = selectedApp, !isUninstalling, app.canUninstall, !isRunning(app) else { return }
        let chosen = leftovers.filter { selectedLeftovers.contains($0.id) && !$0.requiresAdmin }
        let urls = [app.url] + chosen.map(\.url)
        let roots = AppInventoryService.allowedRoots(for: app, leftovers: chosen)
        let appPath = app.path
        let session = try? scanStore.startSession(kind: .appUninstaller, note: "\(app.name) \(app.version)")
        isUninstalling = true

        Task {
            let report = await Task.detached(priority: .userInitiated) {
                CleanupEngine.trash(
                    urls,
                    allowedRoots: roots,
                    allowPersonalData: false
                )
            }.value
            self.isUninstalling = false
            self.lastReport = report
            if let session {
                try? scanStore.finishSession(id: session, status: .completed, itemsFound: urls.count, bytesFound: report.freedBytes)
                try? scanStore.recordCleanup(
                    sessionID: session,
                    items: report.removedItems,
                    bytes: report.freedBytes,
                    status: report.succeeded ? .cleaned : .completed,
                    details: report.failures.prefix(20).map { "\($0.path): \($0.message)" }.joined(separator: "\n")
                )
            }
            let appRemoved = !FileManager.default.fileExists(atPath: appPath)
            if appRemoved {
                self.apps.removeAll { $0.path == appPath }
                self.selectedAppID = nil
                self.leftovers = []
                self.selectedLeftovers = []
            }
            activity.log("apps", "Uninstalled \(app.name)", details: "\(report.removedItems) items · \(Format.bytes(report.freedBytes))")
            if appRemoved {
                appState.show(.success(
                    "\(app.name) moved to the Trash",
                    message: "\(Format.bytes(report.freedBytes)) including selected leftovers. Restore from the Trash if needed."
                ))
            } else {
                appState.show(.error(
                    "Could not remove \(app.name)",
                    message: report.failures.first?.message ?? "The application is still running or protected."
                ))
            }
            if !report.failures.isEmpty && appRemoved {
                appState.show(.warning("Some leftovers were skipped", message: "\(report.failures.count) item\(report.failures.count == 1 ? "" : "s") could not be moved."))
            }
        }
    }
}

struct AppUninstallerView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var appState: AppState
    @StateObject private var model = AppUninstallerModel()

    var body: some View {
        ModulePage {
            ModuleHeader(
                "App Uninstaller",
                subtitle: "Remove user applications and the files they leave behind.",
                icon: "xmark.app"
            ) {
                if model.phase == .scanning {
                    Button("Cancel") { model.cancel() }
                        .buttonStyle(SecondaryActionButtonStyle(compact: true))
                } else {
                    Button {
                        model.scan()
                    } label: {
                        Label(model.phase == .ready ? "Rescan" : "Scan", systemImage: "magnifyingglass")
                    }
                    .buttonStyle(PrimaryActionButtonStyle(compact: true))
                }
            }

            InlineNotice(
                kind: .info,
                message: "System applications, App Store apps that macOS protects, and running apps are never removed. Leftovers are matched by bundle identifier, not by guessing names."
            )

            if model.phase == .scanning {
                ProgressBanner(
                    message: model.progress.phase,
                    detail: model.progress.currentPath.map(Format.abbreviatedPath) ?? "\(Format.number(model.progress.itemsScanned)) apps read",
                    fraction: model.progress.fraction,
                    onCancel: { model.cancel() }
                )
            }

            if model.phase == .idle {
                EmptyStateView(
                    icon: "xmark.app",
                    title: "Review installed applications",
                    message: "LUMORA reads your Applications folders and previews the related caches, preferences, containers, and login items before anything is removed.",
                    actionTitle: "Scan Applications",
                    action: { model.scan() }
                )
                .lumoraCard()
            }

            if model.phase == .ready {
                summary
                HStack(alignment: .top, spacing: 14) {
                    appList
                        .frame(minWidth: 320, maxWidth: 390)
                    detailPane
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .task {
            if model.phase == .idle { model.scan() }
        }
        .confirmationDialog(
            "Uninstall \(model.selectedApp?.name ?? "this app")?",
            isPresented: $model.showConfirmation,
            titleVisibility: .visible
        ) {
            Button("Move App and \(model.selectedLeftovers.count) Leftover\(model.selectedLeftovers.count == 1 ? "" : "s") to Trash", role: .destructive) {
                model.performUninstall(scanStore: environment.scanStore, activity: environment.activity, appState: appState)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("About \(Format.bytes((model.selectedApp?.size ?? 0) + model.selectedLeftoverSize)) will move to the Trash. LUMORA skips system-level files that require administrator rights.")
        }
    }

    private var summary: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 172), spacing: 12)], spacing: 12) {
            StatTile(
                title: "User apps",
                value: Format.number(model.userApps.count),
                detail: "\(model.apps.filter(\.isSystem).count) system apps shown read-only",
                symbol: "app.dashed",
                tint: Palette.sky
            )
            StatTile(
                title: "Installed size",
                value: Format.bytes(model.userApps.reduce(0) { $0 + $1.size }),
                detail: "Applications only, before leftovers",
                symbol: "internaldrive",
                tint: Palette.violet
            )
            StatTile(
                title: "Running",
                value: Format.number(model.apps.filter { model.isRunning($0) }.count),
                detail: "Quit before uninstalling",
                symbol: "bolt",
                tint: Palette.amber
            )
            StatTile(
                title: "Selected app",
                value: model.selectedApp.map { Format.bytes($0.size + model.totalLeftoverSize) } ?? "—",
                detail: model.selectedApp?.name ?? "Choose an app",
                symbol: "xmark.app",
                tint: Palette.mint
            )
        }
    }

    private var appList: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SectionTitle(title: "Applications", subtitle: "\(model.filteredApps.count) shown")
                Spacer()
            }
            HStack(spacing: 7) {
                SearchField(text: $model.search, placeholder: "Search apps")
                Toggle("System", isOn: $model.showSystemApps)
                    .toggleStyle(.checkbox)
                    .font(.caption)
            }
            DividerLine()
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(model.filteredApps) { app in
                        appRow(app)
                        DividerLine()
                    }
                }
            }
            .frame(maxHeight: 560)
        }
        .lumoraCard()
    }

    private func appRow(_ app: InstalledApp) -> some View {
        let isSelected = model.selectedAppID == app.path
        let running = model.isRunning(app)
        return Button {
            model.select(app)
        } label: {
            HStack(spacing: 9) {
                AppIconView(path: app.path)
                    .frame(width: 30, height: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(app.name)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    HStack(spacing: 5) {
                        Text(app.version)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        if running {
                            Badge(text: "Running", tint: Palette.amber)
                        }
                        if app.isSystem {
                            Badge(text: "System", tint: Palette.secondaryText)
                        }
                        if app.isAppStore {
                            Badge(text: "App Store", tint: Palette.sky)
                        }
                    }
                }
                Spacer(minLength: 6)
                Text(Format.bytes(app.size))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 6)
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(isSelected ? Palette.accent.opacity(0.09) : .clear)
            )
        }
        .buttonStyle(.plain)
        .opacity(app.isSystem ? 0.72 : 1)
    }

    @ViewBuilder
    private var detailPane: some View {
        if let app = model.selectedApp {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 14) {
                    AppIconView(path: app.path)
                        .frame(width: 64, height: 64)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(app.name)
                            .font(.system(size: 22, weight: .bold, design: .rounded))
                            .lineLimit(1)
                        Text("Version \(app.version)\(app.build.isEmpty ? "" : " (\(app.build))")")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Text(app.bundleIdentifier ?? "No bundle identifier")
                            .font(.caption.monospaced())
                            .foregroundStyle(.tertiary)
                            .textSelection(.enabled)
                    }
                    Spacer()
                    if app.canUninstall {
                        Button {
                            model.requestUninstall()
                        } label: {
                            if model.isUninstalling {
                                HStack(spacing: 6) {
                                    ProgressView().controlSize(.small)
                                    Text("Removing…")
                                }
                            } else {
                                Label("Uninstall", systemImage: "trash")
                            }
                        }
                        .buttonStyle(PrimaryActionButtonStyle(tint: Palette.coral, compact: true))
                        .disabled(model.isUninstalling || model.isRunning(app))
                    }
                }

                if app.isSystem {
                    InlineNotice(kind: .info, message: "This app belongs to macOS and cannot be removed by LUMORA.")
                }
                if model.isRunning(app) {
                    HStack(spacing: 10) {
                        InlineNotice(kind: .warning, message: "Quit \(app.name) before uninstalling so its bundle and preferences are not in use.")
                        Button("Quit \(app.name)") { model.quit(app) }
                            .buttonStyle(SecondaryActionButtonStyle(compact: true))
                    }
                }

                KeyValueRow(key: "Location", value: Format.abbreviatedPath(app.path), monospaced: true)
                KeyValueRow(key: "Size on disk", value: Format.bytes(app.size))
                KeyValueRow(key: "Last used", value: app.lastUsed.map(Format.relative) ?? "Not recorded")
                KeyValueRow(key: "Source", value: app.isAppStore ? "Mac App Store" : "Direct download or package")

                DividerLine()
                leftoversSection
            }
            .lumoraCard()
        } else {
            EmptyStateView(
                icon: "sidebar.left",
                title: "Choose an application",
                message: "Select an app on the left to see its version, size, and related leftover files."
            )
            .lumoraCard()
        }
    }

    private var leftoversSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(
                title: "Related files",
                subtitle: model.leftovers.isEmpty ? "None found" : "\(model.leftovers.count) items · \(Format.bytes(model.totalLeftoverSize))",
                trailing: model.isLoadingLeftovers ? "Scanning…" : nil
            )
            if model.isLoadingLeftovers {
                HStack { ProgressView().controlSize(.small); Text("Matching bundle identifier…").font(.caption).foregroundStyle(.secondary) }
            } else if model.leftovers.isEmpty {
                Text("No user-level leftovers were found. The app bundle can still be removed on its own.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(model.leftovers) { leftover in
                            leftoverRow(leftover)
                            DividerLine()
                        }
                    }
                }
                .frame(maxHeight: 300)
            }
        }
    }

    private func leftoverRow(_ leftover: AppLeftover) -> some View {
        let isSelected = model.selectedLeftovers.contains(leftover.id)
        return HStack(spacing: 9) {
            Button {
                model.toggle(leftover)
            } label: {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 14))
                    .foregroundStyle(leftover.requiresAdmin ? Palette.tertiaryText : (isSelected ? Palette.accent : Palette.tertiaryText))
            }
            .buttonStyle(.plain)
            .disabled(leftover.requiresAdmin)
            .accessibilityLabel(isSelected ? "Deselect \(leftover.name)" : "Select \(leftover.name)")

            Image(systemName: leftover.isDirectory ? "folder" : "doc")
                .font(.system(size: 11))
                .foregroundStyle(Palette.secondaryText)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(leftover.kind.title)
                    .font(.caption.weight(.medium))
                Text(Format.abbreviatedPath(leftover.path))
                    .font(.caption2.monospaced())
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 6)
            if leftover.requiresAdmin { Badge(text: "Admin", tint: Palette.amber) }
            Text(Format.bytes(leftover.size))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([leftover.url])
            } label: {
                Image(systemName: "arrow.right.circle").font(.system(size: 11))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel("Reveal \(leftover.name) in Finder")
        }
        .padding(.vertical, 5)
        .opacity(leftover.requiresAdmin ? 0.65 : 1)
    }
}

private struct AppIconView: View {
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
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Palette.fill)
                    .overlay(Image(systemName: "app").foregroundStyle(.tertiary))
            }
        }
        .task(id: path) {
            image = NSWorkspace.shared.icon(forFile: path)
        }
        .accessibilityHidden(true)
    }
}
