//
//  LUMORACommands.swift
//  LUMORA
//
//  Native menu bar commands and keyboard shortcuts.
//

import SwiftUI

struct LUMORACommands: Commands {
    let appState: AppState

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("Open Dashboard") {
                appState.navigate(to: .dashboard)
            }
            .keyboardShortcut("0", modifiers: .command)

            Button("Search LUMORA…") {
                appState.openCommandPalette()
            }
            .keyboardShortcut("k", modifiers: .command)
        }

        CommandMenu("Navigate") {
            Button("Smart Scan") { appState.navigate(to: .smartScan) }
                .keyboardShortcut("r", modifiers: .command)
            Divider()
            Button("Dashboard") { appState.navigate(to: .dashboard) }
            Button("Clean Clutter") { appState.navigate(to: .cleanClutter) }
            Button("Browser Cleaner") { appState.navigate(to: .browserCleaner) }
            Button("Trash Manager") { appState.navigate(to: .trashManager) }
            Button("Duplicate Finder") { appState.navigate(to: .duplicateFinder) }
            Button("Large Files") { appState.navigate(to: .largeFiles) }
            Button("Disk Analyzer") { appState.navigate(to: .diskAnalyzer) }
            Button("Analyze Photos") { appState.navigate(to: .photoAnalyzer) }
            Button("App Uninstaller") { appState.navigate(to: .appUninstaller) }
            Button("Startup Manager") { appState.navigate(to: .startupManager) }
            Button("Performance Monitor") { appState.navigate(to: .performanceMonitor) }
            Button("Automation") { appState.navigate(to: .automation) }
            Button("Scan History") { appState.navigate(to: .scanHistory) }
            Button("Settings") { appState.navigate(to: .settings) }
        }

        SidebarCommands()
    }
}
