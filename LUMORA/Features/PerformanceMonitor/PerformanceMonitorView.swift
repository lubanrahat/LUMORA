//
//  PerformanceMonitorView.swift
//  LUMORA
//
//  Live CPU, memory, network, battery, thermal, and process data sampled from
//  mach, libproc, getifaddrs, and IOKit. Charts are drawn from the same samples.
//

import SwiftUI
import AppKit
import Combine

struct PerformanceMonitorView: View {
    @EnvironmentObject private var environment: AppEnvironment

    var body: some View {
        PerformanceContent(performance: environment.performance)
    }
}

private struct PerformanceContent: View {
    @ObservedObject var performance: PerformanceStore
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var environment: AppEnvironment
    @State private var volume = DiskInfo.mainVolume()
    @State private var pendingProcess: ProcessSample?
    @State private var showQuitConfirmation = false
    @State private var search = ""

    private var latest: PerformanceMetrics { performance.latest }
    private var isFirstSample: Bool { latest.timestamp == .distantPast }

    private var filteredProcesses: [ProcessSample] {
        let needle = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return latest.topProcesses }
        return latest.topProcesses.filter { $0.name.lowercased().contains(needle) || String($0.pid).contains(needle) }
    }

    var body: some View {
        ModulePage {
            ModuleHeader(
                "Performance Monitor",
                subtitle: "CPU, memory, network, battery, and processes measured in real time.",
                icon: "waveform.path.ecg"
            ) {
                Button {
                    performance.isPaused.toggle()
                } label: {
                    Label(performance.isPaused ? "Resume" : "Pause", systemImage: performance.isPaused ? "play.fill" : "pause.fill")
                }
                .buttonStyle(SecondaryActionButtonStyle(compact: true))
            }

            if isFirstSample {
                ProgressBanner(message: "Taking the first sample", detail: "CPU percentages need two samples a second apart.")
            }

            if performance.isPaused {
                InlineNotice(kind: .info, message: "Sampling is paused. Values stay at the last sample until you resume.")
            }

            summary
            charts
            HStack(alignment: .top, spacing: 14) {
                memoryCard
                    .frame(maxWidth: .infinity)
                batteryCard
                    .frame(width: 300)
            }
            processCard
            systemCard
        }
        .onChange(of: performance.history.count) { _ in
            if performance.history.count % 10 == 0 {
                volume = DiskInfo.mainVolume()
            }
        }
        .confirmationDialog(
            "Quit \(pendingProcess?.name ?? "this process")?",
            isPresented: $showQuitConfirmation,
            titleVisibility: .visible
        ) {
            Button("Quit Process", role: .destructive) {
                quitPendingProcess()
            }
            Button("Cancel", role: .cancel) { pendingProcess = nil }
        } message: {
            Text("LUMORA sends a normal quit signal (SIGTERM). Unsaved work may be lost. This is a running process, not a file, so nothing can be restored from the Trash.")
        }
    }

    // MARK: - Summary

    private var summary: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 166), spacing: 12)], spacing: 12) {
            StatTile(
                title: "CPU",
                value: Format.percent(latest.cpuPercent / 100),
                detail: "\(Format.percent(latest.cpuUserPercent / 100)) user · \(Format.percent(latest.cpuSystemPercent / 100)) system",
                symbol: "cpu",
                tint: Palette.accent
            )
            StatTile(
                title: "Memory",
                value: Format.bytes(Int64(latest.memoryUsed)),
                detail: "of \(Format.bytes(Int64(latest.memoryTotal))) · \(Format.percent(latest.memoryUsedFraction))",
                symbol: "memorychip",
                tint: Palette.violet
            )
            StatTile(
                title: "Network",
                value: Format.rate(latest.networkDownBytesPerSecond),
                detail: "\(Format.rate(latest.networkUpBytesPerSecond)) up",
                symbol: "network",
                tint: Palette.cyan
            )
            StatTile(
                title: "Battery",
                value: latest.battery.chargeFraction.map { Format.percent($0) } ?? "No battery",
                detail: latest.battery.isPresent
                    ? (latest.battery.isCharging ? "Charging" : (latest.battery.minutesRemaining.map { "\($0) min remaining" } ?? "On battery"))
                    : "Desktop Mac or external power",
                symbol: batterySymbol,
                tint: batteryTint
            )
            StatTile(
                title: "Thermal",
                value: latest.thermalState,
                detail: latest.lowPowerMode ? "Low Power Mode on" : "Low Power Mode off",
                symbol: "thermometer.medium",
                tint: thermalTint
            )
            StatTile(
                title: "Processes",
                value: Format.number(latest.processCount),
                detail: "\(SystemSnapshot.current().processorSummary)",
                symbol: "list.bullet.rectangle",
                tint: Palette.sky
            )
        }
    }

    private var batterySymbol: String {
        guard latest.battery.isPresent else { return "desktopcomputer" }
        if latest.battery.isCharging { return "battery.100.bolt" }
        if let charge = latest.battery.chargeFraction {
            if charge < 0.15 { return "battery.0" }
            if charge < 0.4 { return "battery.25" }
            if charge < 0.7 { return "battery.50" }
            if charge < 0.9 { return "battery.75" }
        }
        return "battery.100"
    }

    private var batteryTint: Color {
        guard let charge = latest.battery.chargeFraction else { return Palette.secondaryText }
        if charge < 0.15 { return Palette.coral }
        if charge < 0.35 { return Palette.amber }
        return Palette.mint
    }

    private var thermalTint: Color {
        switch latest.thermalState {
        case "Critical": return Palette.coral
        case "Serious": return Palette.coral
        case "Fair": return Palette.amber
        default: return Palette.mint
        }
    }

    // MARK: - Charts

    private var charts: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionTitle(
                title: "Recent load",
                subtitle: "\(performance.history.count) samples · one per second while LUMORA is open",
                trailing: "Free \(Format.bytes(volume.availableBytes))"
            )
            HStack(spacing: 18) {
                chartColumn(
                    title: "CPU",
                    value: Format.percent(latest.cpuPercent / 100),
                    values: performance.history.map { min(100, $0.cpuPercent) },
                    maxValue: 100,
                    tint: Palette.accent
                )
                chartColumn(
                    title: "Memory used",
                    value: Format.percent(latest.memoryUsedFraction),
                    values: performance.history.map { $0.memoryUsedFraction * 100 },
                    maxValue: 100,
                    tint: Palette.violet
                )
                chartColumn(
                    title: "Network down",
                    value: Format.rate(latest.networkDownBytesPerSecond),
                    values: performance.history.map { $0.networkDownBytesPerSecond },
                    maxValue: chartMax(performance.history.map { $0.networkDownBytesPerSecond }),
                    tint: Palette.cyan
                )
            }
            DividerLine()
            HStack(spacing: 18) {
                MetricRing(fraction: latest.cpuPercent / 100, tint: Palette.accent, label: "CPU")
                MetricRing(fraction: latest.memoryUsedFraction, tint: Palette.violet, label: "RAM")
                MetricRing(fraction: volume.usedFraction, tint: Palette.amber, label: "Disk")
                if latest.battery.isPresent, let charge = latest.battery.chargeFraction {
                    MetricRing(fraction: charge, tint: charge < 0.2 ? Palette.coral : Palette.mint, label: "Battery")
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 3) {
                    Text("Volume \(volume.name)")
                        .font(.caption.weight(.medium))
                    Text("\(Format.bytes(volume.usedBytes)) used of \(Format.bytes(volume.totalBytes))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text("\(Format.bytes(volume.importantAvailableBytes)) available for important use")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .lumoraCard()
    }

    private func chartColumn(title: String, value: String, values: [Double], maxValue: Double, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.caption.weight(.semibold))
                Spacer()
                Text(value)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Sparkline(values: values, maxValue: maxValue, tint: tint)
                .frame(height: 62)
            Text(values.isEmpty ? "Waiting for samples" : "\(values.count) samples")
                .font(.system(size: 9))
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity)
    }

    private func chartMax(_ values: [Double]) -> Double {
        max(1_024, (values.max() ?? 0) * 1.15)
    }

    // MARK: - Memory

    private var memoryCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle(title: "Memory breakdown", subtitle: "Physical memory reported by the kernel")
            let total = max(1, latest.memoryTotal)
            CapacityBar(segments: [
                (Double(latest.memoryApp) / Double(total), Palette.violet),
                (Double(latest.memoryWired) / Double(total), Palette.coral),
                (Double(latest.memoryCompressed) / Double(total), Palette.amber),
                (Double(latest.memoryCached) / Double(total), Palette.cyan),
                (Double(latest.memoryFree) / Double(total), Palette.fill)
            ])
            VStack(spacing: 6) {
                legendRow("App memory", latest.memoryApp, Palette.violet)
                legendRow("Wired", latest.memoryWired, Palette.coral)
                legendRow("Compressed", latest.memoryCompressed, Palette.amber)
                legendRow("Cached files", latest.memoryCached, Palette.cyan)
                legendRow("Free", latest.memoryFree, Palette.secondaryText)
                if latest.memorySwapUsed > 0 {
                    DividerLine()
                    legendRow("Swap used", latest.memorySwapUsed, Palette.amber)
                }
            }
            Text("App + wired + compressed is shown as used memory. Cached files are reclaimable by macOS and are not counted as pressure.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .lumoraCard()
    }

    private func legendRow(_ title: String, _ bytes: UInt64, _ tint: Color) -> some View {
        HStack(spacing: 7) {
            RoundedRectangle(cornerRadius: 2)
                .fill(tint)
                .frame(width: 8, height: 8)
            Text(title)
                .font(.caption)
            Spacer()
            Text(Format.bytes(Int64(bytes)))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Battery

    private var batteryCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle(title: "Battery", subtitle: latest.battery.isPresent ? "From IOKit power sources" : "No internal battery")
            if latest.battery.isPresent {
                HStack(spacing: 14) {
                    MetricRing(
                        fraction: latest.battery.chargeFraction ?? 0,
                        tint: batteryTint,
                        lineWidth: 8,
                        label: "Charge"
                    )
                    VStack(alignment: .leading, spacing: 4) {
                        Text(latest.battery.isCharging ? "Charging" : (latest.battery.isPluggedIn ? "Plugged in" : "On battery"))
                            .font(.callout.weight(.semibold))
                        if let minutes = latest.battery.minutesRemaining, !latest.battery.isPluggedIn {
                            Text("About \(minutes) minutes remaining")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if let condition = latest.battery.condition {
                            Text(condition)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                    Spacer()
                }
                DividerLine()
                if let health = latest.battery.healthFraction {
                    KeyValueRow(key: "Health", value: Format.percent(health))
                }
                if let cycles = latest.battery.cycleCount {
                    KeyValueRow(key: "Cycle count", value: Format.number(cycles))
                }
                KeyValueRow(key: "Charging", value: latest.battery.isCharging ? "Yes" : "No")
                KeyValueRow(key: "Power adapter", value: latest.battery.isPluggedIn ? "Connected" : "Not connected")
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text("This Mac reports no internal battery.")
                        .font(.callout)
                    Text("Battery health and cycle count are read only when a battery exists; LUMORA does not estimate them.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 8)
            }
        }
        .lumoraCard()
    }

    // MARK: - Processes

    private var processCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                SectionTitle(title: "Top processes", subtitle: "Highest CPU, then memory. Sampled every two seconds.")
                Spacer()
                SearchField(text: $search, placeholder: "Filter process")
                    .frame(width: 220)
            }
            DividerLine()
            HStack(spacing: 10) {
                Text("Process").frame(maxWidth: .infinity, alignment: .leading)
                Text("PID").frame(width: 56, alignment: .trailing)
                Text("CPU").frame(width: 58, alignment: .trailing)
                Text("Memory").frame(width: 82, alignment: .trailing)
                Text("").frame(width: 52)
            }
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)

            if filteredProcesses.isEmpty {
                Text(search.isEmpty ? "Waiting for a process sample." : "No process matches this filter.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
            } else {
                VStack(spacing: 0) {
                    ForEach(filteredProcesses) { process in
                        processRow(process)
                        DividerLine()
                    }
                }
            }
        }
        .lumoraCard()
    }

    private func processRow(_ process: ProcessSample) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: process.cpuPercent > 40 ? "flame.fill" : "gearshape")
                    .font(.system(size: 10))
                    .foregroundStyle(process.cpuPercent > 40 ? Palette.coral : Palette.secondaryText)
                    .frame(width: 14)
                Text(process.name)
                    .font(.callout)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text("\(process.pid)")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.tertiary)
                .frame(width: 56, alignment: .trailing)
            Text(Format.percent(min(1, process.cpuPercent / 100), decimals: 1))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(process.cpuPercent > 25 ? Palette.coral : Palette.secondaryText)
                .frame(width: 58, alignment: .trailing)
            Text(Format.bytes(Int64(process.memoryBytes)))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 82, alignment: .trailing)
            Button {
                pendingProcess = process
                showQuitConfirmation = true
            } label: {
                Text("Quit")
                    .font(.caption2.weight(.medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(ProcessControl.canTerminate(pid: process.pid) ? Palette.coral : Palette.tertiaryText)
            .disabled(!ProcessControl.canTerminate(pid: process.pid))
            .frame(width: 52, alignment: .trailing)
            .help(ProcessControl.canTerminate(pid: process.pid) ? "Send a quit signal to \(process.name)" : "Protected process")
        }
        .padding(.vertical, 5)
    }

    private func quitPendingProcess() {
        guard let process = pendingProcess else { return }
        let result = ProcessControl.terminate(pid: process.pid)
        switch result {
        case .success:
            environment.activity.log("performance", "Quit \(process.name)", details: "PID \(process.pid)")
            appState.show(.info("Quit requested", message: "\(process.name) received a normal quit signal."))
        case .failure(let error):
            appState.show(.error("Could not quit \(process.name)", message: error.localizedDescription))
        }
        pendingProcess = nil
    }

    // MARK: - System

    private var systemCard: some View {
        let snapshot = SystemSnapshot.current()
        return VStack(alignment: .leading, spacing: 10) {
            SectionTitle(title: "This Mac", subtitle: "Hardware facts reported by macOS")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 10)], spacing: 8) {
                KeyValueRow(key: "Model", value: snapshot.modelIdentifier)
                KeyValueRow(key: "Chip", value: snapshot.chipName)
                KeyValueRow(key: "Architecture", value: snapshot.architecture + (snapshot.isAppleSilicon ? " · Apple silicon" : " · Intel"))
                KeyValueRow(key: "Cores", value: snapshot.processorSummary)
                KeyValueRow(key: "Memory", value: Format.bytes(Int64(snapshot.memoryBytes)))
                KeyValueRow(key: "macOS", value: "\(snapshot.osVersion) (\(snapshot.osBuild))")
                KeyValueRow(key: "Uptime", value: Format.uptime(snapshot.uptime))
                KeyValueRow(key: "Booted", value: Format.date(snapshot.bootDate))
            }
        }
        .lumoraCard()
    }
}

