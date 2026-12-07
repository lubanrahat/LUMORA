//
//  ScanHistoryView.swift
//  LUMORA
//
//  A local audit trail of every scan and cleanup. Records can be exported or
//  deleted; deleting history never touches the files the scan found.
//

import SwiftUI
import AppKit
import Combine
import UniformTypeIdentifiers
import os

@MainActor
final class ScanHistoryModel: ObservableObject {
    enum Tab: String, CaseIterable, Identifiable {
        case scans, activity
        var id: String { rawValue }
        var title: String { self == .scans ? "Scans" : "Activity" }
    }

    @Published var tab: Tab = .scans
    @Published private(set) var sessions: [ScanSessionRecord] = []
    @Published private(set) var isLoading = false
    @Published var search = ""
    @Published var kindFilter: ScanKind?
    @Published var expanded: Set<String> = []
    @Published private(set) var results: [String: [ScanResultRecord]] = [:]
    @Published var showClearConfirmation = false
    @Published var sessionPendingDelete: ScanSessionRecord?
    @Published var exportError: String?

    private var loaded = false

    var filteredSessions: [ScanSessionRecord] {
        let needle = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return sessions.filter { session in
            if let kindFilter, session.kind != kindFilter { return false }
            if needle.isEmpty { return true }
            return session.title.lowercased().contains(needle)
                || (session.note?.lowercased().contains(needle) ?? false)
                || session.status.rawValue.contains(needle)
        }
    }

    var totalBytesFound: Int64 { sessions.reduce(0) { $0 + $1.bytesFound } }
    var totalBytesCleaned: Int64 { sessions.reduce(0) { $0 + $1.bytesCleaned } }
    var completedCount: Int { sessions.filter { $0.status == .completed || $0.status == .cleaned }.count }
    var lastSession: ScanSessionRecord? { sessions.first }

    func load(store: ScanStore, force: Bool = false) {
        guard !loaded || force else { return }
        loaded = true
        isLoading = true
        do {
            sessions = try store.sessions(limit: 500)
            isLoading = false
        } catch {
            isLoading = false
            exportError = "Could not read scan history: \(error.localizedDescription)"
            AppLog.database.error("Scan history load failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func toggle(_ session: ScanSessionRecord, store: ScanStore) {
        if expanded.contains(session.id) {
            expanded.remove(session.id)
            return
        }
        expanded.insert(session.id)
        guard results[session.id] == nil else { return }
        let id = session.id
        Task {
            let records = await Task.detached(priority: .utility) {
                (try? store.results(sessionID: id)) ?? []
            }.value
            self.results[id] = records
        }
    }

    func delete(_ session: ScanSessionRecord, store: ScanStore, activity: ActivityCenter) {
        do {
            try store.deleteSession(id: session.id)
            sessions.removeAll { $0.id == session.id }
            results[session.id] = nil
            expanded.remove(session.id)
            activity.refresh()
        } catch {
            exportError = "Could not delete this record: \(error.localizedDescription)"
        }
    }

    func clearAll(store: ScanStore, activity: ActivityCenter, everything: Bool, repository: ActivityRepository?) {
        do {
            try store.clearSessions()
            sessions = []
            results = [:]
            expanded = []
            if everything {
                try? repository?.clear()
                activity.refresh()
            }
        } catch {
            exportError = "Could not clear history: \(error.localizedDescription)"
        }
    }

    func results(for session: ScanSessionRecord) -> [ScanResultRecord] {
        results[session.id] ?? []
    }

    func export(store: ScanStore) {
        let panel = NSSavePanel()
        panel.title = "Export scan history"
        panel.nameFieldStringValue = "LUMORA-Scan-History.csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        var lines = ["date,kind,status,items_found,bytes_found,items_cleaned,bytes_cleaned,note"]
        let formatter = ISO8601DateFormatter()
        for session in sessions {
            let fields = [
                formatter.string(from: session.startedAt),
                session.title,
                session.status.rawValue,
                String(session.itemsFound),
                String(session.bytesFound),
                String(session.itemsCleaned),
                String(session.bytesCleaned),
                session.note ?? ""
            ]
            lines.append(fields.map(csvField).joined(separator: ","))
        }
        do {
            try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        } catch {
            exportError = "Could not export history: \(error.localizedDescription)"
        }
    }

    private func csvField(_ value: String) -> String {
        if value.contains(",") || value.contains("\"") || value.contains("\n") {
            return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return value
    }
}

struct ScanHistoryView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var appState: AppState
    @StateObject private var model = ScanHistoryModel()

    var body: some View {
        ModulePage {
            ModuleHeader(
                "Scan History",
                subtitle: "Every scan and cleanup LUMORA performed on this Mac, stored locally.",
                icon: "clock"
            ) {
                Button("Export CSV") {
                    model.load(store: environment.scanStore)
                    model.export(store: environment.scanStore)
                }
                .buttonStyle(SecondaryActionButtonStyle(compact: true))
                Menu {
                    Button("Clear Scan History…", role: .destructive) {
                        model.showClearConfirmation = true
                    }
                } label: {
                    Label("History", systemImage: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }

            InlineNotice(
                kind: .info,
                message: "This history is a local SQLite record. It never leaves the Mac, and deleting it does not remove any file a scan found. Activity is not analytics or telemetry."
            )

            if let exportError = model.exportError {
                InlineNotice(kind: .error, message: exportError)
            }

            summary
            if model.isLoading {
                ProgressBanner(message: "Reading scan history")
            } else {
                historyCard
            }
        }
        .task {
            model.load(store: environment.scanStore)
        }
        .onReceive(environment.activity.$recent) { _ in
            model.load(store: environment.scanStore, force: true)
        }
        .confirmationDialog(
            "Clear all scan history?",
            isPresented: $model.showClearConfirmation,
            titleVisibility: .visible
        ) {
            Button("Clear Scans and Activity", role: .destructive) {
                model.clearAll(
                    store: environment.scanStore,
                    activity: environment.activity,
                    everything: true,
                    repository: ActivityRepository(database: environment.database)
                )
                appState.show(.info("History cleared", message: "Scan records and the local activity log were removed."))
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This deletes LUMORA's own records only. No files, apps, caches, or Trash contents are touched.")
        }
    }

    private var summary: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 172), spacing: 12)], spacing: 12) {
            StatTile(
                title: "Sessions",
                value: Format.number(model.sessions.count),
                detail: "\(model.completedCount) completed or cleaned",
                symbol: "clock.arrow.circlepath",
                tint: Palette.sky
            )
            StatTile(
                title: "Found",
                value: Format.bytes(model.totalBytesFound),
                detail: "Across every recorded scan",
                symbol: "magnifyingglass",
                tint: Palette.violet
            )
            StatTile(
                title: "Cleaned",
                value: Format.bytes(model.totalBytesCleaned),
                detail: "Moved to the Trash or erased",
                symbol: "trash",
                tint: Palette.mint
            )
            StatTile(
                title: "Last scan",
                value: model.lastSession.map { Format.relative($0.startedAt) } ?? "Never",
                detail: model.lastSession?.title ?? "Run a scan to begin",
                symbol: "calendar",
                tint: Palette.cyan
            )
        }
    }

