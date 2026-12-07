//
//  SettingsView.swift
//  LUMORA
//
//  Preferences, permission explanations, exclusions, local data controls, and
//  the product's free-forever policy.
//

import SwiftUI
import AppKit

struct SettingsView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var appState: AppState

    var body: some View {
        SettingsContent(
            settings: environment.settings,
            permissions: environment.permissions,
            exclusions: environment.exclusions,
            activity: environment.activity,
            database: environment.database,
            scanStore: environment.scanStore,
            appState: appState
        )
    }
}

private struct SettingsContent: View {
    @ObservedObject var settings: SettingsStore
    @ObservedObject var permissions: PermissionsService
    @ObservedObject var exclusions: ExclusionStore
    @ObservedObject var activity: ActivityCenter
    let database: Database
    let scanStore: ScanStore
    let appState: AppState

    @State private var clearHistoryPresented = false
    @State private var integrityMessage: String?
    @State private var integrityPresented = false
    @State private var isCheckingFolders = false

    var body: some View {
        ModulePage {
            ModuleHeader(
                "Settings",
                subtitle: "Everything is local, optional, and reversible where possible.",
                icon: "gearshape"
            )

            appearanceSection
            generalSection
            cleanupSection
            permissionsSection
            exclusionsSection
            dataSection
            aboutSection
        }
        .confirmationDialog(
            "Delete all scan history?",
            isPresented: $clearHistoryPresented,
            titleVisibility: .visible
        ) {
            Button("Delete History", role: .destructive) {
                do {
                    try scanStore.clearSessions()
                    activity.log("settings", "Cleared scan and cleanup history")
                    appState.show(.success("History cleared", message: "Scan sessions and cleanup records were removed."))
                } catch {
                    appState.show(.error("Could not clear history", message: error.localizedDescription))
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes LUMORA's local scan sessions, findings, and cleanup records. Files already cleaned are not affected.")
        }
        .alert("Database Integrity", isPresented: $integrityPresented) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(integrityMessage ?? "")
        }
    }

    // MARK: Appearance

    private var appearanceSection: some View {
        settingsCard(title: "Appearance", subtitle: "Follows the system by default.") {
            HStack(spacing: 10) {
                ForEach(AppearanceMode.allCases) { mode in
                    Button {
                        settings.appearance = mode
                    } label: {
                        VStack(spacing: 7) {
                            Image(systemName: mode.icon)
                                .font(.system(size: 18, weight: .medium))
                                .foregroundStyle(settings.appearance == mode ? Palette.accent : .secondary)
                            Text(mode.title)
                                .font(.callout.weight(settings.appearance == mode ? .semibold : .regular))
                                .foregroundStyle(.primary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(settings.appearance == mode ? Palette.accent.opacity(0.1) : Palette.fill)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(
                                    settings.appearance == mode ? Palette.accent.opacity(0.55) : Palette.separator.opacity(0.4),
                                    lineWidth: 1
                                )
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(settings.appearance == mode ? .isSelected : [])
                }
            }
        }
    }

    // MARK: General

    private var generalSection: some View {
        settingsCard(title: "General", subtitle: nil) {
            VStack(spacing: 12) {
                settingToggle(
                    "Confirm before cleaning",
                    detail: "Show a native confirmation with item count and size before anything is removed.",
                    isOn: $settings.confirmBeforeCleaning
                )
                DividerLine()
                settingToggle(
                    "Show technical details",
                    detail: "Reveal paths, hashes, and measurement details in scan results.",
                    isOn: $settings.showTechnicalDetails
                )
                DividerLine()
                settingToggle(
                    "Open LUMORA at login",
                    detail: "Keeps scheduled maintenance reliable. Uses the system login-item mechanism; no helper daemon is installed.",
                    isOn: Binding(
                        get: { settings.launchAtLogin },
                        set: { settings.toggleLaunchAtLogin($0) }
                    )
                )
                DividerLine()
                settingToggle(
                    "Notifications",
                    detail: "Notify when a scheduled scan completes. Local notifications only.",
                    isOn: Binding(
                        get: { settings.notificationsEnabled },
                        set: { newValue in
                            settings.notificationsEnabled = newValue
                            if newValue {
                                Task {
                                    await permissions.requestNotifications()
                                    if permissions.notifications != .granted {
                                        settings.notificationsEnabled = false
                                    }
                                }
                            }
                        }
                    )
                )
            }
        }
    }

    // MARK: Cleanup

    private var cleanupSection: some View {
        settingsCard(title: "Cleanup", subtitle: "Defaults are conservative. You always review before removal.") {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Default sensitivity")
                        .font(.callout.weight(.medium))
                    Picker("Sensitivity", selection: $settings.sensitivity) {
                        ForEach(Sensitivity.allCases, id: \.self) { sensitivity in
                            Text(sensitivity.title).tag(sensitivity)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    Text(settings.sensitivity.explanation)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                DividerLine()

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Minimum duplicate size")
                            .font(.callout.weight(.medium))
                        Text("Smaller files are ignored by the pre-scan filter.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Stepper(
                        Format.bytes(settings.duplicateMinSize),
                        value: $settings.duplicateMinSize,
                        in: 0...2_000_000_000,
                        step: 524_288
                    )
                    .monospacedDigit()
                }

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Minimum large-file size")
                            .font(.callout.weight(.medium))
                        Text("Used as the default threshold in Large File Finder.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Stepper(
                        Format.bytes(settings.largeFileMinSize),
                        value: $settings.largeFileMinSize,
                        in: 10_000_000...50_000_000_000,
                        step: 50_000_000
                    )
                    .monospacedDigit()
                }

                DividerLine()

                settingToggle(
                    "Clean browser caches when a browser quits",
                    detail: "Only caches are removed automatically; history, cookies, and passwords are never touched by this option.",
                    isOn: $settings.browserCleanAfterClose
                )
            }
        }
    }

    // MARK: Permissions

    private var permissionsSection: some View {
        settingsCard(title: "Permissions", subtitle: "LUMORA requests the minimum and explains every prompt.") {
            VStack(spacing: 12) {
                permissionRow(
                    title: "Full Disk Access",
                    detail: "Needed only for Safari data and some protected browser or system locations.",
                    status: permissions.fullDiskAccess,
                    actionTitle: "Open Settings",
                    action: { permissions.openFullDiskAccessSettings() }
                )
                DividerLine()
                permissionRow(
                    title: "Desktop, Documents, Downloads",
                    detail: "Needed only when you choose to scan these folders for large files or duplicates.",
                    status: combinedFolderStatus,
                    actionTitle: isCheckingFolders ? "Checking…" : "Request Access",
                    action: {
                        isCheckingFolders = true
                        Task {
                            await permissions.probeUserFolders()
                            isCheckingFolders = false
                        }
                    }
                )
                DividerLine()
                permissionRow(
                    title: "Notifications",
                    detail: "Used for completion notices from schedules you create.",
                    status: permissions.notifications,
                    actionTitle: "Open Settings",
                    action: { permissions.openNotificationSettings() }
                )
                DividerLine()
                HStack {
                    Button("Re-check Full Disk Access") {
                        permissions.refresh()
                        appState.show(.info("Permission check complete", message: permissions.fullDiskAccess.title))
                    }
                    .buttonStyle(SecondaryActionButtonStyle(compact: true))
                    Spacer()
                    Text("LUMORA never disables SIP, Gatekeeper, FileVault, or TCC.")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }

    private var combinedFolderStatus: PermissionStatus {
        let statuses = [permissions.desktopAccess, permissions.documentsAccess, permissions.downloadsAccess]
        if statuses.allSatisfy({ $0 == .granted }) { return .granted }
        if statuses.contains(.denied) { return .denied }
        return .unknown
    }

    private func permissionRow(
        title: String,
        detail: String,
        status: PermissionStatus,
        actionTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text(title)
                        .font(.callout.weight(.medium))
                    Badge(text: status.title, tint: statusColor(status))
                }
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button(actionTitle, action: action)
                .buttonStyle(SecondaryActionButtonStyle(compact: true))
        }
    }

    private func statusColor(_ status: PermissionStatus) -> Color {
        switch status {
        case .granted: return Palette.mint
        case .denied: return Palette.amber
        case .unknown: return Palette.secondaryText
        }
    }

    // MARK: Exclusions

    private var exclusionsSection: some View {
        settingsCard(title: "Exclusions", subtitle: "Paths here are never scanned or removed by any module.") {
            VStack(alignment: .leading, spacing: 10) {
                if exclusions.paths.isEmpty {
                    Text("No excluded paths. Add a folder or file to keep it out of every scan.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(exclusions.paths, id: \.self) { path in
                        HStack(spacing: 8) {
                            Image(systemName: "folder.badge.minus")
                                .font(.system(size: 11))
                                .foregroundStyle(Palette.amber)
                            Text(Format.abbreviatedPath(path))
                                .font(.caption.monospaced())
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(path)
                            Spacer()
                            Button {
                                exclusions.remove(path)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.tertiary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Remove exclusion for \(path)")
                        }
                        if path != exclusions.paths.last { DividerLine() }
                    }
                }
                HStack {
                    Button {
                        addExclusion()
                    } label: {
                        Label("Add Path…", systemImage: "plus")
                    }
                    .buttonStyle(SecondaryActionButtonStyle(compact: true))
                    Spacer()
                }
            }
        }
    }

    private func addExclusion() {
        let panel = NSOpenPanel()
        panel.title = "Exclude from LUMORA scans"
        panel.prompt = "Exclude"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = false
        if panel.runModal() == .OK {
            for url in panel.urls { exclusions.add(url) }
        }
    }

    // MARK: Data

    private var dataSection: some View {
        settingsCard(title: "Local data", subtitle: "No cloud. No telemetry. No analytics.") {
            VStack(alignment: .leading, spacing: 11) {
                KeyValueRow(key: "Database", value: database.path, monospaced: true)
                KeyValueRow(key: "Size", value: Format.bytes(database.fileSize))
                KeyValueRow(key: "Scan sessions", value: (try? scanStore.sessions(limit: 1_000).count).map(String.init) ?? "—")
                DividerLine()
                HStack(spacing: 8) {
                    Button("Check Integrity") {
                        do {
                            let ok = try database.integrityCheck()
                            integrityMessage = ok ? "SQLite integrity check passed." : "SQLite reported a problem. Export diagnostics and contact support."
                        } catch {
                            integrityMessage = error.localizedDescription
                        }
                        integrityPresented = true
                    }
                    .buttonStyle(SecondaryActionButtonStyle(compact: true))

                    Button("Clear Scan History") {
                        clearHistoryPresented = true
                    }
                    .buttonStyle(SecondaryActionButtonStyle(compact: true))

                    Button("Clear Activity") {
                        activity.clear()
                        appState.show(.success("Activity cleared"))
                    }
                    .buttonStyle(SecondaryActionButtonStyle(compact: true))

                    Spacer()
                }
                Text("Scan records contain paths and sizes on this Mac only. Browser passwords, Keychain data, and photo contents are never stored in the database.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    // MARK: About

    private var aboutSection: some View {
        settingsCard(title: "About LUMORA", subtitle: nil) {
            HStack(alignment: .top, spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Palette.indigo, Palette.violet],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    Image(systemName: "sparkles")
                        .font(.system(size: 26, weight: .bold))
                        .foregroundStyle(.white)
                }
                .frame(width: 58, height: 58)

                VStack(alignment: .leading, spacing: 5) {
                    Text("LUMORA \(Bundle.main.shortVersion) (\(Bundle.main.buildNumber))")
                        .font(.headline)
                    Text("A native macOS cleaner and system utility. Free forever.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Text("No subscription, account, license key, activation, ads, analytics, or telemetry. All local maintenance works offline.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
            }
            DividerLine().padding(.vertical, 8)
            VStack(alignment: .leading, spacing: 5) {
                Text("Safety commitments")
                    .font(.caption.weight(.semibold))
                Text("LUMORA never removes personal documents automatically, never disables system security, never uploads photos or files, and never modifies protected system resources. Cleanup uses the Trash by default and re-validates every path immediately before removal.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Helpers

    private func settingsCard<Content: View>(
        title: String,
        subtitle: String?,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            SectionTitle(title: title, subtitle: subtitle)
            content()
        }
        .lumoraCard()
    }

    private func settingToggle(_ title: String, detail: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.callout.weight(.medium))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.switch)
    }
}
