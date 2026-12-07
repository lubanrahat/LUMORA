//
//  StartupService.swift
//  LUMORA
//
//  Reads launchd agents and daemons that are actually installed, plus their
//  loaded and disabled state from launchctl. Toggling is limited to the current
//  user's domain; system-level jobs are shown read-only.
//

import Foundation
import AppKit

enum LaunchScope: String, CaseIterable, Identifiable, Sendable {
    case userAgent
    case globalAgent
    case globalDaemon

    var id: String { rawValue }

    var title: String {
        switch self {
        case .userAgent: return "User agents"
        case .globalAgent: return "All users · agents"
        case .globalDaemon: return "All users · daemons"
        }
    }

    var detail: String {
        switch self {
        case .userAgent: return "Runs in your login session. LUMORA can disable these without an administrator password."
        case .globalAgent: return "Runs for every user who logs in. Requires administrator rights to change."
        case .globalDaemon: return "Runs in the background without a login session. Requires administrator rights to change."
        }
    }

    var icon: String {
        switch self {
        case .userAgent: return "person.crop.circle"
        case .globalAgent: return "person.2.circle"
        case .globalDaemon: return "gearshape.2"
        }
    }

    var requiresAdmin: Bool { self != .userAgent }
}

struct StartupItem: Identifiable, Hashable, Sendable {
    let path: String
    let label: String
    let scope: LaunchScope
    let program: String
    let runAtLoad: Bool
    let keepAlive: Bool
    let isApple: Bool
    let disabled: Bool
    let loaded: Bool
    let pid: Int32?

    var id: String { path }
    var url: URL { URL(fileURLWithPath: path) }
    var name: String {
        if let last = label.split(separator: ".").last, !last.isEmpty {
            return String(last).replacingOccurrences(of: "-", with: " ")
        }
        return label
    }
    var requiresAdmin: Bool { scope.requiresAdmin }
    var isEnabled: Bool { !disabled }
    var canToggle: Bool { !requiresAdmin && !isApple }
    var stateTitle: String {
        if disabled { return "Disabled" }
        if loaded { return pid.map { "Running · PID \($0)" } ?? "Loaded" }
        return "Enabled · not loaded"
    }
}

struct StartupSnapshot: Sendable {
    var items: [StartupItem]
    var inaccessible: Int
    var userAgentCount: Int
    var runningCount: Int
}

enum StartupService {
    private static var userID: uid_t { getuid() }

    static func scan(progress: @Sendable (ScanProgress) -> Void) throws -> StartupSnapshot {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let directories: [(URL, LaunchScope)] = [
            (home.appendingPathComponent("Library/LaunchAgents", isDirectory: true), .userAgent),
            (URL(fileURLWithPath: "/Library/LaunchAgents", isDirectory: true), .globalAgent),
            (URL(fileURLWithPath: "/Library/LaunchDaemons", isDirectory: true), .globalDaemon)
        ]

        let loaded = loadedJobs()
        let disabledUser = disabledJobs(domain: "gui/\(userID)")
        let disabledSystem = disabledJobs(domain: "system")

        var items: [StartupItem] = []
        var inaccessible = 0
        let fileManager = FileManager.default

        for (directory, scope) in directories {
            try Task.checkCancellation()
            guard fileManager.fileExists(atPath: directory.path) else { continue }
            let contents: [URL]
            do {
                contents = try fileManager.contentsOfDirectory(
                    at: directory,
                    includingPropertiesForKeys: [.fileSizeKey],
                    options: [.skipsHiddenFiles]
                )
            } catch {
                inaccessible += 1
                continue
            }
            for (index, url) in contents.enumerated() {
                try Task.checkCancellation()
                guard url.pathExtension.lowercased() == "plist" else { continue }
                progress(ScanProgress(
                    phase: "Reading startup items",
                    itemsScanned: index,
                    currentPath: url.path,
                    fraction: contents.isEmpty ? nil : Double(index) / Double(contents.count)
                ))
                guard let data = try? Data(contentsOf: url),
                      let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                      let label = plist["Label"] as? String,
                      !label.isEmpty else {
                    inaccessible += 1
                    continue
                }
                let program: String
                if let arguments = plist["ProgramArguments"] as? [String], let first = arguments.first {
                    program = first
                } else if let executable = plist["Program"] as? String {
                    program = executable
                } else {
                    program = ""
                }
                let keepAlive = (plist["KeepAlive"] as? Bool) ?? (plist["KeepAlive"] is [String: Any])
                let disabledSet = scope.requiresAdmin ? disabledSystem : disabledUser
                let loadedJob = loaded[label]
                items.append(StartupItem(
                    path: url.standardizedFileURL.path,
                    label: label,
                    scope: scope,
                    program: program,
                    runAtLoad: plist["RunAtLoad"] as? Bool ?? false,
                    keepAlive: keepAlive,
                    isApple: label.hasPrefix("com.apple."),
                    disabled: disabledSet.contains(label),
                    loaded: loadedJob != nil,
                    pid: loadedJob
                ))
            }
        }

        items.sort { lhs, rhs in
            if lhs.scope != rhs.scope { return scopeOrder(lhs.scope) < scopeOrder(rhs.scope) }
            if lhs.loaded != rhs.loaded { return lhs.loaded && !rhs.loaded }
            return lhs.label.localizedStandardCompare(rhs.label) == .orderedAscending
        }
        progress(ScanProgress(phase: "Finished", itemsScanned: items.count, fraction: 1))
        return StartupSnapshot(
            items: items,
            inaccessible: inaccessible,
            userAgentCount: items.filter { $0.scope == .userAgent }.count,
            runningCount: items.filter(\.loaded).count
        )
    }

