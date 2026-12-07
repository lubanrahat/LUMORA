//
//  DashboardView.swift
//  LUMORA
//
//  A real system overview: hardware, storage, live resource usage, installed
//  apps, launch items, last scan, recoverable space, and local activity. Every
//  number comes from macOS APIs or LUMORA's own database.
//

import SwiftUI
import AppKit
import Combine

@MainActor
final class DashboardModel: ObservableObject {
    @Published private(set) var system = SystemSnapshot.current()
    @Published private(set) var volume = DiskInfo.mainVolume()
    @Published private(set) var installedApplicationCount: Int?
    @Published private(set) var startupItemCount: Int?
    @Published private(set) var lastScan: ScanSessionRecord?
    @Published private(set) var recoverableBytes: Int64?
    @Published private(set) var isRefreshing = false
    @Published private(set) var refreshedAt = Date()

    func refresh(environment: AppEnvironment) async {
        isRefreshing = true
        system = SystemSnapshot.current()
        volume = DiskInfo.mainVolume()
        lastScan = try? environment.scanStore.sessions(limit: 1).first
        recoverableBytes = try? environment.scanStore.lastRecoverableBytes()
        refreshedAt = Date()

        let result = await Task.detached(priority: .utility) { () -> (Int, Int) in
            (Self.countApplications(), Self.countStartupItems())
        }.value
        installedApplicationCount = result.0
        startupItemCount = result.1
        isRefreshing = false
    }

    nonisolated private static func countApplications() -> Int {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let roots = [
            URL(fileURLWithPath: "/Applications"),
            home.appendingPathComponent("Applications")
        ]
        var seen = Set<String>()
        for root in roots {
            guard let enumerator = FileManager.default.enumerator(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsPackageDescendants, .skipsHiddenFiles],
                errorHandler: { _, _ in true }
            ) else { continue }
            for case let url as URL in enumerator {
                if url.pathExtension.lowercased() == "app" {
                    seen.insert(url.standardizedFileURL.path)
                    enumerator.skipDescendants()
                }
            }
        }
        return seen.count
    }

    nonisolated private static func countStartupItems() -> Int {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let roots = [
            home.appendingPathComponent("Library/LaunchAgents"),
            URL(fileURLWithPath: "/Library/LaunchAgents"),
            URL(fileURLWithPath: "/Library/LaunchDaemons")
        ]
        var count = 0
        for root in roots {
            guard let items = try? FileManager.default.contentsOfDirectory(atPath: root.path) else { continue }
            count += items.filter { $0.hasSuffix(".plist") }.count
        }
        return count
    }
}

