//
//  SoftwareUpdaterService.swift
//  LUMORA
//
//  Discovers updates only from sources an app or package manager publishes:
//  Sparkle appcasts declared in an app's Info.plist, and Homebrew's own
//  metadata. LUMORA never invents an update or downloads an installer silently.
//

import Foundation

struct AppUpdateCandidate: Identifiable, Sendable {
    let appPath: String
    let appName: String
    let bundleIdentifier: String?
    let currentVersion: String
    let latestVersion: String
    let feedURL: String
    let downloadURL: String?
    let releaseNotesURL: String?
    let published: Date?

    var id: String { appPath }
    var url: URL { URL(fileURLWithPath: appPath) }
    var downloadPage: URL? { (downloadURL ?? releaseNotesURL).flatMap(URL.init(string:)) }
}

struct HomebrewPackage: Identifiable, Sendable {
    enum Kind: String, Sendable {
        case formula
        case cask
        var title: String { self == .formula ? "Formula" : "Cask" }
    }

    let name: String
    let installedVersion: String
    let currentVersion: String
    let kind: Kind
    let pinned: Bool

    var id: String { "\(kind.rawValue)-\(name)" }
}

struct UpdateCheckResult: Sendable {
    var appCandidates: [AppUpdateCandidate]
    var homebrewPackages: [HomebrewPackage]
    var appStoreApps: [String]
    var failures: [String]
    var appsChecked: Int
    var brewAvailable: Bool
    var brewPath: String?
    var checkedAt: Date

    var updateCount: Int { appCandidates.count + homebrewPackages.count }
}

enum SoftwareUpdaterService {
    struct AppInfo: Sendable {
        let path: String
        let name: String
        let bundleID: String?
        let version: String
        let feedURL: String?
        let isAppStore: Bool
    }

