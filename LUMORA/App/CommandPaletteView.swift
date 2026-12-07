//
//  CommandPaletteView.swift
//  LUMORA
//
//  Global search across every module. A native sheet with keyboard focus, arrow
//  selection in the list, and Enter to open.
//

import SwiftUI

struct CommandPaletteView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var selected: SidebarModule?
    @FocusState private var searchFocused: Bool

    private var allModules: [SidebarModule] {
        SidebarModule.sidebarOrder + [.settings]
    }

    private var results: [SidebarModule] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return allModules }
        let needle = trimmed.lowercased()
        return allModules.filter { module in
            module.searchKeywords.contains { $0.lowercased().contains(needle) }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.secondary)
                TextField("Search modules and actions", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 16))
                    .focused($searchFocused)
                    .onSubmit { open(selected ?? results.first) }
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
                Text("⌘K")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 4).fill(Palette.fill))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)

            DividerLine()

            if results.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 24, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text("No matches")
                        .font(.callout.weight(.medium))
                    Text("Try “browser”, “photos”, “startup”, or “storage”.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(selection: $selected) {
                    ForEach(results) { module in
                        row(for: module)
                            .tag(module)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .onAppear { selected = results.first }
                .onChange(of: query) { _ in selected = results.first }
            }

            DividerLine()
            HStack {
                Text("↑ ↓ to select · Return to open · Esc to close")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Spacer()
                Text("\(results.count) module\(results.count == 1 ? "" : "s")")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
        }
        .frame(width: 570, height: 450)
        .background(.regularMaterial)
        .onAppear { searchFocused = true }
        .onExitCommand { dismiss() }
    }

    private func row(for module: SidebarModule) -> some View {
        Button {
            open(module)
        } label: {
            HStack(spacing: 11) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Palette.accent.opacity(0.12))
                    Image(systemName: module.icon)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Palette.accent)
                }
                .frame(width: 28, height: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(module.title)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.primary)
                    Text(module.subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Text(module.group.title)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func open(_ module: SidebarModule?) {
        guard let module else { return }
        appState.navigate(to: module)
        dismiss()
    }
}