    private var historyCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker("View", selection: $model.tab) {
                    ForEach(ScanHistoryModel.Tab.allCases) { tab in
                        Text(tab.title).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 240)
                Spacer()
                if model.tab == .scans {
                    SearchField(text: $model.search, placeholder: "Filter history")
                        .frame(width: 240)
                    Picker("Kind", selection: $model.kindFilter) {
                        Text("All scans").tag(ScanKind?.none)
                        ForEach(ScanKind.allCases, id: \.self) { kind in
                            Text(kind.title).tag(Optional(kind))
                        }
                    }
                    .labelsHidden()
                    .frame(width: 190)
                }
            }
            DividerLine()
            switch model.tab {
            case .scans:
                scansContent
            case .activity:
                activityContent
            }
        }
        .lumoraCard()
    }

    @ViewBuilder
    private var scansContent: some View {
        if model.sessions.isEmpty {
            EmptyStateView(
                icon: "clock",
                title: "No scans yet",
                message: "Run a scan or a cleanup and the session will appear here with real counts and sizes."
            )
        } else if model.filteredSessions.isEmpty {
            Text("No scan matches this filter.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(model.filteredSessions) { session in
                        sessionRow(session)
                        DividerLine()
                    }
                }
            }
            .frame(maxHeight: 600)
        }
    }

    private func sessionRow(_ session: ScanSessionRecord) -> some View {
        let isExpanded = model.expanded.contains(session.id)
        let records = model.results(for: session)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Button {
                    model.toggle(session, store: environment.scanStore)
                } label: {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 14)
                }
                .buttonStyle(.plain)
                .disabled(session.itemsFound == 0)

                ZStack {
                    Circle()
                        .fill(statusTint(session.status).opacity(0.14))
                    Image(systemName: session.kind?.iconForHistory ?? "clock")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(statusTint(session.status))
                }
                .frame(width: 24, height: 24)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(session.title)
                            .font(.callout.weight(.medium))
                        Badge(text: session.status.rawValue.capitalized, tint: statusTint(session.status))
                    }
                    HStack(spacing: 5) {
                        Text(Format.date(session.startedAt))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                        if let duration = session.finishedAt.map({ $0.timeIntervalSince(session.startedAt) }) {
                            Text("· \(Format.duration(duration))")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        if let note = session.note, !note.isEmpty {
                            Text("· \(note)")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                    }
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 1) {
                    Text(Format.bytes(session.bytesFound))
                        .font(.caption.weight(.semibold).monospacedDigit())
                    Text("\(Format.number(session.itemsFound)) items")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                .frame(width: 100, alignment: .trailing)
                if session.bytesCleaned > 0 {
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(Format.bytes(session.bytesCleaned))
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(Palette.mint)
                        Text("\(Format.number(session.itemsCleaned)) cleaned")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    .frame(width: 100, alignment: .trailing)
                } else {
                    Text("—")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .frame(width: 100, alignment: .trailing)
                }
                Button {
                    model.sessionPendingDelete = session
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.tertiary)
                .help("Delete this history record")
                .accessibilityLabel("Delete \(session.title) from history")
            }
            .padding(.vertical, 7)
            .contentShape(Rectangle())

            if isExpanded {
                if records.isEmpty {
                    Text("No individual findings were stored for this session.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.leading, 54)
                        .padding(.vertical, 8)
                } else {
                    VStack(spacing: 0) {
                        ForEach(records.prefix(60)) { record in
                            HStack(spacing: 8) {
                                Image(systemName: record.category.icon)
                                    .font(.system(size: 9))
                                    .foregroundStyle(record.category.tint)
                                    .frame(width: 14)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(record.title)
                                        .font(.caption)
                                        .lineLimit(1)
                                    if !record.detail.isEmpty {
                                        Text(record.detail)
                                            .font(.caption2)
                                            .foregroundStyle(.tertiary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                }
                                Spacer(minLength: 6)
                                RiskBadge(risk: record.risk)
                                Text(Format.bytes(record.sizeBytes))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .frame(width: 72, alignment: .trailing)
                            }
                            .padding(.vertical, 4)
                        }
                        if records.count > 60 {
                            Text("+ \(records.count - 60) more findings stored")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .padding(.vertical, 4)
                        }
                    }
                    .padding(.leading, 54)
                    .padding(.trailing, 8)
                    .padding(.bottom, 8)
                }
            }
        }
        .confirmationDialog(
            "Delete this history record?",
            isPresented: Binding(
                get: { model.sessionPendingDelete?.id == session.id },
                set: { if !$0 && model.sessionPendingDelete?.id == session.id { model.sessionPendingDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete Record", role: .destructive) {
                model.delete(session, store: environment.scanStore, activity: environment.activity)
                model.sessionPendingDelete = nil
            }
            Button("Cancel", role: .cancel) { model.sessionPendingDelete = nil }
        } message: {
            Text("Only LUMORA's local record is deleted. Files found by this scan are unaffected.")
        }
    }

    private var activityContent: some View {
        let records = environment.activity.recent
        return Group {
            if records.isEmpty {
                EmptyStateView(
                    icon: "list.bullet",
                    title: "No activity yet",
                    message: "Cleanups, scans, installs, and automation runs are written here for your own review."
                )
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(records) { record in
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: activityIcon(record.category))
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(Palette.accent)
                                    .frame(width: 18)
                                    .padding(.top, 2)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(record.message)
                                        .font(.callout.weight(.medium))
                                    if let details = record.details, !details.isEmpty {
                                        Text(details)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer(minLength: 8)
                                Text(Format.relative(record.date))
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.vertical, 6)
                            DividerLine()
                        }
                    }
                }
                .frame(maxHeight: 560)
            }
        }
    }

    private func statusTint(_ status: ScanStatus) -> Color {
        switch status {
        case .running: return Palette.sky
        case .completed: return Palette.mint
        case .cancelled: return Palette.secondaryText
        case .failed: return Palette.coral
        case .cleaned: return Palette.violet
        }
    }

    private func activityIcon(_ category: String) -> String {
        switch category {
        case "cleanup": return "trash"
        case "privacy": return "hand.raised"
        case "apps": return "xmark.app"
        case "updates": return "arrow.triangle.2.circlepath"
        case "automation": return "clock.arrow.circlepath"
        case "performance": return "waveform.path.ecg"
        default: return "sparkles"
        }
    }
}

private extension ScanKind {
    var iconForHistory: String {
        switch self {
        case .smartQuick, .smartDeep, .smartCustom: return "sparkles"
        case .cleanClutter: return "sparkle.magnifyingglass"
        case .browserCleaner: return "safari"
        case .duplicateFinder: return "doc.on.doc"
        case .largeFiles: return "doc"
        case .diskAnalyzer: return "chart.bar.doc.horizontal"
        case .photos: return "photo.on.rectangle"
        case .appUninstaller: return "xmark.app"
        case .startupManager: return "power"
        case .trashManager: return "trash"
        case .bookmarks: return "book"
        case .softwareUpdates: return "arrow.triangle.2.circlepath"
        case .cloudCleaner: return "cloud"
        case .automation: return "clock.arrow.circlepath"
        }
    }
}