struct DashboardView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var appState: AppState
    @StateObject private var model = DashboardModel()

    var body: some View {
        ModulePage {
            ModuleHeader(
                "Dashboard",
                subtitle: "Everything on this Mac, without an account or a cloud service.",
                icon: "rectangle.grid.2x2"
            ) {
                Button {
                    Task { await model.refresh(environment: environment) }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .buttonStyle(SecondaryActionButtonStyle(compact: true))
                .disabled(model.isRefreshing)
            }

            PermissionBannerView(permissions: environment.permissions) {
                environment.permissions.openFullDiskAccessSettings()
            }

            heroCard
            quickActions
            overviewGrid
            HStack(alignment: .top, spacing: 18) {
                storageCard
                DashboardHealthCard(performance: environment.performance) {
                    appState.navigate(to: .performanceMonitor)
                }
                .frame(maxWidth: .infinity)
            }
            DashboardActivityCard(activity: environment.activity) {
                appState.navigate(to: .scanHistory)
            }
        }
        .task {
            await model.refresh(environment: environment)
        }
    }

    private var heroCard: some View {
        HStack(alignment: .center, spacing: 26) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Badge(text: model.system.isAppleSilicon ? "Apple Silicon" : "Intel", tint: Palette.mint)
                    Badge(text: "macOS \(model.system.osVersion)", tint: Palette.sky)
                    Badge(text: "Build \(model.system.osBuild)", tint: Palette.secondaryText)
                }
                Text(model.system.deviceName)
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text("\(model.system.chipName) · \(model.system.modelIdentifier)")
                    .font(.callout)
                    .foregroundStyle(.secondary)

                Grid(alignment: .leading, horizontalSpacing: 26, verticalSpacing: 7) {
                    GridRow {
                        miniFact("Memory", Format.bytes(Int64(model.system.memoryBytes)))
                        miniFact("CPU", model.system.processorSummary)
                    }
                    GridRow {
                        miniFact("Uptime", Format.uptime(model.system.uptime))
                        miniFact("Booted", Format.date(model.system.bootDate))
                    }
                }
                .padding(.top, 2)
            }
            Spacer(minLength: 12)
            VStack(spacing: 9) {
                ZStack {
                    Circle()
                        .stroke(Palette.fill, lineWidth: 12)
                    Circle()
                        .trim(from: 0, to: max(0.01, model.volume.usedFraction))
                        .stroke(
                            AngularGradient(
                                colors: [Palette.accent, Palette.violet],
                                center: .center,
                                startAngle: .degrees(-90),
                                endAngle: .degrees(270)
                            ),
                            style: StrokeStyle(lineWidth: 12, lineCap: .round)
                        )
                        .rotationEffect(.degrees(-90))
                    VStack(spacing: 1) {
                        Text(Format.percent(model.volume.usedFraction))
                            .font(.system(size: 19, weight: .bold, design: .rounded))
                        Text("used")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 108, height: 108)
                Text("\(Format.bytes(model.volume.availableBytes)) free")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Disk \(Format.percent(model.volume.usedFraction)) used, \(Format.bytes(model.volume.availableBytes)) available")
        }
        .lumoraCard(padding: 22)
    }

    private func miniFact(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label.uppercased())
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.tertiary)
                .tracking(0.5)
            Text(value)
                .font(.caption.weight(.medium))
                .lineLimit(1)
        }
    }

    private var quickActions: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 168), spacing: 12)], spacing: 12) {
            quickAction(.smartScan, title: "Smart Scan", detail: "Find junk, privacy traces, and storage wins", icon: "sparkles", tint: Palette.violet)
            quickAction(.cleanClutter, title: "Clean Clutter", detail: "Caches, logs, and crash reports", icon: "sparkle.magnifyingglass", tint: Palette.cyan)
            quickAction(.diskAnalyzer, title: "Analyze Storage", detail: "Explore every folder as a treemap", icon: "chart.bar.doc.horizontal", tint: Palette.sky)
            quickAction(.appUninstaller, title: "Manage Apps", detail: "Remove apps with their leftovers", icon: "xmark.app", tint: Palette.amber)
            quickAction(.startupManager, title: "Startup Items", detail: "See what runs when you log in", icon: "power", tint: Palette.mint)
        }
    }

    private func quickAction(_ module: SidebarModule, title: String, detail: String, icon: String, tint: Color) -> some View {
        Button {
            appState.navigate(to: module)
        } label: {
            HStack(spacing: 11) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(tint.opacity(0.13))
                    Image(systemName: icon)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(tint)
                }
                .frame(width: 34, height: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(detail)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(Palette.card)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(Palette.separator.opacity(0.5), lineWidth: 0.75)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title). \(detail)")
    }

    private var overviewGrid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 156), spacing: 12)], spacing: 12) {
            StatTile(
                title: "Installed apps",
                value: model.installedApplicationCount.map(String.init) ?? "—",
                detail: "In Applications folders",
                symbol: "app.dashed",
                tint: Palette.sky
            )
            StatTile(
                title: "Startup items",
                value: model.startupItemCount.map(String.init) ?? "—",
                detail: "Launch agents and daemons",
                symbol: "power",
                tint: Palette.amber
            )
            LiveProcessTile(performance: environment.performance)
            StatTile(
                title: "Last scan",
                value: model.lastScan.map { Format.relative($0.startedAt) } ?? "Never",
                detail: model.lastScan?.title ?? "Run Smart Scan to begin",
                symbol: "clock.arrow.circlepath",
                tint: Palette.violet
            )
            StatTile(
                title: "Recoverable",
                value: model.recoverableBytes.map(Format.bytes) ?? "—",
                detail: model.recoverableBytes == nil ? "No completed scan yet" : "From the last completed scan",
                symbol: "arrow.down.circle",
                tint: Palette.mint
            )
        }
    }

    private var storageCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionTitle(
                title: "Storage",
                subtitle: model.volume.name,
                trailing: model.volume.format
            )
            CapacityBar(segments: [
                (model.volume.usedFraction, Palette.accent),
                (max(0, 1 - model.volume.usedFraction), Palette.fill)
            ])
            HStack {
                storageLegend("Used", Format.bytes(model.volume.usedBytes), Palette.accent)
                Spacer()
                storageLegend("Available", Format.bytes(model.volume.availableBytes), Palette.secondaryText)
            }
            DividerLine()
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Available for important use")
                        .font(.caption.weight(.medium))
                    Text("Includes space macOS can reclaim from purgeable data.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(Format.bytes(model.volume.importantAvailableBytes))
                    .font(.callout.weight(.semibold).monospacedDigit())
            }
            HStack(spacing: 8) {
                Button("Disk Analyzer") { appState.navigate(to: .diskAnalyzer) }
                    .buttonStyle(SecondaryActionButtonStyle(compact: true))
                Button("Large Files") { appState.navigate(to: .largeFiles) }
                    .buttonStyle(SecondaryActionButtonStyle(compact: true))
                Spacer()
                if model.volume.importantAvailableBytes > model.volume.availableBytes {
                    Badge(
                        text: "+\(Format.bytes(model.volume.importantAvailableBytes - model.volume.availableBytes)) purgeable",
                        tint: Palette.mint
                    )
                }
            }
        }
        .lumoraCard()
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func storageLegend(_ label: String, _ value: String, _ color: Color) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
            VStack(alignment: .leading, spacing: 1) {
                Text(label)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(.caption.weight(.semibold).monospacedDigit())
            }
        }
    }
}

