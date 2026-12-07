//
//  TrashManagerView.swift
//  LUMORA
//
//  Inspect the Trash before it is erased. Permanent deletion only happens after
//  a second explicit confirmation; LUMORA points people to Finder for Put Back.
//

import SwiftUI
import AppKit
import Combine
import os

@MainActor
final class TrashManagerModel: ObservableObject {
    enum Phase: Equatable { case idle, scanning, results }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var items: [TrashItem] = []
    @Published var selected: Set<String> = []
    @Published var search = ""
    @Published var sortNewestFirst = false
    @Published var progress = ScanProgress.phase("Ready")
    @Published private(set) var totalBytes: Int64 = 0
    @Published private(set) var inaccessible = 0
    @Published private(set) var isDeleting = false
    @Published var confirmation: TrashConfirmation?
    @Published var lastReport: CleanupReport?

    private var scanTask: Task<Void, Never>?

    var filteredItems: [TrashItem] {
        let needle = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var result = items.filter { needle.isEmpty || $0.name.lowercased().contains(needle) }
        result.sort { lhs, rhs in
            if sortNewestFirst {
                return (lhs.modified ?? .distantPast) > (rhs.modified ?? .distantPast)
            }
            return lhs.size > rhs.size
        }
        return result
    }

    var selectedItems: [TrashItem] { items.filter { selected.contains($0.id) } }
    var selectedBytes: Int64 { selectedItems.reduce(0) { $0 + $1.size } }
    var largestItem: TrashItem? { items.max { $0.size < $1.size } }
    var oldestItem: TrashItem? {
        items.min { ($0.modified ?? .distantFuture) < ($1.modified ?? .distantFuture) }
    }

