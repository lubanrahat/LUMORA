//
//  SystemInfo.swift
//  LUMORA
//
//  Real hardware and OS information from sysctl, ProcessInfo, and Host. LUMORA
//  never invents a device name or a performance figure.
//

import Foundation

struct SystemSnapshot: Sendable {
    let deviceName: String
    let modelIdentifier: String
    let chipName: String
    let osVersion: String
    let osBuild: String
    let architecture: String
    let isAppleSilicon: Bool
    let physicalCores: Int
    let logicalCores: Int
    let memoryBytes: UInt64
    let uptime: TimeInterval
    let bootDate: Date

    static func current() -> SystemSnapshot {
        let processInfo = ProcessInfo.processInfo
        let version = processInfo.operatingSystemVersion
        let versionString = "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
        let build = sysctlString("kern.osversion") ?? "Unknown"
        let model = sysctlString("hw.model") ?? "Mac"
        let chip = sysctlString("machdep.cpu.brand_string") ?? architectureName
        let physical = Int(sysctlInt("hw.physicalcpu") ?? Int32(processInfo.processorCount))
        let logical = Int(sysctlInt("hw.logicalcpu") ?? Int32(processInfo.processorCount))
        let deviceName = Host.current().localizedName ?? processInfo.hostName
        let uptime = processInfo.systemUptime

        return SystemSnapshot(
            deviceName: deviceName,
            modelIdentifier: model,
            chipName: chip,
            osVersion: versionString,
            osBuild: build,
            architecture: architectureName,
            isAppleSilicon: isAppleSilicon,
            physicalCores: max(1, physical),
            logicalCores: max(1, logical),
            memoryBytes: processInfo.physicalMemory,
            uptime: uptime,
            bootDate: Date().addingTimeInterval(-uptime)
        )
    }

    static var architectureName: String {
        #if arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return "unknown"
        #endif
    }

    static var isAppleSilicon: Bool {
        #if arch(arm64)
        return true
        #else
        return false
        #endif
    }

    var processorSummary: String {
        "\(physicalCores) cores · \(logicalCores) threads"
    }

    static func sysctlString(_ name: String) -> String? {
        var size: size_t = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size + 1)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return String(decodingCChars: buffer)
    }

    static func sysctlInt(_ name: String) -> Int32? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return value
    }

    static func sysctlUInt64(_ name: String) -> UInt64? {
        var value: UInt64 = 0
        var size = MemoryLayout<UInt64>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return value
    }
}
