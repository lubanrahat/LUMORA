//
//  BookmarkManagerView.swift
//  LUMORA
//
//  Read browser bookmarks, preview them, and export a standard HTML file that
//  any browser can import. Browser files are never written to.
//

import SwiftUI
import AppKit
import Combine
import UniformTypeIdentifiers
import os

@MainActor
final class BookmarkManagerModel: ObservableObject {
    enum Phase: Equatable { case idle, scanning, results }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var result: BookmarkScanResult?
    @Published private(set) var snapshots: [BookmarkSnapshot] = []
    @Published var selectedSources: Set<String> = []
    @Published var focusedSourceID: String?
    @Published var search = ""
    @Published var progress = ScanProgress.phase("Ready")
    @Published var errorMessage: String?
    @Published var snapshotPendingDelete: BookmarkSnapshot?

    private var scanTask: Task<Void, Never>?

    var sources: [BookmarkSource] { result?.sources ?? [] }

    var focusedSource: BookmarkSource? {
        sources.first { $0.id == focusedSourceID } ?? sources.first { !$0.bookmarks.isEmpty }
    }

    var previewRecords: [BookmarkRecord] {
        guard let source = focusedSource else { return [] }
        let needle = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return source.bookmarks }
        return source.bookmarks.filter {
            $0.title.lowercased().contains(needle)
                || $0.url.lowercased().contains(needle)
                || $0.folder.lowercased().contains(needle)
        }
    }

    var selectedRecords: [BookmarkRecord] {
        sources.filter { selectedSources.contains($0.id) }.flatMap(\.bookmarks)
    }

    var totalBookmarks: Int { sources.reduce(0) { $0 + $1.count } }

    func scan(scanStore: ScanStore) {
        scanTask?.cancel()
        phase = .scanning
        result = nil
        errorMessage = nil
        progress = .phase("Locating bookmark files")
        let session = try? scanStore.startSession(kind: .bookmarks)
        scanTask = Task { [weak self] in
            guard let self else { return }
            do {
                let output = try await Task.detached(priority: .userInitiated) {
                    try BookmarkService.scan { [weak self] progress in
                        Task { @MainActor [weak self] in self?.progress = progress }
                    }
                }.value
                guard !Task.isCancelled else { return }
                self.result = output
                self.selectedSources = Set(output.sources.filter { !$0.bookmarks.isEmpty }.map(\.id))
                self.focusedSourceID = output.sources.first { !$0.bookmarks.isEmpty }?.id
                self.phase = .results
                self.progress = ScanProgress(
                    phase: "Found \(output.total) bookmarks",
                    itemsScanned: output.total,
                    fraction: 1
                )
                if let session {
                    try? scanStore.finishSession(
                        id: session,
                        status: .completed,
                        itemsFound: output.total,
                        bytesFound: 0
                    )
                    let records = output.sources.flatMap(\.bookmarks).prefix(300).map { bookmark in
                        ScanResultRecord(
                            id: UUID().uuidString,
                            sessionID: session,
                            category: .privacy,
                            title: bookmark.title,
                            detail: bookmark.url,
                            path: nil,
                            sizeBytes: 0,
                            risk: .low,
                            actionable: false
                        )
                    }
                    try? scanStore.addResults(Array(records), sessionID: session)
                }
            } catch is CancellationError {
                self.phase = .idle
            } catch {
                self.phase = .idle
                self.errorMessage = error.localizedDescription
                AppLog.scanner.error("Bookmark scan failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func cancel() {
        scanTask?.cancel()
        scanTask = nil
        phase = .idle
    }

    func toggleSource(_ source: BookmarkSource) {
        guard !source.bookmarks.isEmpty else { return }
        if selectedSources.contains(source.id) {
            selectedSources.remove(source.id)
        } else {
            selectedSources.insert(source.id)
        }
    }

    func loadSnapshots(store: BookmarkSnapshotStore) {
        snapshots = (try? store.all()) ?? []
    }

    func export(
        title: String,
        snapshots store: BookmarkSnapshotStore,
        history: UpdateHistoryStore,
        activity: ActivityCenter,
        appState: AppState
    ) {
        let records = selectedRecords
        guard !records.isEmpty else {
            errorMessage = "Select at least one browser with bookmarks."
            return
        }
        let panel = NSSavePanel()
        panel.title = "Export bookmarks as HTML"
        panel.nameFieldStringValue = "LUMORA-Bookmarks.html"
        panel.allowedContentTypes = [.html]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            // Keep a dated local backup before handing a copy to the user.
            _ = try BookmarkService.writeSnapshot(records: records, label: title, snapshots: store)
            try BookmarkService.html(for: records, title: title).write(to: url, atomically: true, encoding: .utf8)
            loadSnapshots(store: store)
            activity.log("bookmarks", "Exported \(records.count) bookmarks", details: Format.abbreviatedPath(url.path))
            appState.show(.success(
                "Bookmarks exported",
                message: "\(records.count) bookmarks written as standard HTML. Import that file from your browser's bookmark menu."
            ))
        } catch {
            errorMessage = "Could not export bookmarks: \(error.localizedDescription)"
        }
    }

    func snapshotBackup(
        title: String,
        store: BookmarkSnapshotStore,
        activity: ActivityCenter,
        appState: AppState
    ) {
        let records = selectedRecords
        guard !records.isEmpty else { return }
        do {
            let snapshot = try BookmarkService.writeSnapshot(records: records, label: title, snapshots: store)
            loadSnapshots(store: store)
            activity.log("bookmarks", "Backed up \(records.count) bookmarks", details: Format.abbreviatedPath(snapshot.backupPath))
            appState.show(.success("Bookmark backup saved", message: "Stored locally at \(Format.abbreviatedPath(snapshot.backupPath))"))
        } catch {
            errorMessage = "Could not write the backup: \(error.localizedDescription)"
        }
    }

    func delete(snapshot: BookmarkSnapshot, store: BookmarkSnapshotStore, activity: ActivityCenter) {
        try? FileManager.default.removeItem(at: URL(fileURLWithPath: snapshot.backupPath))
        try? store.delete(id: snapshot.id)
        loadSnapshots(store: store)
        activity.log("bookmarks", "Deleted a bookmark backup")
    }
}

struct BookmarkManagerView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var appState: AppState
    @StateObject private var model = BookmarkManagerModel()

    var body: some View {
        ModulePage {
            ModuleHeader(
                "Bookmark Manager",
                subtitle: "Move bookmarks between browsers with standard HTML exports, never by editing a live database.",
                icon: "book"
            ) {
                if model.phase == .scanning {
                    Button("Cancel") { model.cancel() }
                        .buttonStyle(SecondaryActionButtonStyle(compact: true))
                } else {
                    Button {
                        model.scan(scanStore: environment.scanStore)
                    } label: {
                        Label(model.phase == .results ? "Rescan" : "Scan", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(PrimaryActionButtonStyle(compact: true))
                }
            }

            InlineNotice(
                kind: .info,
                message: "LUMORA reads Safari's Bookmarks.plist and Chromium-family Bookmarks JSON. It never writes into a browser profile. Exports use the standard Netscape HTML format that Safari, Chrome, Edge, Brave, Arc, and Firefox import."
            )

            if let errorMessage = model.errorMessage {
                InlineNotice(kind: .warning, message: errorMessage)
            }

            if model.phase == .scanning {
                ProgressBanner(
                    message: model.progress.phase,
                    detail: model.progress.currentPath.map(Format.abbreviatedPath) ?? "Reading bookmark files",
                    fraction: model.progress.fraction,
                    onCancel: { model.cancel() }
                )
            }

            if model.phase == .idle {
                EmptyStateView(
                    icon: "book",
                    title: "Read your bookmarks",
                    message: "LUMORA finds bookmark files from installed browsers, shows a preview, and can export a backup or an import-ready HTML file.",
                    actionTitle: "Scan Bookmarks",
                    action: { model.scan(scanStore: environment.scanStore) }
                )
                .lumoraCard()
            }

            if model.phase == .results, let result = model.result {
                summary(result)
                sourcesCard(result)
                if !model.selectedRecords.isEmpty {
                    previewCard
                }
                actionsCard
                snapshotsCard
            }
        }
        .task {
            model.loadSnapshots(store: environment.bookmarkSnapshots)
            if model.phase == .idle {
                model.scan(scanStore: environment.scanStore)
            }
        }
        .confirmationDialog(
            "Delete this bookmark backup?",
            isPresented: Binding(
                get: { model.snapshotPendingDelete != nil },
                set: { if !$0 { model.snapshotPendingDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete Backup", role: .destructive) {
                if let snapshot = model.snapshotPendingDelete {
                    model.delete(snapshot: snapshot, store: environment.bookmarkSnapshots, activity: environment.activity)
                }
                model.snapshotPendingDelete = nil
            }
            Button("Cancel", role: .cancel) { model.snapshotPendingDelete = nil }
        } message: {
            Text("The local HTML backup file and its history record will be removed. Browsers are not affected.")
        }
    }

    private func summary(_ result: BookmarkScanResult) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 176), spacing: 12)], spacing: 12) {
            StatTile(
                title: "Bookmarks",
                value: Format.number(result.total),
                detail: "Across \(result.sources.filter { !$0.bookmarks.isEmpty }.count) browser profiles",
                symbol: "book",
                tint: Palette.sky
            )
            StatTile(
                title: "Selected",
                value: Format.number(model.selectedRecords.count),
                detail: "Included in the next export",
                symbol: "checkmark.circle",
                tint: Palette.mint
            )
            StatTile(
                title: "Backups",
                value: Format.number(model.snapshots.count),
                detail: "Stored in Application Support",
                symbol: "internaldrive",
                tint: Palette.violet
            )
            StatTile(
                title: "Unreadable",
                value: Format.number(result.inaccessible),
                detail: result.inaccessible == 0 ? "Every file opened" : "Often needs Full Disk Access",
                symbol: "lock.shield",
                tint: result.inaccessible == 0 ? Palette.mint : Palette.amber
            )
        }
    }

    private func sourcesCard(_ result: BookmarkScanResult) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle(title: "Sources", subtitle: "Choose which browsers to export")
            HStack(spacing: 8) {
                Button("Select All") {
                    model.selectedSources = Set(result.sources.filter { !$0.bookmarks.isEmpty }.map(\.id))
                }
                .buttonStyle(SecondaryActionButtonStyle(compact: true))
                Button("Deselect All") { model.selectedSources.removeAll() }
                    .buttonStyle(SecondaryActionButtonStyle(compact: true))
                Spacer()
                Button {
                    environment.permissions.openFullDiskAccessSettings()
                } label: {
                    Label("Full Disk Access Settings", systemImage: "lock.shield")
                }
                .buttonStyle(SecondaryActionButtonStyle(compact: true))
            }
            DividerLine()

            if result.sources.isEmpty {
                Text("No Safari or Chromium-family bookmark files were found.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 20)
            } else {
                VStack(spacing: 0) {
                    ForEach(result.sources) { source in
                        sourceRow(source)
                        DividerLine()
                    }
                }
            }
        }
        .lumoraCard()
    }

    private func sourceRow(_ source: BookmarkSource) -> some View {
        let isSelectable = !source.bookmarks.isEmpty
        let isSelected = model.selectedSources.contains(source.id)
        let isFocused = model.focusedSourceID == source.id
        return HStack(spacing: 10) {
            Button {
                model.toggleSource(source)
            } label: {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 14))
                    .foregroundStyle(isSelected ? Palette.accent : Palette.tertiaryText)
            }
            .buttonStyle(.plain)
            .disabled(!isSelectable)
            .accessibilityLabel(isSelected ? "Deselect \(source.name)" : "Select \(source.name)")

            ZStack {
                RoundedRectangle(cornerRadius: 6)
                    .fill(source.browser.accent.opacity(0.13))
                Image(systemName: source.browser.icon)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(source.browser.accent)
            }
            .frame(width: 25, height: 25)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(source.name)
                        .font(.callout.weight(.medium))
                    if source.browser == .firefox {
                        Badge(text: "Manual export", tint: Palette.amber)
                    }
                }
                Text(Format.abbreviatedPath(source.path))
                    .font(.caption2.monospaced())
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let error = source.error {
                    Text(error)
                        .font(.caption2)
                        .foregroundStyle(Palette.amber)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            Text("\(Format.number(source.count)) bookmarks")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            Button {
                model.focusedSourceID = source.id
            } label: {
                Text(isFocused ? "Previewing" : "Preview")
                    .font(.caption2.weight(.medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(isFocused ? Palette.accent : Palette.secondaryText)
            .disabled(!isSelectable)
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: source.path)])
            } label: {
                Image(systemName: "arrow.right.circle")
                    .font(.system(size: 11))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel("Reveal \(source.name) in Finder")
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .onTapGesture {
            if isSelectable { model.focusedSourceID = source.id }
        }
    }

    private var previewCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SectionTitle(
                    title: "Preview",
                    subtitle: model.focusedSource?.name ?? "Select a source"
                )
                Spacer()
                SearchField(text: $model.search, placeholder: "Filter bookmarks")
                    .frame(width: 250)
            }
            DividerLine()
            if model.previewRecords.isEmpty {
                Text("No bookmark matches this filter.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(model.previewRecords.prefix(600)) { bookmark in
                            HStack(spacing: 9) {
                                Image(systemName: "globe")
                                    .font(.system(size: 10))
                                    .foregroundStyle(Palette.sky)
                                    .frame(width: 14)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(bookmark.title)
                                        .font(.callout)
                                        .lineLimit(1)
                                    Text(bookmark.url)
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                Spacer(minLength: 6)
                                if !bookmark.folder.isEmpty {
                                    Text(bookmark.folder)
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(1)
                                        .frame(maxWidth: 180, alignment: .trailing)
                                }
                                Button {
                                    if let url = URL(string: bookmark.url) {
                                        NSWorkspace.shared.open(url)
                                    }
                                } label: {
                                    Image(systemName: "arrow.up.forward.app")
                                        .font(.system(size: 10))
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(.secondary)
                                .accessibilityLabel("Open \(bookmark.title)")
                            }
                            .padding(.vertical, 4)
                            DividerLine()
                        }
                    }
                }
                .frame(maxHeight: 360)
            }
        }
        .lumoraCard()
    }

    private var actionsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle(title: "Move bookmarks", subtitle: "\(model.selectedRecords.count) selected")
            HStack(spacing: 8) {
                Button {
                    model.export(
                        title: model.selectedSources.count == 1
                            ? (model.sources.first { model.selectedSources.contains($0.id) }?.name ?? "Bookmarks")
                            : "All Browsers",
                        snapshots: environment.bookmarkSnapshots,
                        history: environment.updateHistory,
                        activity: environment.activity,
                        appState: appState
                    )
                } label: {
                    Label("Export HTML…", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(PrimaryActionButtonStyle(compact: true))
                .disabled(model.selectedRecords.isEmpty)

                Button {
                    model.snapshotBackup(
                        title: "Bookmarks",
                        store: environment.bookmarkSnapshots,
                        activity: environment.activity,
                        appState: appState
                    )
                } label: {
                    Label("Save Local Backup", systemImage: "archivebox")
                }
                .buttonStyle(SecondaryActionButtonStyle(compact: true))
                .disabled(model.selectedRecords.isEmpty)
                Spacer()
            }
            DividerLine()
            VStack(alignment: .leading, spacing: 5) {
                Text("How to import")
                    .font(.caption.weight(.semibold))
                Text("Safari: File → Import From → Bookmarks HTML File. Chrome, Edge, Brave, and Arc: Bookmark Manager → ⋮ → Import bookmarks. Firefox: Manage Bookmarks → Import and Backup → Import Bookmarks from HTML.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .lumoraCard()
    }

    private var snapshotsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(
                title: "Local backups",
                subtitle: "HTML snapshots written by LUMORA",
                trailing: model.snapshots.isEmpty ? nil : "\(model.snapshots.count)"
            )
            if model.snapshots.isEmpty {
                Text("No bookmark backups yet. Exports and explicit backups are stored here for recovery.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(model.snapshots) { snapshot in
                    HStack(spacing: 9) {
                        Image(systemName: "doc.text")
                            .font(.system(size: 11))
                            .foregroundStyle(Palette.violet)
                            .frame(width: 18)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(snapshot.browser)
                                .font(.callout.weight(.medium))
                            Text("\(Format.number(snapshot.itemCount)) bookmarks · \(Format.relative(snapshot.createdAt))")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        Spacer()
                        Text(Format.abbreviatedPath(snapshot.backupPath))
                            .font(.caption2.monospaced())
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: snapshot.backupPath)])
                        } label: {
                            Image(systemName: "arrow.right.circle")
                                .font(.system(size: 11))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Reveal backup in Finder")
                        Button {
                            model.snapshotPendingDelete = snapshot
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 10))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.tertiary)
                        .accessibilityLabel("Delete backup")
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .lumoraCard()
    }
}
