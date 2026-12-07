//
//  Formatters.swift
//  LUMORA
//
//  Locale-aware, allocation-light formatting helpers. These are pure functions
//  and safe to call from any isolation domain.
//

import Foundation

enum Format {
    private static let units: [(threshold: Double, suffix: String)] = [
        (1_000_000_000_000, "TB"),
        (1_000_000_000, "GB"),
        (1_000_000, "MB"),
        (1_000, "KB"),
        (0, "bytes")
    ]

    static func bytes(_ value: Int64) -> String {
        let absValue = Double(abs(value))
        for unit in units {
            if absValue >= unit.threshold || unit.threshold == 0 {
                if unit.threshold == 0 {
                    return "\(value.formatted()) bytes"
                }
                let scaled = Double(value) / unit.threshold
                let decimals: Int = scaled >= 100 ? 0 : (scaled >= 10 ? 1 : 2)
                return String(format: "%.\(decimals)f %@", scaled, unit.suffix)
            }
        }
        return "0 bytes"
    }

    static func bytesCompact(_ value: Int64) -> String {
        let absValue = Double(abs(value))
        for unit in units.dropLast() {
            if absValue >= unit.threshold {
                let scaled = Double(value) / unit.threshold
                return String(format: scaled >= 10 ? "%.0f%@" : "%.1f%@", scaled, unit.suffix)
            }
        }
        return "0 KB"
    }

    static func percent(_ fraction: Double) -> String {
        String(format: "%.0f%%", max(0, min(1, fraction)) * 100)
    }

    static func percent(_ fraction: Double, decimals: Int) -> String {
        String(format: "%.\(decimals)f%%", max(0, min(1, fraction)) * 100)
    }

    static func number(_ value: Int) -> String {
        value.formatted()
    }

    static func number(_ value: Int64) -> String {
        value.formatted()
    }

    static func date(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    static func shortDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter.string(from: date)
    }

    static func relative(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter.localizedString(for: date, relativeTo: Date())
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let days = total / 86_400
        let hours = (total % 86_400) / 3_600
        let minutes = (total % 3_600) / 60
        if days > 0 { return "\(days)d \(hours)h" }
        if hours > 0 { return "\(hours)h \(minutes)m" }
        if minutes > 0 { return "\(minutes)m" }
        return "\(total)s"
    }

    static func uptime(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let days = total / 86_400
        let hours = (total % 86_400) / 3_600
        let minutes = (total % 3_600) / 60
        if days > 0 { return "\(days) day\(days == 1 ? "" : "s") \(hours) hr" }
        if hours > 0 { return "\(hours) hr \(minutes) min" }
        return "\(minutes) min"
    }

    static func rate(_ bytesPerSecond: Double) -> String {
        let value = Int64(max(0, bytesPerSecond))
        return bytesCompact(value) + "/s"
    }

    static func abbreviatedPath(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path == home { return "~" }
        if path.hasPrefix(home + "/") {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }
}