// MARK: - Sparkline

private struct Sparkline: View {
    let values: [Double]
    let maxValue: Double
    let tint: Color

    var body: some View {
        GeometryReader { proxy in
            let points = normalizedPoints(in: proxy.size)
            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Palette.fill.opacity(0.4))
                if points.count > 1 {
                    Path { path in
                        path.move(to: CGPoint(x: points[0].x, y: proxy.size.height))
                        path.addLines(points)
                        path.addLine(to: CGPoint(x: points[points.count - 1].x, y: proxy.size.height))
                        path.closeSubpath()
                    }
                    .fill(
                        LinearGradient(
                            colors: [tint.opacity(0.28), tint.opacity(0.02)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    Path { path in
                        path.addLines(points)
                    }
                    .stroke(tint, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                } else {
                    Text("…")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(values.isEmpty ? "No samples yet" : "Chart with \(values.count) samples")
    }

    private func normalizedPoints(in size: CGSize) -> [CGPoint] {
        let visible = Array(values.suffix(120))
        guard visible.count > 1, size.width > 0, size.height > 0 else { return [] }
        let maximum = max(1, maxValue)
        let step = size.width / CGFloat(visible.count - 1)
        return visible.enumerated().map { index, value in
            let clamped = min(maximum, max(0, value))
            let y = size.height - (CGFloat(clamped / maximum) * (size.height - 3)) - 1.5
            return CGPoint(x: CGFloat(index) * step, y: y)
        }
    }
}
