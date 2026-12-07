//
//  AutomationView.swift
//  LUMORA
//
//  Scheduled maintenance that runs while LUMORA is open. Every action is real:
//  junk cleaning uses the same scanner and deletion path as the manual modules,
//  and destructive jobs always require a manual confirmation.
//

import SwiftUI
import AppKit
import Combine

struct AutomationView: View {
    @EnvironmentObject private var environment: AppEnvironment

    var body: some View {
        AutomationContent(service: environment.automation)
    }
}

private struct AutomationContent: View {
    @ObservedObject var service: AutomationService
    @EnvironmentObject private var appState: AppState

    @State private var editor: AutomationDraft?
    @State private var pendingRun: AutomationSchedule?
    @State private var pendingDelete: AutomationSchedule?

    private var enabledCount: Int { service.schedules.filter(\.enabled).count }
    private var nextRun: Date? {
        service.schedules
            .filter(\.enabled)
            .compactMap(\.nextRun)
            .min()
    }
    private var lastRun: Date? {
        service.schedules.compactMap(\.lastRun).max()
    }

    var body: some View {
        ModulePage {
            ModuleHeader(
                "Automation",
                subtitle: "Recurring maintenance that runs only while LUMORA is open.",
                icon: "clock.arrow.circlepath"
            ) {
                Button {
                    editor = AutomationDraft.new()
                } label: {
                    Label("New Automation", systemImage: "plus")
                }
                .buttonStyle(PrimaryActionButtonStyle(compact: true))
            }

            InlineNotice(
                kind: .info,
                message: "Schedules are stored locally and checked every 30 seconds while LUMORA is running. There is no hidden background helper. Jobs that permanently delete data never run unattended; they wait for a manual confirmation."
            )

            if let errorMessage = service.errorMessage {
                InlineNotice(kind: .error, message: errorMessage)
            }

            summary
            listCard
            howItWorks
        }
        .sheet(item: $editor) { draft in
            AutomationEditor(draft: draft) { schedule in
                service.save(schedule)
                appState.show(.success("Automation saved", message: schedule.name))
            }
        }
        .confirmationDialog(
            "Run \(pendingRun?.name ?? "this automation") now?",
            isPresented: Binding(
                get: { pendingRun != nil },
                set: { if !$0 { pendingRun = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Empty Trash Now", role: .destructive) {
                if let schedule = pendingRun {
                    Task { await service.run(schedule, trigger: .manual, allowDestructive: true) }
                }
                pendingRun = nil
            }
            Button("Cancel", role: .cancel) { pendingRun = nil }
        } message: {
            Text("This automation permanently deletes everything currently in the Trash. That cannot be undone.")
        }
        .confirmationDialog(
            "Delete this automation?",
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                if let schedule = pendingDelete { service.delete(schedule) }
                pendingDelete = nil
            }
            Button("Cancel", role: .cancel) { pendingDelete = nil }
        } message: {
            Text("Only the schedule is removed. Files already cleaned stay cleaned, and past scan history is kept.")
        }
    }

    // MARK: - Summary

    private var summary: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 176), spacing: 12)], spacing: 12) {
            StatTile(
                title: "Automations",
                value: Format.number(service.schedules.count),
                detail: "\(enabledCount) enabled",
                symbol: "clock.arrow.circlepath",
                tint: Palette.sky
            )
            StatTile(
                title: "Next run",
                value: nextRun.map { Format.relative($0) } ?? "Not scheduled",
                detail: nextRun.map { Format.date($0) } ?? "Enable an automation to begin",
                symbol: "calendar.badge.clock",
                tint: Palette.violet
            )
            StatTile(
                title: "Last run",
                value: lastRun.map { Format.relative($0) } ?? "Never",
                detail: lastRun.map { Format.date($0) } ?? "No automation has run yet",
                symbol: "clock",
                tint: Palette.mint
            )
            StatTile(
                title: "This session",
                value: Format.number(service.lastResults.count),
                detail: "Automations with a result",
                symbol: "checklist",
                tint: Palette.cyan
            )
        }
    }

    // MARK: - List

    private var listCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle(
                title: "Schedules",
                subtitle: service.schedules.isEmpty ? "No automations yet" : "\(service.schedules.count) configured"
            )
            DividerLine()

            if service.schedules.isEmpty {
                EmptyStateView(
                    icon: "clock.arrow.circlepath",
                    title: "Automate routine maintenance",
                    message: "Create a schedule for junk cleanup, browser caches, storage reports, health checks, or duplicate scans. LUMORA performs the same real work as the manual modules.",
                    actionTitle: "Create Automation",
                    action: { editor = AutomationDraft.new() }
                )
            } else {
                VStack(spacing: 0) {
                    ForEach(service.schedules) { schedule in
                        row(schedule)
                        DividerLine()
                    }
                }
            }
        }
        .lumoraCard()
    }

    private func row(_ schedule: AutomationSchedule) -> some View {
        let result = service.lastResults[schedule.id]
        let isRunning = service.runningScheduleID == schedule.id
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 11) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill((schedule.kind.isDestructive ? Palette.coral : Palette.accent).opacity(0.13))
                    Image(systemName: schedule.kind.icon)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(schedule.kind.isDestructive ? Palette.coral : Palette.accent)
                }
                .frame(width: 30, height: 30)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(schedule.name)
                            .font(.callout.weight(.semibold))
                            .lineLimit(1)
                        if schedule.kind.isDestructive {
                            Badge(text: "Destructive", tint: Palette.coral)
                        }
                        if isRunning {
                            HStack(spacing: 4) {
                                ProgressView().controlSize(.small)
                                Text("Running").font(.caption2)
                            }
                        }
                    }
                    HStack(spacing: 5) {
                        Text(schedule.kind.title)
                            .font(.caption)
                        Text("·")
                            .foregroundStyle(.tertiary)
                        Text(schedule.cadenceDescription)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer(minLength: 8)

                VStack(alignment: .trailing, spacing: 1) {
                    Text(schedule.enabled
                         ? (schedule.nextRun.map { "Next \(Format.relative($0))" } ?? "Not scheduled")
                         : "Disabled")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(schedule.enabled ? Palette.secondaryText : Palette.tertiaryText)
                    if let lastRun = schedule.lastRun {
                        Text("Last \(Format.relative(lastRun))")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }

                Toggle("", isOn: Binding(
                    get: { schedule.enabled },
                    set: { service.setEnabled(schedule, enabled: $0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .help(schedule.enabled ? "Disable this automation" : "Enable this automation")

                Menu {
                    Button {
                        runNow(schedule)
                    } label: {
                        Label("Run Now", systemImage: "play.fill")
                    }
                    .disabled(isRunning)
                    Button {
                        editor = AutomationDraft(schedule: schedule)
                    } label: {
                        Label("Edit…", systemImage: "pencil")
                    }
                    Divider()
                    Button(role: .destructive) {
                        pendingDelete = schedule
                    } label: {
                        Label("Delete…", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 13))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Automation actions")
            }

            if let result {
                HStack(spacing: 5) {
                    Image(systemName: result.succeeded ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(result.succeeded ? Palette.mint : Palette.amber)
                    Text(result.message)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    if result.items > 0 {
                        Text("· \(Format.number(result.items)) items")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    if result.bytes > 0 {
                        Text("· \(Format.bytes(result.bytes))")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    Text("· \(Format.relative(result.date))")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    Spacer()
                }
                .padding(.leading, 41)
                .help(result.details)
            }
        }
        .padding(.vertical, 7)
    }

    private func runNow(_ schedule: AutomationSchedule) {
        if schedule.kind.isDestructive {
            pendingRun = schedule
        } else {
            Task { await service.run(schedule, trigger: .manual) }
        }
    }

    // MARK: - Explainer

    private var howItWorks: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("How scheduling works", systemImage: "info.circle")
                .font(.callout.weight(.semibold))
            Text("LUMORA checks due schedules while it is running and catches up on the next launch. It does not install a launch daemon or run privileged helpers, so nothing happens when LUMORA is closed. Cleaning actions use the same safety checks and Trash-first behavior as the manual modules.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("Destructive schedules such as Empty Trash are skipped automatically and wait for you to run them from this screen.")
                .font(.caption)
                .foregroundStyle(Palette.amber)
                .fixedSize(horizontal: false, vertical: true)
        }
        .lumoraCard()
    }
}

// MARK: - Draft

struct AutomationDraft: Identifiable {
    var id: String
    var name: String
    var kind: AutomationKind
    var cadence: AutomationCadence
    var hour: Int
    var minute: Int
    var weekday: Int
    var dayOfMonth: Int
    var intervalHours: Int
    var enabled: Bool
    var createdAt: Date
    var lastRun: Date?
    var isNew: Bool

    static func new() -> AutomationDraft {
        AutomationDraft(
            id: UUID().uuidString,
            name: "",
            kind: .junkClean,
            cadence: .weekly,
            hour: 3,
            minute: 0,
            weekday: 2,
            dayOfMonth: 1,
            intervalHours: 6,
            enabled: true,
            createdAt: Date(),
            lastRun: nil,
            isNew: true
        )
    }

    init(schedule: AutomationSchedule) {
        self.id = schedule.id
        self.name = schedule.name
        self.kind = schedule.kind
        self.cadence = schedule.cadence
        self.hour = schedule.hour
        self.minute = schedule.minute
        self.weekday = schedule.weekday ?? 2
        self.dayOfMonth = schedule.dayOfMonth ?? 1
        self.intervalHours = max(1, (schedule.intervalMinutes ?? 360) / 60)
        self.enabled = schedule.enabled
        self.createdAt = schedule.createdAt
        self.lastRun = schedule.lastRun
        self.isNew = false
    }

    private init(
        id: String,
        name: String,
        kind: AutomationKind,
        cadence: AutomationCadence,
        hour: Int,
        minute: Int,
        weekday: Int,
        dayOfMonth: Int,
        intervalHours: Int,
        enabled: Bool,
        createdAt: Date,
        lastRun: Date?,
        isNew: Bool
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.cadence = cadence
        self.hour = hour
        self.minute = minute
        self.weekday = weekday
        self.dayOfMonth = dayOfMonth
        self.intervalHours = intervalHours
        self.enabled = enabled
        self.createdAt = createdAt
        self.lastRun = lastRun
        self.isNew = isNew
    }

    var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var schedule: AutomationSchedule {
        AutomationSchedule(
            id: id,
            name: trimmedName,
            kind: kind,
            cadence: cadence,
            hour: hour,
            minute: minute,
            weekday: cadence == .weekly ? weekday : nil,
            dayOfMonth: cadence == .monthly ? dayOfMonth : nil,
            intervalMinutes: cadence == .interval ? max(1, intervalHours) * 60 : nil,
            enabled: enabled,
            destructive: kind.isDestructive,
            lastRun: lastRun,
            nextRun: nil,
            createdAt: createdAt
        )
    }
}

// MARK: - Editor

private struct AutomationEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: AutomationDraft
    private let onSave: (AutomationSchedule) -> Void

    init(draft: AutomationDraft, onSave: @escaping (AutomationSchedule) -> Void) {
        _draft = State(initialValue: draft)
        self.onSave = onSave
    }

    private var timeBinding: Binding<Date> {
        Binding(
            get: {
                var components = DateComponents()
                components.hour = draft.hour
                components.minute = draft.minute
                return Calendar.current.date(from: components) ?? Date()
            },
            set: { newValue in
                let components = Calendar.current.dateComponents([.hour, .minute], from: newValue)
                draft.hour = components.hour ?? 3
                draft.minute = components.minute ?? 0
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(draft.isNew ? "New Automation" : "Edit Automation")
                        .font(.title3.weight(.semibold))
                    Text("Runs locally while LUMORA is open")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(18)

            DividerLine()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    field("Name") {
                        TextField("Weekly cleanup", text: $draft.name)
                            .textFieldStyle(.roundedBorder)
                    }

                    field("Action") {
                        Picker("Action", selection: $draft.kind) {
                            ForEach(AutomationKind.allCases) { kind in
                                Label(kind.title, systemImage: kind.icon).tag(kind)
                            }
                        }
                        .labelsHidden()
                        Text(draft.kind.detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if draft.kind.isDestructive {
                        InlineNotice(
                            kind: .warning,
                            message: "Emptying the Trash permanently deletes its contents. LUMORA will never run this schedule automatically; it will wait for you to confirm each run."
                        )
                    }

                    field("Schedule") {
                        Picker("Cadence", selection: $draft.cadence) {
                            ForEach(AutomationCadence.allCases) { cadence in
                                Text(cadence.title).tag(cadence)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    }

                    switch draft.cadence {
                    case .daily, .weekly, .monthly:
                        field("Time") {
                            DatePicker("Time", selection: timeBinding, displayedComponents: .hourAndMinute)
                                .labelsHidden()
                        }
                    case .interval:
                        field("Interval") {
                            HStack(spacing: 8) {
                                Stepper(value: $draft.intervalHours, in: 1...24) {
                                    Text("Every \(draft.intervalHours) hour\(draft.intervalHours == 1 ? "" : "s")")
                                }
                                Spacer()
                            }
                        }
                    }

                    if draft.cadence == .weekly {
                        field("Day") {
                            Picker("Weekday", selection: $draft.weekday) {
                                ForEach(1...7, id: \.self) { day in
                                    Text(Calendar.current.weekdaySymbols[day - 1]).tag(day)
                                }
                            }
                            .labelsHidden()
                        }
                    }

                    if draft.cadence == .monthly {
                        field("Day of month") {
                            Stepper(value: $draft.dayOfMonth, in: 1...31) {
                                Text("Day \(draft.dayOfMonth)")
                            }
                            Text("Months without this day are skipped.")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }

                    Toggle("Enable this automation", isOn: $draft.enabled)
                        .toggleStyle(.switch)
                }
                .padding(18)
            }

            DividerLine()

            HStack {
                Text(draft.kind.isDestructive ? "Manual confirmation required" : draft.schedule.cadenceDescription)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(SecondaryActionButtonStyle(compact: true))
                Button(draft.isNew ? "Create" : "Save") {
                    onSave(draft.schedule)
                    dismiss()
                }
                .buttonStyle(PrimaryActionButtonStyle(compact: true))
                .keyboardShortcut(.defaultAction)
                .disabled(draft.trimmedName.isEmpty)
            }
            .padding(18)
        }
        .frame(width: 540, height: 620)
        .background(Palette.window)
    }

    @ViewBuilder
    private func field<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            content()
        }
    }
}