// MARK: - Live subviews

private struct LiveProcessTile: View {
    @ObservedObject var performance: PerformanceStore

    var body: some View {
        StatTile(
            title: "Processes",
            value: performance.latest.processCount > 0 ? Format.number(performance.latest.processCount) : "—",
            detail: "Live from libproc",
            symbol: "cpu",
            tint: Palette.cyan
        )
    }
}

private struct DashboardHealthCard: View {
    @ObservedObject var performance: PerformanceStore
    let openMonitor: () -> Void

    var body: some View {
        let metrics = performance.latest
        VStack(alignment: .leading, spacing: 14) {
            SectionTitle(title: "Live health", subtitle: "Sampled every second")
            HStack(spacing: 18) {
                MetricRing(fraction: metrics.cpuPercent / 100, tint: Palette.coral, label: "CPU")
                MetricRing(fraction: metrics.memoryUsedFraction, tint: Palette.violet, label: "RAM")
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 5) {
                    infoLine("Thermal", metrics.thermalState)
                    if metrics.lowPowerMode {
                        Badge(text: "Low Power Mode", tint: Palette.amber)
                    }
                    if metrics.battery.isPresent {
                        infoLine("Battery", metrics.battery.chargeFraction.map(Format.percent) ?? "—")
                    }
                    infoLine("Download", Format.rate(metrics.networkDownBytesPerSecond))
                }
            }
            DividerLine()
            HStack {
                Text(metrics.memoryTotal > 0 ? "\(Format.bytes(Int64(metrics.memoryUsed))) of \(Format.bytes(Int64(metrics.memoryTotal))) memory in use" : "Collecting memory data…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Performance Monitor", action: openMonitor)
                    .buttonStyle(SecondaryActionButtonStyle(compact: true))
            }
        }
        .lumoraCard()
    }

    private func infoLine(_ label: String, _ value: String) -> some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption.weight(.medium).monospacedDigit())
        }
    }
}

private struct DashboardActivityCard: View {
    @ObservedObject var activity: ActivityCenter
    let viewHistory: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                SectionTitle(title: "Recent activity", subtitle: "Stored only on this Mac")
                Spacer()
                Button("Scan History", action: viewHistory)
                    .buttonStyle(SecondaryActionButtonStyle(compact: true))
            }
            if activity.recent.isEmpty {
                EmptyStateView(
                    icon: "clock",
                    title: "No activity yet",
                    message: "Run Smart Scan or clean a cache and LUMORA will keep a local record here."
                )
            } else {
                VStack(spacing: 0) {
                    ForEach(activity.recent.prefix(6)) { record in
                        HStack(spacing: 10) {
                            Image(systemName: icon(for: record.category))
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(tint(for: record.category))
                                .frame(width: 20)
                            Text(record.message)
                                .font(.callout)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            Text(Format.relative(record.date))
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, 6)
                        if record.id != activity.recent.prefix(6).last?.id {
                            DividerLine()
                        }
                    }
                }
            }
        }
        .lumoraCard()
    }

    private func icon(for category: String) -> String {
        switch category {
        case "cleanup": return "trash"
        case "scan": return "sparkles"
        case "privacy": return "hand.raised"
        case "automation": return "clock.arrow.circlepath"
        case "apps": return "xmark.app"
        case "trash": return "trash"
        default: return "circle.fill"
        }
    }

    private func tint(for category: String) -> Color {
        switch category {
        case "cleanup": return Palette.cyan
        case "scan": return Palette.violet
        case "privacy": return Palette.sky
        case "automation": return Palette.amber
        case "apps": return Palette.coral
        default: return Palette.secondaryText
        }
    }
}

private struct PermissionBannerView: View {
    @ObservedObject var permissions: PermissionsService
    let openSettings: () -> Void

    var body: some View {
        if permissions.fullDiskAccess != .granted {
            PermissionBanner(
                title: "Optional: Full Disk Access",
                message: "LUMORA works without it. Grant access only if you want to clean Safari data, protected browser profiles, or inspect system-level logs. LUMORA never bypasses macOS privacy controls.",
                actionTitle: "Open Settings",
                action: openSettings
            )
        }
    }
}