    func scan() {
        scanTask?.cancel()
        phase = .scanning
        selected = []
        lastReport = nil
        progress = .phase("Reading Trash")
        scanTask = Task { [weak self] in
            guard let self else { return }
            do {
                let snapshot = try await Task.detached(priority: .userInitiated) {
                    try TrashService.snapshot { [weak self] progress in
                        Task { @MainActor [weak self] in self?.progress = progress }
                    }
                }.value
                guard !Task.isCancelled else { return }
                self.items = snapshot.items
                self.totalBytes = snapshot.totalBytes
                self.inaccessible = snapshot.inaccessible
                self.phase = .results
                self.progress = ScanProgress(
                    phase: snapshot.items.isEmpty ? "Trash is empty" : "Trash loaded",
                    itemsScanned: snapshot.items.count,
                    bytesFound: snapshot.totalBytes,
                    fraction: 1
                )
            } catch is CancellationError {
                self.phase = .idle
            } catch {
                self.phase = .idle
                self.progress = .phase("Could not read the Trash")
                AppLog.scanner.error("Trash scan failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func cancel() {
        scanTask?.cancel()
        scanTask = nil
        phase = .idle
    }

    func toggle(_ item: TrashItem) {
        if selected.contains(item.id) { selected.remove(item.id) } else { selected.insert(item.id) }
    }

    func selectAll() { selected = Set(items.map(\.id)) }

    func requestEmpty(scanStore: ScanStore) {
        guard !items.isEmpty else { return }
        confirmation = .everything(items.count, totalBytes)
    }

    func requestDeleteSelection() {
        guard !selectedItems.isEmpty else { return }
        confirmation = .selection(selectedItems.count, selectedBytes)
    }

    func perform(_ confirmation: TrashConfirmation, scanStore: ScanStore, activity: ActivityCenter, appState: AppState) {
        let targets: [TrashItem]
        switch confirmation {
        case .everything:
            targets = items
        case .selection:
            targets = selectedItems
        }
        guard !targets.isEmpty, !isDeleting else { return }
        isDeleting = true
        let ids = Set(targets.map(\.id))
        let session = try? scanStore.startSession(kind: .trashManager, note: "Permanent deletion")

        Task {
            let report = await Task.detached(priority: .userInitiated) {
                TrashService.removePermanently(targets)
            }.value
            let failedPaths = Set(report.failures.map(\.path))
            self.items.removeAll { ids.contains($0.id) && !failedPaths.contains($0.path) }
            self.selected = self.selected.intersection(Set(self.items.map(\.id)))
            self.totalBytes = self.items.reduce(0) { $0 + $1.size }
            self.lastReport = report
            self.isDeleting = false
            self.phase = .results
            self.progress = ScanProgress(
                phase: report.removedItems > 0 ? "Erased \(report.removedItems) item\(report.removedItems == 1 ? "" : "s")" : "Nothing erased",
                itemsScanned: report.removedItems,
                bytesFound: report.freedBytes,
                fraction: 1
            )
            if let session {
                try? scanStore.finishSession(id: session, status: .completed, itemsFound: targets.count, bytesFound: report.freedBytes)
                try? scanStore.recordCleanup(
                    sessionID: session,
                    items: report.removedItems,
                    bytes: report.freedBytes,
                    status: report.succeeded ? .cleaned : .completed,
                    details: report.failures.prefix(20).map { "\($0.path): \($0.message)" }.joined(separator: "\n")
                )
            }
            if report.removedItems > 0 {
                activity.log("trash", "Permanently erased \(report.removedItems) Trash item\(report.removedItems == 1 ? "" : "s")", details: "Freed \(Format.bytes(report.freedBytes))")
                appState.show(.success("Trash erased", message: "\(Format.bytes(report.freedBytes)) freed. This cannot be undone."))
            }
            if !report.failures.isEmpty {
                appState.show(.warning("Some Trash items are locked", message: "\(report.failures.count) item\(report.failures.count == 1 ? "" : "s") could not be erased."))
            }
        }
    }
}

struct TrashManagerView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var appState: AppState
    @StateObject private var model = TrashManagerModel()

    var body: some View {
        ModulePage {
            ModuleHeader(
                "Trash Manager",
                subtitle: "Review what you threw away before freeing the space for good.",
                icon: "trash"
            ) {
                Button("Open Trash in Finder") {
                    NSWorkspace.shared.open(TrashService.trashURL)
                }
                .buttonStyle(SecondaryActionButtonStyle(compact: true))
                Button {
                    model.scan()
                } label: {
                    Label("Rescan", systemImage: "arrow.clockwise")
                }
                .buttonStyle(SecondaryActionButtonStyle(compact: true))
            }

            InlineNotice(
                kind: .warning,
                message: "Items removed here are erased permanently and cannot be recovered. To restore an item, use Put Back in Finder."
            )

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
                    icon: "trash",
                    title: "Inspect the Trash",
                    message: "LUMORA shows what is inside the Trash and how much space it holds. Nothing is erased until you confirm twice.",
                    actionTitle: "Read Trash",
                    action: { model.scan() }
                )
                .lumoraCard()
            }

            if model.phase == .results {
                summary
                if model.items.isEmpty {
                    EmptyStateView(
                        icon: "checkmark.seal",
                        title: "The Trash is empty",
                        message: "There is nothing to erase. Items you delete later will appear here."
                    )
                    .lumoraCard()
                } else {
                    resultsCard
                }
                if let report = model.lastReport, !report.failures.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        SectionTitle(title: "Locked items", subtitle: "These remain in the Trash")
                        ForEach(report.failures.prefix(6)) { failure in
                            Text("\(Format.abbreviatedPath(failure.path)) — \(failure.message)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .lumoraCard()
                }
            }
        }
        .task {
            if model.phase == .idle { model.scan() }
        }
        .confirmationDialog(
            model.confirmation?.title ?? "Erase permanently?",
            isPresented: Binding(
                get: { model.confirmation != nil },
                set: { if !$0 { model.confirmation = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Erase Permanently", role: .destructive) {
                if let confirmation = model.confirmation {
                    model.perform(confirmation, scanStore: environment.scanStore, activity: environment.activity, appState: appState)
                }
                model.confirmation = nil
            }
            Button("Cancel", role: .cancel) { model.confirmation = nil }
        } message: {
            Text("\(Format.bytes(model.confirmation?.bytes ?? 0)) will be erased. This cannot be undone and these items will not go to the Trash again.")
        }
    }

    private var summary: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 178), spacing: 12)], spacing: 12) {
            StatTile(
                title: "Trash size",
                value: Format.bytes(model.totalBytes),
                detail: "\(model.items.count) item\(model.items.count == 1 ? "" : "s")",
                symbol: "trash",
                tint: Palette.coral
            )
            StatTile(
                title: "Largest",
                value: model.largestItem.map { Format.bytes($0.size) } ?? "—",
                detail: model.largestItem?.name ?? "No items",
                symbol: "arrow.up.right",
                tint: Palette.amber
            )
            StatTile(
                title: "Oldest",
                value: model.oldestItem?.modified.map(Format.relative) ?? "—",
                detail: model.oldestItem?.name ?? "No items",
                symbol: "clock",
                tint: Palette.violet
            )
            StatTile(
                title: "Selected",
                value: Format.bytes(model.selectedBytes),
                detail: "\(model.selected.count) item\(model.selected.count == 1 ? "" : "s")",
                symbol: "checkmark.circle",
                tint: Palette.mint
            )
        }
    }

    private var resultsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle(title: "Contents", subtitle: "Sorted by \(model.sortNewestFirst ? "newest" : "largest")")
            HStack(spacing: 8) {
                SearchField(text: $model.search, placeholder: "Filter Trash")
                    .frame(maxWidth: 280)
                Toggle("Newest first", isOn: $model.sortNewestFirst)
                    .toggleStyle(.checkbox)
                    .font(.caption)
                Spacer()
                Menu {
                    Button("Select All") { model.selectAll() }
                    Button("Deselect All") { model.selected.removeAll() }
                } label: {
                    Label("Selection", systemImage: "checklist")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                Button {
                    model.requestDeleteSelection()
                } label: {
                    Label("Delete \(model.selected.count)", systemImage: "trash.slash")
                }
                .buttonStyle(SecondaryActionButtonStyle(compact: true))
                .disabled(model.selected.isEmpty || model.isDeleting)

                Button(role: .destructive) {
                    model.requestEmpty(scanStore: environment.scanStore)
                } label: {
                    if model.isDeleting {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Erasing…")
                        }
                    } else {
                        Label("Empty Trash", systemImage: "trash")
                    }
                }
                .buttonStyle(PrimaryActionButtonStyle(tint: Palette.coral, compact: true))
                .disabled(model.items.isEmpty || model.isDeleting)
            }

            DividerLine()

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(model.filteredItems) { item in
                        row(item)
                        DividerLine()
                    }
                }
            }
            .frame(maxHeight: 520)
        }
        .lumoraCard()
    }

    private func row(_ item: TrashItem) -> some View {
        let isSelected = model.selected.contains(item.id)
        return HStack(spacing: 11) {
            Button {
                model.toggle(item)
            } label: {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(isSelected ? Palette.accent : Palette.tertiaryText)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isSelected ? "Deselect \(item.name)" : "Select \(item.name)")

            Image(systemName: item.isDirectory ? "folder" : "doc")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Palette.secondaryText)
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                Text(item.modified.map(Format.date) ?? "Unknown deletion date")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 8)
            Text(Format.bytes(item.size))
                .font(.caption.weight(.medium).monospacedDigit())
                .frame(width: 82, alignment: .trailing)
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([item.url])
            } label: {
                Image(systemName: "arrow.right.circle")
                    .font(.system(size: 12))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Reveal in Finder. Use Put Back to restore.")
            .accessibilityLabel("Reveal \(item.name) in Finder")
        }
        .padding(.vertical, 7)
        .contentShape(Rectangle())
        .contextMenu {
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
            Button("Select") { model.selected.insert(item.id) }
            Button("Deselect") { model.selected.remove(item.id) }
        }
    }
}
