//
//  RootView.swift
//  LUMORA
//
//  Native NavigationSplitView shell: sidebar, detail module, toolbar health,
//  global command palette, and toast notifications.
//

import SwiftUI
import AppKit

struct RootView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var environment: AppEnvironment
    @State private var didShowStartupWarning = false

    var body: some View {
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: Metrics.sidebarMinWidth, ideal: 246, max: 300)
        } detail: {
            detailView
        }
        .navigationTitle("LUMORA")
        .navigationSubtitle(appState.selection?.title ?? "")
        .navigationSplitViewStyle(.balanced)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                ToolbarHealthPill(performance: environment.performance) {
                    appState.navigate(to: .performanceMonitor)
                }
                Button {
                    appState.openCommandPalette()
                } label: {
                    Label("Search", systemImage: "magnifyingglass")
                }
                .help("Search modules (⌘K)")
            }
        }
        .safeAreaInset(edge: .bottom, alignment: .trailing) {
            toastOverlay
        }
        .sheet(isPresented: $appState.isCommandPalettePresented) {
            CommandPaletteView()
                .environmentObject(appState)
        }
        .onAppear {
            guard !didShowStartupWarning, let warning = environment.initializationWarning else { return }
            didShowStartupWarning = true
            appState.show(.warning("Temporary session", message: warning))
        }
        .frame(minWidth: 1040, minHeight: 680)
        .background(Palette.window)
    }

    @ViewBuilder
    private var detailView: some View {
        switch appState.selection ?? .dashboard {
        case .dashboard:
            DashboardView()
        case .settings:
            SettingsView()
        case .cleanClutter:
            CleanClutterView()
        case .browserCleaner:
            BrowserCleanerView()
        case .trashManager:
            TrashManagerView()
        case .duplicateFinder:
            DuplicateFinderView()
        case .largeFiles:
            LargeFileFinderView()
        case .diskAnalyzer:
            DiskAnalyzerView()
        case .photoAnalyzer:
            PhotoAnalyzerView()
        case .appUninstaller:
            AppUninstallerView()
        case .startupManager:
            StartupManagerView()
        case .softwareUpdater:
            SoftwareUpdaterView()
        case .performanceMonitor:
            PerformanceMonitorView()
        case .scanHistory:
            ScanHistoryView()
        case .cloudCleaner:
            CloudCleanerView()
        case .bookmarkManager:
            BookmarkManagerView()
        case .automation:
            AutomationView()
        case .smartScan:
            SmartScanView()
        }
    }

    private var toastOverlay: some View {
        VStack(alignment: .trailing, spacing: 8) {
            ForEach(appState.toasts) { toast in
                ToastView(toast: toast)
                    .onTapGesture { appState.dismiss(toast.id) }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .padding(.trailing, 18)
        .padding(.bottom, 16)
        .animation(.spring(response: 0.35, dampingFraction: 0.86), value: appState.toasts.count)
        .allowsHitTesting(!appState.toasts.isEmpty)
    }
}

// MARK: - Sidebar

struct SidebarView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var environment: AppEnvironment

    private var isSearching: Bool {
        !appState.sidebarSearch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            brandHeader
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 10)

            SearchField(text: $appState.sidebarSearch, placeholder: "Search modules")
                .padding(.horizontal, 12)
                .padding(.bottom, 8)

            List(selection: $appState.selection) {
                if isSearching {
                    Section("Results") {
                        let results = appState.filteredModules(matching: appState.sidebarSearch)
                        if results.isEmpty {
                            Text("No modules match")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(results) { row(for: $0) }
                        }
                    }
                } else {
                    ForEach(SidebarGroup.allCases) { group in
                        let modules = SidebarModule.sidebarOrder.filter { $0.group == group }
                        if !modules.isEmpty {
                            Section(group.title) {
                                ForEach(modules) { row(for: $0) }
                            }
                        }
                    }
                }
                Section {
                    row(for: .settings)
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)

            footer
        }
        .background(Palette.sidebar)
    }

    private func row(for module: SidebarModule) -> some View {
        Label(module.title, systemImage: module.icon)
            .tag(module)
            .help(module.subtitle)
            .accessibilityLabel("\(module.title). \(module.subtitle)")
    }

    private var brandHeader: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Palette.indigo, Palette.violet],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                Image(systemName: "sparkles")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
            }
            .frame(width: 31, height: 31)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 1) {
                Text("LUMORA")
                    .font(.system(size: 16, weight: .bold, design: .rounded))
                    .tracking(1.2)
                Text("Free forever")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.secondary)
                    .tracking(0.4)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("LUMORA, free forever")
    }

    private var footer: some View {
        VStack(spacing: 7) {
            DividerLine()
            HStack(spacing: 6) {
                Image(systemName: "lock.shield")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Palette.mint)
                Text("On-device only")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("v\(Bundle.main.shortVersion)")
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 10)
            .help("LUMORA does not include analytics, ads, accounts, or telemetry.")
        }
        .padding(.top, 6)
    }
}

// MARK: - Toolbar health

private struct ToolbarHealthPill: View {
    @ObservedObject var performance: PerformanceStore
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Circle()
                    .fill(healthColor)
                    .frame(width: 6, height: 6)
                Text("CPU \(Format.percent(performance.latest.cpuPercent / 100))")
                    .font(.caption2.monospacedDigit())
                Text("RAM \(Format.percent(performance.latest.memoryUsedFraction))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(
                Capsule(style: .continuous)
                    .fill(Palette.fill)
            )
        }
        .buttonStyle(.plain)
        .help("Open Performance Monitor")
        .accessibilityLabel("CPU \(Format.percent(performance.latest.cpuPercent / 100)), memory \(Format.percent(performance.latest.memoryUsedFraction))")
    }

    private var healthColor: Color {
        let cpu = performance.latest.cpuPercent
        if cpu > 85 { return Palette.coral }
        if cpu > 60 { return Palette.amber }
        return Palette.mint
    }
}

extension Bundle {
    var shortVersion: String {
        (infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0.0"
    }

    var buildNumber: String {
        (infoDictionary?["CFBundleVersion"] as? String) ?? "1"
    }
}
