//
//  AppLog.swift
//  LUMORA
//
//  Privacy-preserving diagnostics. Logs stay in the unified system log and in
//  LUMORA's local activity database. Nothing is transmitted.
//

import Foundation
import os

enum AppLog {
    private static let subsystem = "com.lumora.mac"
    static let general = Logger(subsystem: subsystem, category: "general")
    static let scanner = Logger(subsystem: subsystem, category: "scanner")
    static let cleanup = Logger(subsystem: subsystem, category: "cleanup")
    static let database = Logger(subsystem: subsystem, category: "database")
    static let security = Logger(subsystem: subsystem, category: "security")
    static let performance = Logger(subsystem: subsystem, category: "performance")
    static let network = Logger(subsystem: subsystem, category: "network")
    static let automation = Logger(subsystem: subsystem, category: "automation")
}
