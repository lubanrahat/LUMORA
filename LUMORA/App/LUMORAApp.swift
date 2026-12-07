//
//  LUMORAApp.swift
//  LUMORA
//
//  Free forever. No account, subscription, ads, analytics, or telemetry.
//

import SwiftUI

@main
struct LUMORAApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var environment = AppEnvironment()
    @StateObject private var appState = AppState()

    var body: some Scene {
        WindowGroup("LUMORA") {
            ThemeHost(settings: environment.settings) {
                RootView()
                    .environmentObject(appState)
                    .environmentObject(environment)
            }
        }
        .defaultSize(width: 1180, height: 780)
        .windowToolbarStyle(.unified)
        .commands {
            LUMORACommands(appState: appState)
        }

        Settings {
            ThemeHost(settings: environment.settings) {
                SettingsView()
                    .environmentObject(appState)
                    .environmentObject(environment)
                    .frame(minWidth: 720, minHeight: 640)
            }
        }
    }
}

private struct ThemeHost<Content: View>: View {
    @ObservedObject var settings: SettingsStore
    @ViewBuilder let content: Content

    var body: some View {
        content
            .preferredColorScheme(settings.appearance.colorScheme)
            .tint(Palette.accent)
    }
}