    /// Returns true when the job is enabled after the call.
    static func setEnabled(_ item: StartupItem, enabled: Bool) throws -> Bool {
        guard item.canToggle else {
            throw PlaybookError(message: "This item cannot be changed without administrator rights.")
        }
        let domain = "gui/\(userID)"
        let arguments = [enabled ? "enable" : "disable", "\(domain)/\(item.label)"]
        if !enabled {
            // Ask launchd to stop the running job as well; failure here is not
            // fatal because disabling still prevents the next load.
            _ = try? runLaunchctl(["bootout", "\(domain)/\(item.label)"])
        } else {
            // Loading immediately is optional: the job will load on next login.
            _ = try? runLaunchctl(["bootstrap", domain, item.path])
        }
        let output = try runLaunchctl(arguments)
        _ = output
        return enabled
    }

    static func openLoginItemsSettings() {
        if #available(macOS 13.0, *) {
            SMAppServiceBridge.openLoginItems()
        }
    }

    private static func loadedJobs() -> [String: Int32] {
        guard let output = try? runLaunchctl(["list"]) else { return [:] }
        var result: [String: Int32] = [:]
        for line in output.split(separator: "\n") {
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard parts.count >= 3 else { continue }
            let pidText = parts[0].trimmingCharacters(in: .whitespaces)
            let label = parts[2].trimmingCharacters(in: .whitespaces)
            guard !label.isEmpty, !label.hasPrefix("Label") else { continue }
            result[label] = Int32(pidText) ?? 0
        }
        return result
    }

    private static func disabledJobs(domain: String) -> Set<String> {
        guard let output = try? runLaunchctl(["print-disabled", domain]) else { return [] }
        var result = Set<String>()
        for line in output.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.contains("=> disabled") || trimmed.contains("=> true") else { continue }
            if let firstQuote = trimmed.firstIndex(of: "\""),
               let lastQuote = trimmed.lastIndex(of: "\""),
               firstQuote < lastQuote {
                result.insert(String(trimmed[trimmed.index(after: firstQuote)..<lastQuote]))
            }
        }
        return result
    }

    @discardableResult
    private static func runLaunchctl(_ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        let pipe = Pipe()
        let errorPipe = Pipe()
        process.standardOutput = pipe
        process.standardError = errorPipe
        try process.run()
        process.waitUntilExit()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let errorData = errorPipe.fileHandleForReading.readDataToEndOfFile()
        let output = String(data: data, encoding: .utf8) ?? ""
        if process.terminationStatus != 0 {
            let message = String(data: errorData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            throw PlaybookError(message: message?.isEmpty == false ? message! : "launchctl exited with status \(process.terminationStatus).")
        }
        return output
    }

    private static func scopeOrder(_ scope: LaunchScope) -> Int {
        switch scope {
        case .userAgent: return 0
        case .globalAgent: return 1
        case .globalDaemon: return 2
        }
    }
}

/// Isolated so the availability check stays out of the service logic.
private enum SMAppServiceBridge {
    static func openLoginItems() {
        if #available(macOS 13.0, *) {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!)
        }
    }
}
