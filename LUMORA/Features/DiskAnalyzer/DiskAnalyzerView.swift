//
//  DiskAnalyzerView.swift
//  LUMORA
//
//  Interactive storage map. Each level is measured from the file system and can
//  be explored folder by folder, with a treemap and a precise list.
//

import SwiftUI
import AppKit
import Combine
import os

@MainActor
final class DiskAnalyzerModel: ObservableObject {
    enum Phase: Equatable { case idle, scanning, results }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var level: DiskLevel?
    @Published private(set) var pathStack: [URL] = []
    @Published var selected: String?
    @Published var progress = ScanProgress.phase("Ready")
    @Published private(set) var isCleaning = false
    @Published private(set) var volume = DiskInfo.mainVolume()
    @Published var showDeleteConfirmation = false
    @Published var lastReport: CleanupReport?

    private var scanTask: Task<Void, Never>?
    private var exclusions: [String] = []

    var selectedChild: DiskChild? {
        guard let selected, let level else { return nil }
        return level.children.first { $0.id == selected }
    }

    var canDelete: Bool {
        guard let child = selectedChild else { return false }
        return !child.isAggregate && !child.path.isEmpty
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.title = "Analyze a folder"
        panel.prompt = "Analyze"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            analyze(url: url, exclusions: exclusions, resetStack: true)
        }
    }

    func analyze(url: URL, exclusions: [String], resetStack: Bool) {
        self.exclusions = exclusions
        scanTask?.cancel()
        phase = .scanning
        lastReport = nil
        volume = DiskInfo.mainVolume()
        if resetStack { pathStack = [url] }
        progress = .phase("Measuring \(url.lastPathComponent)")

        scanTask = Task { [weak self] in
            guard let self else { return }
            let root = url.standardizedFileURL
            let exclusionsSnapshot = exclusions
            do {
                let output = try await Task.detached(priority: .userInitiated) {
                    try DiskAnalyzerService.analyze(directory: root, exclusions: exclusionsSnapshot) { [weak self] progress in
                        Task { @MainActor [weak self] in self?.progress = progress }
                    }
                }.value
                guard !Task.isCancelled else { return }
                self.level = output
                self.selected = output.children.first?.id
                self.phase = .results
                self.progress = ScanProgress(
                    phase: "Finished",
                    itemsScanned: output.children.count,
                    bytesFound: output.totalBytes,
                    fraction: 1
                )
            } catch is CancellationError {
                if self.phase == .scanning { self.phase = .idle }
            } catch {
                self.phase = .idle
                self.progress = .phase("Could not analyze this folder")
                AppLog.scanner.error("Disk analysis failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func cancel() {
        scanTask?.cancel()
        scanTask = nil
        phase = .idle
    }

    func drill(into child: DiskChild) {
        guard child.isDirectory, !child.isAggregate else { return }
        pathStack.append(child.url)
        analyze(url: child.url, exclusions: exclusions, resetStack: false)
    }

    func goUp() {
        guard pathStack.count > 1 else { return }
        pathStack.removeLast()
        guard let parent = pathStack.last else { return }
        analyze(url: parent, exclusions: exclusions, resetStack: false)
    }

    func jump(to index: Int) {
        guard index >= 0, index < pathStack.count, index != pathStack.count - 1 else { return }
        let url = pathStack[index]
        pathStack = Array(pathStack.prefix(index + 1))
        analyze(url: url, exclusions: exclusions, resetStack: false)
    }

    func requestDelete(settings: SettingsStore) {
        guard canDelete else { return }
        if settings.confirmBeforeCleaning {
            showDeleteConfirmation = true
        } else {
            performDelete(activity: nil, appState: nil)
        }
    }

    func performDelete(activity: ActivityCenter?, appState: AppState?) {
        guard let child = selectedChild, !child.isAggregate, let level, !isCleaning else { return }
        isCleaning = true
        let root = level.url
        Task {
            let report = await Task.detached(priority: .userInitiated) {
                CleanupEngine.trash(
                    [URL(fileURLWithPath: child.path)],
                    allowedRoots: [root],
                    allowPersonalData: false
                )
            }.value
            self.lastReport = report
            self.isCleaning = false
            if report.removedItems > 0 {
                activity?.log("cleanup", "Moved \(child.name) to the Trash", details: "Freed \(Format.bytes(report.freedBytes)) from \(level.name)")
                appState?.show(.success("Moved to Trash", message: "\(child.name) can be restored until the Trash is emptied."))
                self.analyze(url: root, exclusions: self.exclusions, resetStack: false)
            } else if let failure = report.failures.first {
                appState?.show(.error("Could not move this item", message: failure.message))
            }
        }
    }
}

struct DiskAnalyzerView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var appState: AppState
    @StateObject private var model = DiskAnalyzerModel()

    private let colors: [Color] = [
        Palette.accent, Palette.violet, Palette.cyan, Palette.mint,
        Palette.amber, Palette.coral, Palette.sky
    ]

    var body: some View {
        ModulePage {
            ModuleHeader(
                "Disk Analyzer",
                subtitle: "Explore storage folder by folder with a map built from real sizes.",
                icon: "chart.bar.doc.horizontal"
            ) {
                if model.phase == .scanning {
                    Button("Cancel") { model.cancel() }
                        .buttonStyle(SecondaryActionButtonStyle(compact: true))
                }
                Button("Choose Folder…") {
                    model.chooseFolder()
                }
                .buttonStyle(SecondaryActionButtonStyle(compact: true))
                Button {
                    let home = FileManager.default.homeDirectoryForCurrentUser
                    model.analyze(url: home, exclusions: environment.exclusions.paths, resetStack: true)
                } label: {
                    Label("Analyze Home", systemImage: "house")
                }
                .buttonStyle(PrimaryActionButtonStyle(compact: true))
            }

            if model.phase == .idle {
                EmptyStateView(
                    icon: "chart.bar.doc.horizontal",
                    title: "Map your storage",
                    message: "Analyze your home folder or choose any directory. LUMORA measures directories on this Mac and never uploads a path.",
                    actionTitle: "Analyze Home Folder",
                    action: {
                        let home = FileManager.default.homeDirectoryForCurrentUser
                        model.analyze(url: home, exclusions: environment.exclusions.paths, resetStack: true)
                    }
                )
                .lumoraCard()
            }

            if model.phase == .scanning {
                ProgressBanner(
                    message: model.progress.phase,
                    detail: model.progress.currentPath.map(Format.abbreviatedPath) ?? "Measuring disk usage",
                    fraction: model.progress.fraction,
                    onCancel: { model.cancel() }
                )
            }

            if model.phase == .results, let level = model.level {
                breadcrumb
                if level.inaccessible > 0 {
                    InlineNotice(kind: .warning, message: "\(level.inaccessible) items could not be read. Protected system folders are skipped automatically.")
                }
                summary(level)
                treemap(level)
                childrenList(level)
                if let report = model.lastReport, !report.failures.isEmpty {
                    InlineNotice(kind: .error, message: "The last item could not be moved: \(report.failures.first?.message ?? "Unknown error")")
                }
            }
        }
        .confirmationDialog(
            "Move \(model.selectedChild?.name ?? "this item") to the Trash?",
            isPresented: $model.showDeleteConfirmation,
            titleVisibility: .visible
        ) {
            Button("Move to Trash", role: .destructive) {
                model.performDelete(activity: environment.activity, appState: appState)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("LUMORA re-validates the path against the folder you are analyzing. System and protected personal locations are refused even if selected.")
        }
    }

    private var breadcrumb: some View {
        HStack(spacing: 6) {
            Button {
                model.goUp()
            } label: {
                Image(systemName: "chevron.up")
                    .font(.system(size: 10, weight: .semibold))
            }
            .buttonStyle(QuietIconButtonStyle())
            .disabled(model.pathStack.count <= 1)
            .help("Go to parent folder")

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 3) {
                    ForEach(Array(model.pathStack.enumerated()), id: \.offset) { index, url in
                        if index > 0 {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 8))
                                .foregroundStyle(.tertiary)
                        }
                        Button {
                            model.jump(to: index)
                        } label: {
                            Text(index == 0 ? Format.abbreviatedPath(url.path) : url.lastPathComponent)
                                .font(.caption.weight(index == model.pathStack.count - 1 ? .semibold : .regular))
                                .foregroundStyle(index == model.pathStack.count - 1 ? .primary : .secondary)
                                .lineLimit(1)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            Spacer()
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([model.level?.url ?? FileManager.default.homeDirectoryForCurrentUser])
            } label: {
                Label("Reveal", systemImage: "arrow.right.circle")
            }
            .buttonStyle(SecondaryActionButtonStyle(compact: true))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 8).fill(Palette.fill.opacity(0.6)))
    }

    private func summary(_ level: DiskLevel) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 172), spacing: 12)], spacing: 12) {
            StatTile(
                title: "This folder",
                value: Format.bytes(level.totalBytes),
                detail: Format.abbreviatedPath(level.path),
                symbol: "folder",
                tint: Palette.accent
            )
            StatTile(
                title: "Direct children",
                value: Format.number(level.children.count),
                detail: "\(Format.number(level.fileCount)) files at this level",
                symbol: "square.grid.2x2",
                tint: Palette.violet
            )
            StatTile(
                title: "Largest",
                value: level.children.first.map { Format.bytes($0.size) } ?? "—",
                detail: level.children.first?.name ?? "Empty folder",
                symbol: "arrow.up.right",
                tint: Palette.amber
            )
            StatTile(
                title: "Free space",
                value: Format.bytes(model.volume.availableBytes),
                detail: "\(Format.bytes(model.volume.importantAvailableBytes)) available for important use",
                symbol: "externaldrive",
                tint: Palette.mint
            )
        }
    }

    private func treemap(_ level: DiskLevel) -> some View {
        let children = Array(level.children.filter { $0.size > 0 }.prefix(60))
        let sizes = children.map { Double($0.size) }
        return VStack(alignment: .leading, spacing: 10) {
            SectionTitle(title: "Treemap", subtitle: "Rectangles are proportional to measured size. Click a folder to open it.")
            GeometryReader { proxy in
                let rects = DiskAnalyzerService.layout(sizes: sizes, in: CGRect(origin: .zero, size: proxy.size))
                ZStack(alignment: .topLeading) {
                    ForEach(Array(children.enumerated()), id: \.element.id) { index, child in
                        if index < rects.count {
                            treemapCell(child, rect: rects[index], color: colors[index % colors.count])
                        }
                    }
                }
            }
            .frame(height: 340)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .lumoraCard()
    }

    private func treemapCell(_ child: DiskChild, rect: CGRect, color: Color) -> some View {
        let isSelected = model.selected == child.id
        return Button {
            model.selected = child.id
        } label: {
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(color.opacity(isSelected ? 0.95 : 0.72))
                if rect.width > 64 && rect.height > 24 {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(child.name)
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        if rect.height > 40 {
                            Text(Format.bytes(child.size))
                                .font(.system(size: 8))
                                .foregroundStyle(.white.opacity(0.85))
                                .lineLimit(1)
                        }
                    }
                    .padding(.horizontal, 5)
                    .padding(.vertical, 4)
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .strokeBorder(isSelected ? Color.white.opacity(0.9) : Color.black.opacity(0.12), lineWidth: isSelected ? 1.5 : 0.5)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(width: max(0, rect.width - 2), height: max(0, rect.height - 2))
        .position(x: rect.midX, y: rect.midY)
        .help("\(child.name) — \(Format.bytes(child.size))")
        .onTapGesture(count: 2) {
            model.drill(into: child)
        }
        .contextMenu {
            if child.isDirectory && !child.isAggregate {
                Button("Open Folder") { model.drill(into: child) }
            }
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([child.url]) }
            Button("Select") { model.selected = child.id }
        }
    }

    private func childrenList(_ level: DiskLevel) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                SectionTitle(title: "Contents", subtitle: "Sorted by size")
                Spacer()
                if model.canDelete {
                    Button {
                        model.requestDelete(settings: environment.settings)
                    } label: {
                        Label("Move \(model.selectedChild?.name ?? "item") to Trash", systemImage: "trash")
                    }
                    .buttonStyle(SecondaryActionButtonStyle(compact: true))
                    .disabled(model.isCleaning)
                }
            }

            ForEach(level.children) { child in
                HStack(spacing: 10) {
                    Button {
                        model.selected = child.id
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: child.isAggregate ? "ellipsis.circle" : (child.isDirectory ? "folder" : "doc"))
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(child.isDirectory ? Palette.accent : Palette.secondaryText)
                                .frame(width: 20)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(child.name)
                                    .font(.callout.weight(.medium))
                                    .lineLimit(1)
                                if child.isDirectory && !child.isAggregate {
                                    Text("Double-click or press Open to analyze")
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                } else if child.fileCount > 0 {
                                    Text("\(Format.number(child.fileCount)) files")
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            Spacer(minLength: 8)
                            GeometryReader { proxy in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(Palette.fill)
                                    Capsule()
                                        .fill(Palette.accent.opacity(0.55))
                                        .frame(width: max(2, proxy.size.width * fraction(child, level: level)))
                                }
                            }
                            .frame(width: 110, height: 6)
                            Text(Format.percent(fraction(child, level: level)))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.tertiary)
                                .frame(width: 34, alignment: .trailing)
                            Text(Format.bytes(child.size))
                                .font(.caption.weight(.medium).monospacedDigit())
                                .frame(width: 76, alignment: .trailing)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if child.isDirectory && !child.isAggregate {
                        Button {
                            model.drill(into: child)
                        } label: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Open \(child.name)")
                    }
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([child.url])
                    } label: {
                        Image(systemName: "arrow.right.circle")
                            .font(.system(size: 12))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Reveal \(child.name) in Finder")
                }
                .padding(.vertical, 5)
                .padding(.horizontal, 6)
                .background(
                    RoundedRectangle(cornerRadius: 7)
                        .fill(model.selected == child.id ? Palette.accent.opacity(0.08) : .clear)
                )
                DividerLine()
            }
        }
        .lumoraCard()
    }

    private func fraction(_ child: DiskChild, level: DiskLevel) -> Double {
        guard level.totalBytes > 0 else { return 0 }
        return min(1, Double(child.size) / Double(level.totalBytes))
    }
}