    static func installedApps() -> [AppInfo] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let roots = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            home.appendingPathComponent("Applications", isDirectory: true)
        ]
        let fileManager = FileManager.default
        var result: [AppInfo] = []
        var seen = Set<String>()
        for root in roots {
            guard fileManager.fileExists(atPath: root.path) else { continue }
            guard let enumerator = fileManager.enumerator(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants],
                errorHandler: { _, _ in true }
            ) else { continue }
            for case let url as URL in enumerator {
                guard url.pathExtension.lowercased() == "app" else { continue }
                let standardized = url.standardizedFileURL
                guard !seen.contains(standardized.path) else { continue }
                seen.insert(standardized.path)
                guard let bundle = Bundle(url: standardized) else { continue }
                let info = bundle.infoDictionary ?? [:]
                let bundleID = info["CFBundleIdentifier"] as? String
                let name = (info["CFBundleDisplayName"] as? String)
                    ?? (info["CFBundleName"] as? String)
                    ?? standardized.deletingPathExtension().lastPathComponent
                let version = (info["CFBundleShortVersionString"] as? String)
                    ?? (info["CFBundleVersion"] as? String)
                    ?? "—"
                let feed = (info["SUFeedURL"] as? String)
                    ?? (info["SUFeedURLString"] as? String)
                let isAppStore = fileManager.fileExists(
                    atPath: standardized.appendingPathComponent("Contents/_MASReceipt/receipt").path
                )
                result.append(AppInfo(
                    path: standardized.path,
                    name: name,
                    bundleID: bundleID,
                    version: version,
                    feedURL: feed,
                    isAppStore: isAppStore
                ))
            }
        }
        result.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return result
    }

    static func check(ignoredBundleIDs: Set<String>, progress: @Sendable (ScanProgress) -> Void) async -> UpdateCheckResult {
        let apps = installedApps()
        let feedApps = apps.filter { $0.feedURL != nil }
        progress(ScanProgress(
            phase: "Checking \(feedApps.count) update feeds",
            itemsScanned: 0,
            fraction: 0
        ))

        var candidates: [AppUpdateCandidate] = []
        var failures: [String] = []
        let checked = feedApps.count
        var completed = 0

        await withTaskGroup(of: (AppInfo, Result<AppcastEntry?, Error>).self) { group in
            for app in feedApps {
                guard let feed = app.feedURL else { continue }
                group.addTask {
                    do {
                        let entry = try await fetchAppcast(feed: feed)
                        return (app, .success(entry))
                    } catch {
                        return (app, .failure(error))
                    }
                }
            }
            for await (app, result) in group {
                completed += 1
                progress(ScanProgress(
                    phase: "Checked \(completed) of \(checked) feeds",
                    itemsScanned: completed,
                    fraction: checked > 0 ? Double(completed) / Double(checked) : nil
                ))
                switch result {
                case .success(let entry):
                    guard let entry else { continue }
                    guard let bundleID = app.bundleID, !ignoredBundleIDs.contains(bundleID) else { continue }
                    guard versionIsNewer(entry.version, than: app.version) else { continue }
                    candidates.append(AppUpdateCandidate(
                        appPath: app.path,
                        appName: app.name,
                        bundleIdentifier: app.bundleID,
                        currentVersion: app.version,
                        latestVersion: entry.version,
                        feedURL: app.feedURL ?? "",
                        downloadURL: entry.downloadURL,
                        releaseNotesURL: entry.releaseNotesURL,
                        published: entry.published
                    ))
                case .failure(let error):
                    failures.append("\(app.name): \(error.localizedDescription)")
                }
            }
        }

        candidates.sort { $0.appName.localizedStandardCompare($1.appName) == .orderedAscending }
        let appStore = apps.filter(\.isAppStore).map(\.name)
        progress(ScanProgress(
            phase: "Checking Homebrew",
            itemsScanned: checked,
            fraction: 0.9
        ))
        let brew = await homebrewOutdated()
        progress(ScanProgress(phase: "Finished", itemsScanned: checked, fraction: 1))

        return UpdateCheckResult(
            appCandidates: candidates,
            homebrewPackages: brew.packages,
            appStoreApps: appStore,
            failures: failures,
            appsChecked: apps.count,
            brewAvailable: brew.available,
            brewPath: brew.path,
            checkedAt: Date()
        )
    }

    // MARK: - Appcast

    struct AppcastEntry: Sendable {
        let version: String
        let downloadURL: String?
        let releaseNotesURL: String?
        let published: Date?
    }

    static func fetchAppcast(feed: String) async throws -> AppcastEntry? {
        guard let url = URL(string: feed),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else {
            throw PlaybookError(message: "The update feed is not an HTTP URL.")
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        request.setValue("LUMORA/1.0 (macOS)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw PlaybookError(message: "The update feed returned HTTP \(http.statusCode).")
        }
        let parser = AppcastParser()
        let xml = XMLParser(data: data)
        xml.delegate = parser
        guard xml.parse() else {
            throw PlaybookError(message: "The update feed is not valid XML.")
        }
        return parser.entry
    }

    static func versionIsNewer(_ candidate: String, than current: String) -> Bool {
        let lhs = candidate.trimmingCharacters(in: .whitespaces)
        let rhs = current.trimmingCharacters(in: .whitespaces)
        guard !lhs.isEmpty, !rhs.isEmpty, lhs != rhs else { return false }
        return lhs.compare(rhs, options: .numeric) == .orderedDescending
    }

    // MARK: - Homebrew

    struct BrewResult: Sendable {
        var packages: [HomebrewPackage]
        var available: Bool
        var path: String?
    }

    static func homebrewOutdated() async -> BrewResult {
        guard let brew = homebrewExecutable() else {
            return BrewResult(packages: [], available: false, path: nil)
        }
        let process = Process()
        process.executableURL = brew
        process.arguments = ["outdated", "--json=v2"]
        var environment = ProcessInfo.processInfo.environment
        environment["HOMEBREW_NO_AUTO_UPDATE"] = "1"
        environment["HOMEBREW_NO_ANALYTICS"] = "1"
        process.environment = environment
        let output = Pipe()
        let error = Pipe()
        process.standardOutput = output
        process.standardError = error
        do {
            try process.run()
        } catch {
            return BrewResult(packages: [], available: true, path: brew.path)
        }
        // Bounded wait: brew can hang on a slow network. Read after exit.
        let deadline = Date().addingTimeInterval(30)
        while process.isRunning && Date() < deadline {
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        if process.isRunning {
            process.terminate()
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        let packages = parseBrewJSON(data)
        return BrewResult(packages: packages, available: true, path: brew.path)
    }

    static func homebrewExecutable() -> URL? {
        let candidates = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }.map(URL.init(fileURLWithPath:))
    }

    static func parseBrewJSON(_ data: Data) -> [HomebrewPackage] {
        guard !data.isEmpty,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        var packages: [HomebrewPackage] = []
        if let formulae = object["formulae"] as? [[String: Any]] {
            for formula in formulae {
                guard let name = formula["name"] as? String else { continue }
                let installed = (formula["installed_versions"] as? [String])?.joined(separator: ", ") ?? "installed"
                let current = formula["current_version"] as? String ?? installed
                packages.append(HomebrewPackage(
                    name: name,
                    installedVersion: installed,
                    currentVersion: current,
                    kind: .formula,
                    pinned: formula["pinned"] as? Bool ?? false
                ))
            }
        }
        if let casks = object["casks"] as? [[String: Any]] {
            for cask in casks {
                let name: String?
                if let single = cask["name"] as? String {
                    name = single
                } else if let many = cask["name"] as? [String] {
                    name = many.first
                } else {
                    name = cask["token"] as? String
                }
                guard let name, !name.isEmpty else { continue }
                let installed: String
                if let single = cask["installed_versions"] as? String {
                    installed = single
                } else if let many = cask["installed_versions"] as? [String] {
                    installed = many.joined(separator: ", ")
                } else {
                    installed = "installed"
                }
                let current = cask["current_version"] as? String ?? installed
                packages.append(HomebrewPackage(
                    name: name,
                    installedVersion: installed,
                    currentVersion: current,
                    kind: .cask,
                    pinned: false
                ))
            }
        }
        packages.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return packages
    }

    /// Runs `brew upgrade` for the requested packages. Returns a short summary.
    static func upgrade(packages: [HomebrewPackage], progress: @Sendable (String) -> Void) -> Result<String, Error> {
        guard let brew = homebrewExecutable() else {
            return .failure(PlaybookError(message: "Homebrew is not installed."))
        }
        var arguments = ["upgrade"]
        if packages.contains(where: { $0.kind == .cask }) && packages.allSatisfy({ $0.kind == .cask }) {
            arguments.append("--cask")
        }
        arguments.append(contentsOf: packages.map(\.name))
        let process = Process()
        process.executableURL = brew
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment["HOMEBREW_NO_ANALYTICS"] = "1"
        process.environment = environment
        let pipe = Pipe()
        let errorPipe = Pipe()
        process.standardOutput = pipe
        process.standardError = errorPipe
        do {
            try process.run()
        } catch {
            return .failure(error)
        }
        progress("Homebrew is upgrading \(packages.count) package\(packages.count == 1 ? "" : "s")…")
        process.waitUntilExit()
        let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let errorOutput = String(data: errorPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        if process.terminationStatus == 0 {
            return .success(output.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let message = [errorOutput, output]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        return .failure(PlaybookError(message: message.isEmpty ? "Homebrew exited with status \(process.terminationStatus)." : message))
    }
}

private final class AppcastParser: NSObject, XMLParserDelegate {
    private(set) var entry: SoftwareUpdaterService.AppcastEntry?
    private var inItem = false
    private var currentElement = ""
    private var buffer = ""
    private var version = ""
    private var shortVersion = ""
    private var enclosureURL: String?
    private var releaseNotes: String?
    private var published: Date?

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        currentElement = elementName.lowercased()
        buffer = ""
        if currentElement == "item" {
            inItem = true
            version = ""
            shortVersion = ""
            enclosureURL = nil
            releaseNotes = nil
            published = nil
        }
        if inItem, currentElement == "enclosure" {
            if let url = attributeDict["url"], !url.isEmpty {
                enclosureURL = url
            }
            if let short = attributeDict["sparkle:shortVersionString"] ?? attributeDict["shortVersionString"] {
                shortVersion = short
            }
            if let versionAttribute = attributeDict["sparkle:version"] ?? attributeDict["version"] {
                if version.isEmpty { version = versionAttribute }
            }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        buffer += string
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let name = elementName.lowercased()
        let text = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        if inItem {
            switch name {
            case "sparkle:shortversionstring", "shortversionstring":
                if !text.isEmpty { shortVersion = text }
            case "sparkle:version", "version":
                if !text.isEmpty { version = text }
            case "link":
                if !text.isEmpty { releaseNotes = text }
            case "pubdate":
                published = parseDate(text)
            case "item":
                let resolved = shortVersion.isEmpty ? version : shortVersion
                if !resolved.isEmpty {
                    if let existing = entry {
                        if SoftwareUpdaterService.versionIsNewer(resolved, than: existing.version) {
                            entry = SoftwareUpdaterService.AppcastEntry(
                                version: resolved,
                                downloadURL: enclosureURL ?? releaseNotes,
                                releaseNotesURL: releaseNotes,
                                published: published
                            )
                        }
                    } else {
                        entry = SoftwareUpdaterService.AppcastEntry(
                            version: resolved,
                            downloadURL: enclosureURL ?? releaseNotes,
                            releaseNotesURL: releaseNotes,
                            published: published
                        )
                    }
                }
                inItem = false
            default:
                break
            }
        }
        buffer = ""
    }

    private func parseDate(_ text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        return formatter.date(from: text)
    }
}
