//
//  AppState.swift
//  LUMORA
//
//  UI-only state: navigation, sidebar search, command palette, and transient
//  toasts. No business logic lives here.
//

import SwiftUI
import Combine

@MainActor
final class AppState: ObservableObject {
    @Published var selection: SidebarModule? = .dashboard
    @Published var sidebarSearch = ""
    @Published var isCommandPalettePresented = false
    @Published private(set) var toasts: [Toast] = []

    private var dismissTasks: [UUID: Task<Void, Never>] = [:]

    func navigate(to module: SidebarModule) {
        selection = module
    }

    func show(_ toast: Toast) {
        toasts.append(toast)
        let id = toast.id
        dismissTasks[id] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_200_000_000)
            guard !Task.isCancelled else { return }
            self?.dismiss(id)
        }
        if toasts.count > 3 {
            let overflow = toasts.prefix(toasts.count - 3)
            for toast in overflow { dismiss(toast.id) }
        }
    }

    func dismiss(_ id: UUID) {
        toasts.removeAll { $0.id == id }
        dismissTasks[id]?.cancel()
        dismissTasks[id] = nil
    }

    func openCommandPalette() {
        isCommandPalettePresented = true
    }

    func filteredModules(matching query: String) -> [SidebarModule] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return SidebarModule.sidebarOrder }
        let needle = trimmed.lowercased()
        return SidebarModule.sidebarOrder.filter { module in
            module.searchKeywords.contains { $0.lowercased().contains(needle) }
        }
    }
}
