//
//  PermissionsService.swift
//  LUMORA
//
//  Detects only the permissions the product actually needs, explains why, and
//  never attempts to bypass TCC. Full Disk Access is optional; modules degrade
//  gracefully without it.
//

import Foundation
import AppKit
import Combine
import UserNotifications

enum PermissionStatus: String, Sendable {
    case granted
    case denied
    case unknown

    var title: String {
        switch self {
        case .granted: return "Granted"
        case .denied: return "Not granted"
        case .unknown: return "Unknown"
        }
    }
}

@MainActor
final class PermissionsService: ObservableObject {
    @Published private(set) var fullDiskAccess: PermissionStatus = .unknown
    @Published private(set) var notifications: PermissionStatus = .unknown
    @Published private(set) var desktopAccess: PermissionStatus = .unknown
    @Published private(set) var documentsAccess: PermissionStatus = .unknown
    @Published private(set) var downloadsAccess: PermissionStatus = .unknown
    @Published private(set) var lastChecked: Date?

    private let fileManager = FileManager.default

    init() {
        fullDiskAccess = Self.probeFullDiskAccess()
    }

    func refresh() {
        fullDiskAccess = Self.probeFullDiskAccess()
        lastChecked = Date()
    }

    func refreshNotificationStatus() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        notifications = Self.map(settings.authorizationStatus)
    }

    /// Probing these folders can trigger the system privacy prompt, so it only
    /// happens when the user explicitly asks.
    func probeUserFolders() async {
        let home = fileManager.homeDirectoryForCurrentUser
        async let desktop = Self.probeDirectory(home.appendingPathComponent("Desktop"))
        async let documents = Self.probeDirectory(home.appendingPathComponent("Documents"))
        async let downloads = Self.probeDirectory(home.appendingPathComponent("Downloads"))
        let results = await (desktop, documents, downloads)
        desktopAccess = results.0
        documentsAccess = results.1
        downloadsAccess = results.2
        lastChecked = Date()
    }

    func requestNotifications() async {
        do {
            let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            notifications = granted ? .granted : .denied
        } catch {
            notifications = .denied
        }
    }

    nonisolated static func probeFullDiskAccess() -> PermissionStatus {
        // TCC.db is readable only with Full Disk Access. Opening it does not
        // prompt (there is no usage-description path for TCC.db) and does not
        // read content; we close immediately.
        let candidates = [
            "/Library/Application Support/com.apple.TCC/TCC.db",
            "/private/var/db/TCC/TCC.db"
        ]
        for path in candidates {
            let descriptor = open(path, O_RDONLY)
            if descriptor >= 0 {
                close(descriptor)
                return .granted
            }
            if errno == EACCES || errno == EPERM {
                return .denied
            }
        }
        return .unknown
    }

    nonisolated static func probeDirectory(_ url: URL) async -> PermissionStatus {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                do {
                    _ = try FileManager.default.contentsOfDirectory(atPath: url.path)
                    continuation.resume(returning: .granted)
                } catch let error as NSError {
                    if error.code == NSFileReadNoPermissionError || error.code == NSFileWriteNoPermissionError {
                        continuation.resume(returning: .denied)
                    } else if error.code == NSFileNoSuchFileError {
                        continuation.resume(returning: .unknown)
                    } else {
                        continuation.resume(returning: .denied)
                    }
                }
            }
        }
    }

    private static func map(_ status: UNAuthorizationStatus) -> PermissionStatus {
        switch status {
        case .authorized, .provisional, .ephemeral: return .granted
        case .denied: return .denied
        case .notDetermined: return .unknown
        @unknown default: return .unknown
        }
    }

    // MARK: Settings deep links

    func openFullDiskAccessSettings() {
        openSettings([
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles",
            "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
        ])
    }

    func openFilesAndFoldersSettings() {
        openSettings([
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_FilesAndFolders",
            "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders"
        ])
    }

    func openNotificationSettings() {
        openSettings([
            "x-apple.systempreferences:com.apple.Notifications-Settings.extension"
        ])
    }

    private func openSettings(_ candidates: [String]) {
        for candidate in candidates {
            if let url = URL(string: candidate), NSWorkspace.shared.open(url) {
                return
            }
        }
    }
}
