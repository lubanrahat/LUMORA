//
//  CloudCleanerView.swift
//  LUMORA
//
//  Analysis-only view of iCloud Drive and third-party cloud folders. LUMORA
//  reports real local and logical sizes and hands management back to Finder.
//

import SwiftUI
import AppKit
import Combine
import os

@MainActor
final class CloudCleanerModel: ObservableObject {
    enum Phase: Equatable { case idle, scanning, results }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var roots: [CloudCleanerService.Root] = []
    @Published private(set) var result: CloudScanResult?
    @Published var search = ""
    @Published private(set) var expandedProviders: Set<String> = []
    @Published private(set) var progress = ScanProgress.phase("Ready")
    @Published var errorMessage: String?

    private var scanTask: Task<Void, Never>?

    var providers: [CloudProvider] { result?.providers ?? [] }

    var filteredProviders: [CloudProvider] {
        let needle = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return providers }
        return providers.compactMap { provider in
            let matching = provider.items.filter {
                $0.name.lowercased().contains(needle) || $0.path.lowercased().contains(needle)
            }
            guard !matching.isEmpty || provider.name.lowercased().contains(needle) else { return nil }
            return CloudProvider(
                id: provider.id,
                name: provider.name,
                rootPath: provider.rootPath,
                items: matching,
                accessible: provider.accessible,
                truncated: provider.truncated
            )
        }
    }

    func refreshRoots() {
        roots = CloudCleanerService.discoverRoots()
    }

    func scan() {
        refreshRoots()
        guard !roots.isEmpty else {
            errorMessage = "No synced cloud folders were found on this Mac."
            return
        }
        scanTask?.cancel()
        phase = .scanning
        errorMessage = nil
        progress = .phase("Looking for cloud folders")
        let rootsSnapshot = roots
        scanTask = Task { [weak self] in
            guard let self else { return }
            do {
                let output = try await Task.detached(priority: .userInitiated) {
                    try CloudCleanerService.scan(roots: rootsSnapshot) { [weak self] progress in
                        Task { @MainActor [weak self] in self?.progress = progress }
                    }
                }.value
                guard !Task.isCancelled else { return }
                self.result = output
                self.expandedProviders = Set(output.providers.prefix(3).map(\.id))
                self.phase = .results
                self.progress = ScanProgress(
                    phase: "Analysis complete",
                    itemsScanned: output.scannedFiles,
                    bytesFound: output.logicalBytes,
                    fraction: 1
                )
            } catch is CancellationError {
                if self.phase == .scanning { self.phase = .idle }
            } catch {
                self.phase = .idle
                self.errorMessage = error.localizedDescription
                self.progress = .phase("Cloud analysis failed")
                AppLog.scanner.error("Cloud analysis failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func cancel() {
        scanTask?.cancel()
        scanTask = nil
        phase = .idle
        progress = .phase("Analysis cancelled")
    }

    func toggle(_ provider: CloudProvider) {
        if expandedProviders.contains(provider.id) {
            expandedProviders.remove(provider.id)
        } else {
            expandedProviders.insert(provider.id)
        }
    }
}

struct CloudCleanerView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @StateObject private var model = CloudCleanerModel()

    var body: some View {
        ModulePage {
            ModuleHeader(
                "Cloud Cleaner",
                subtitle: "Understand what synced folders really occupy on this Mac.",
                icon: "cloud"
            ) {
                if model.phase == .scanning {
                    Button("Cancel") { model.cancel() }
                        .buttonStyle(SecondaryActionButtonStyle(compact: true))
                } else {
                    Button {
                        model.scan()
                    } label: {
                        Label(model.phase == .results ? "Analyze Again" : "Analyze", systemImage: "magnifyingglass")
                    }
                    .buttonStyle(PrimaryActionButtonStyle(compact: true))
                }
            }

            InlineNotice(
                kind: .info,
                message: "Cloud Cleaner is read-only. LUMORA measures synced folders on-device and never deletes, evicts, uploads, or reads your cloud account. Use Finder or the provider's app to change what is stored locally."
            )

            if let errorMessage = model.errorMessage {
                InlineNotice(kind: .warning, message: errorMessage)
            }

            if model.phase == .scanning {
                ProgressBanner(
                    message: model.progress.phase,
                    detail: model.progress.currentPath.map(Format.abbreviatedPath) ?? "\(Format.number(model.progress.itemsScanned)) files measured",
                    fraction: model.progress.fraction,
                    onCancel: { model.cancel() }
                )
            }

            if model.phase == .idle {
                discoverCard
            }

            if model.phase == .results, let result = model.result {
                summary(result)
                if result.providers.isEmpty {
                    EmptyStateView(
                        icon: "cloud",
                        title: "No cloud folders found",
                        message: "LUMORA looks for iCloud Drive, macOS CloudStorage providers, and common Dropbox, Google Drive, or OneDrive folders in your home directory."
                    )
                    .lumoraCard()
                } else {
                    providersCard(result)
                }
                if result.truncated {
                    InlineNotice(kind: .info, message: "Some providers contain more items than LUMORA measured. Sizes shown are from the items that were read.")
                }
                if result.inaccessible > 0 {
                    InlineNotice(kind: .warning, message: "\(result.inaccessible) cloud items could not be read. They may be online-only or protected by the provider.")
                }
            }
        }
        .task {
            model.refreshRoots()
        }
    }

    private var discoverCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle(
                title: "Detected synced locations",
                subtitle: "Found from their real paths on this Mac"
            )
            if model.roots.isEmpty {
                Text("No synced cloud folders were detected. iCloud Drive, Dropbox, Google Drive, and OneDrive are checked when present.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(model.roots, id: \.id) { root in
                    HStack(spacing: 9) {
                        Image(systemName: icon(for: root))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Palette.sky)
                            .frame(width: 18)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(root.name)
                                .font(.callout.weight(.medium))
                            Text(Format.abbreviatedPath(root.url.path))
                                .font(.caption2.monospaced())
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer()
                        Button {
                            NSWorkspace.shared.open(root.url)
                        } label: {
                            Image(systemName: "arrow.up.forward.app")
                                .font(.system(size: 11))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .help("Open \(root.name) in Finder")
                    }
                    .padding(.vertical, 3)
                }
            }
            DividerLine()
            HStack {
                Text("Logical size is what the files represent. Local size is what they currently occupy on this disk.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Spacer()
                Button {
                    model.scan()
                } label: {
                    Label("Analyze Cloud Folders", systemImage: "cloud")
                }
                .buttonStyle(PrimaryActionButtonStyle(compact: true))
                .disabled(model.roots.isEmpty)
            }
        }
        .lumoraCard()
    }

    private func summary(_ result: CloudScanResult) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 176), spacing: 12)], spacing: 12) {
            StatTile(
                title: "Synced data",
                value: Format.bytes(result.logicalBytes),
                detail: "Logical size across \(result.providers.count) locations",
                symbol: "cloud",
                tint: Palette.sky
            )
            StatTile(
                title: "On this Mac",
                value: Format.bytes(result.localBytes),
                detail: "Allocated blocks currently stored locally",
                symbol: "internaldrive",
                tint: Palette.violet
            )
            StatTile(
                title: "Files measured",
                value: Format.number(result.scannedFiles),
                detail: "Metadata only, never uploaded",
                symbol: "doc.on.doc",
                tint: Palette.cyan
            )
            StatTile(
                title: "Online only",
                value: Format.bytes(result.providers.reduce(0) { $0 + $1.onlineOnlyBytes }),
                detail: "iCloud items not downloaded to this Mac",
                symbol: "arrow.down.circle",
                tint: Palette.amber
            )
        }
    }

    private func providersCard(_ result: CloudScanResult) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle(title: "Locations", subtitle: "\(result.providers.count) synced folders")
            HStack {
                SearchField(text: $model.search, placeholder: "Filter items")
                    .frame(maxWidth: 280)
                Spacer()
                Text("Read-only · open in Finder to manage")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            DividerLine()
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(model.filteredProviders) { provider in
                        providerCard(provider)
                    }
                }
            }
            .frame(maxHeight: 640)
        }
        .lumoraCard()
    }

    private func providerCard(_ provider: CloudProvider) -> some View {
        let isExpanded = model.expandedProviders.contains(provider.id)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                Button {
                    model.toggle(provider)
                } label: {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 14)
                }
                .buttonStyle(.plain)

                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Palette.sky.opacity(0.12))
                    Image(systemName: "cloud.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Palette.sky)
                }
                .frame(width: 26, height: 26)

                VStack(alignment: .leading, spacing: 1) {
                    Text(provider.name)
                        .font(.callout.weight(.semibold))
                    Text(provider.accessible
                         ? "\(provider.items.count) top-level items · \(Format.abbreviatedPath(provider.rootPath))"
                         : "Not accessible")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 1) {
                    Text(Format.bytes(provider.localBytes))
                        .font(.caption.weight(.semibold).monospacedDigit())
                    Text("local · \(Format.bytes(provider.logicalBytes)) logical")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                Button {
                    NSWorkspace.shared.open(provider.url)
                } label: {
                    Image(systemName: "arrow.up.forward.app")
                        .font(.system(size: 11))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Open \(provider.name) in Finder")
            }
            .padding(10)

            if isExpanded && provider.accessible {
                DividerLine()
                if provider.items.isEmpty {
                    Text("No visible items at the top level.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(10)
                } else {
                    VStack(spacing: 0) {
                        ForEach(provider.items) { item in
                            itemRow(item)
                            DividerLine()
                        }
                    }
                    .padding(.horizontal, 10)
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Palette.fill.opacity(0.4)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.separator.opacity(0.4), lineWidth: 0.75))
    }

    private func itemRow(_ item: CloudItem) -> some View {
        HStack(spacing: 9) {
            Image(systemName: item.isDirectory ? "folder" : "doc")
                .font(.system(size: 11))
                .foregroundStyle(item.isDirectory ? Palette.accent : Palette.secondaryText)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.name)
                    .font(.callout)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    if item.isDirectory {
                        Text("\(Format.number(item.fileCount)) files")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    if let status = item.downloadStatus {
                        Text("· \(status)")
                            .font(.caption2)
                            .foregroundStyle(item.isOnlineOnly ? Palette.amber : Palette.tertiaryText)
                    }
                }
            }
            Spacer(minLength: 6)
            if item.isOnlineOnly {
                Badge(text: "Online only", tint: Palette.amber)
            }
            VStack(alignment: .trailing, spacing: 1) {
                Text(Format.bytes(item.localBytes))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                if item.isOnlineOnly {
                    Text(Format.bytes(item.logicalBytes))
                        .font(.system(size: 9).monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }
            .frame(width: 82, alignment: .trailing)
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([item.url])
            } label: {
                Image(systemName: "arrow.right.circle")
                    .font(.system(size: 11))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel("Reveal \(item.name) in Finder")
        }
        .padding(.vertical, 5)
    }

    private func icon(for root: CloudCleanerService.Root) -> String {
        if root.id == "icloud" { return "icloud" }
        return "cloud"
    }
}
