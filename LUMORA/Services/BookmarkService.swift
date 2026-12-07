//
//  BookmarkService.swift
//  LUMORA
//
//  Reads Safari and Chromium-family bookmark files without modifying them, then
//  exports a standard Netscape HTML file that every browser can import. LUMORA
//  never writes into a browser's live database.
//

import Foundation

struct BookmarkRecord: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let url: String
    let folder: String
    let sourceID: String

    var host: String {
        URL(string: url)?.host ?? url
    }
}

struct BookmarkSource: Identifiable, Sendable {
    let id: String
    let browser: BrowserKind
    let profile: String
    let path: String
    let bookmarks: [BookmarkRecord]
    let error: String?

    var name: String { "\(browser.shortTitle) · \(profile)" }
    var count: Int { bookmarks.count }
}

struct BookmarkScanResult: Sendable {
    var sources: [BookmarkSource]
    var inaccessible: Int

    var total: Int { sources.reduce(0) { $0 + $1.count } }
}

enum BookmarkService {
    static func scan(progress: @Sendable (ScanProgress) -> Void) throws -> BookmarkScanResult {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let appSupport = home.appendingPathComponent("Library/Application Support", isDirectory: true)
        var sources: [BookmarkSource] = []
        var inaccessible = 0

        try Task.checkCancellation()
        progress(.phase("Reading Safari bookmarks"))
        let safari = safariSource(home: home)
        if let safari {
            if safari.error != nil { inaccessible += 1 }
            if safari.count > 0 || safari.error != nil { sources.append(safari) }
        }

        for browser in BrowserKind.allCases where browser != .safari && browser != .firefox {
            try Task.checkCancellation()
            guard let relative = browser.dataRelativePath else { continue }
            var base = appSupport.appendingPathComponent(relative.joined(separator: "/"), isDirectory: true)
            if browser == .arc {
                let userData = base.appendingPathComponent("User Data", isDirectory: true)
                if FileManager.default.fileExists(atPath: userData.path) { base = userData }
            }
            progress(.phase("Reading \(browser.shortTitle) bookmarks"))
            for profile in profiles(withBookmarksAt: base) {
                try Task.checkCancellation()
                let bookmarksURL = profile.appendingPathComponent("Bookmarks")
                let sourceID = "\(browser.rawValue)-\(profile.lastPathComponent)"
                do {
                    let data = try Data(contentsOf: bookmarksURL)
                    let records = try parseChromium(data: data, sourceID: sourceID, profile: profile.lastPathComponent)
                    if !records.isEmpty {
                        sources.append(BookmarkSource(
                            id: sourceID,
                            browser: browser,
                            profile: profile.lastPathComponent,
                            path: bookmarksURL.path,
                            bookmarks: records,
                            error: nil
                        ))
                    }
                } catch {
                    inaccessible += 1
                    sources.append(BookmarkSource(
                        id: sourceID,
                        browser: browser,
                        profile: profile.lastPathComponent,
                        path: bookmarksURL.path,
                        bookmarks: [],
                        error: error.localizedDescription
                    ))
                }
            }
        }

        // Firefox is discovered so the user knows why it is not listed. LUMORA
        // does not copy or open places.sqlite because that could mutate a live
        // browser database.
        let firefoxProfiles = appSupport.appendingPathComponent("Firefox/Profiles", isDirectory: true)
        if FileManager.default.fileExists(atPath: firefoxProfiles.path) {
            sources.append(BookmarkSource(
                id: "firefox-info",
                browser: .firefox,
                profile: "places.sqlite",
                path: firefoxProfiles.path,
                bookmarks: [],
                error: "Firefox stores bookmarks in places.sqlite. LUMORA will not open a live browser database; export bookmarks from Firefox as HTML, then import them into your other browser."
            ))
        }

        sources.sort { lhs, rhs in
            if lhs.browser != rhs.browser { return lhs.browser.rawValue < rhs.browser.rawValue }
            return lhs.profile.localizedStandardCompare(rhs.profile) == .orderedAscending
        }
        progress(ScanProgress(phase: "Finished", itemsScanned: sources.reduce(0) { $0 + $1.count }, fraction: 1))
        return BookmarkScanResult(sources: sources, inaccessible: inaccessible)
    }

    // MARK: - Safari

    private static func safariSource(home: URL) -> BookmarkSource? {
        let url = home.appendingPathComponent("Library/Safari/Bookmarks.plist")
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do {
            let data = try Data(contentsOf: url)
            guard let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
                return BookmarkSource(
                    id: "safari",
                    browser: .safari,
                    profile: "Safari",
                    path: url.path,
                    bookmarks: [],
                    error: "The Safari bookmarks file has an unexpected format."
                )
            }
            var records: [BookmarkRecord] = []
            walkSafari(node: plist, folder: "", sourceID: "safari", into: &records)
            return BookmarkSource(
                id: "safari",
                browser: .safari,
                profile: "Safari",
                path: url.path,
                bookmarks: records,
                error: nil
            )
        } catch {
            return BookmarkSource(
                id: "safari",
                browser: .safari,
                profile: "Safari",
                path: url.path,
                bookmarks: [],
                error: "Safari bookmarks need Full Disk Access. \(error.localizedDescription)"
            )
        }
    }

    private static func walkSafari(
        node: [String: Any],
        folder: String,
        sourceID: String,
        into records: inout [BookmarkRecord]
    ) {
        let type = node["WebBookmarkType"] as? String ?? ""
        let title = (node["Title"] as? String)
            ?? ((node["URIDictionary"] as? [String: Any])?["title"] as? String)
            ?? ""
        if type == "WebBookmarkTypeLeaf", let url = node["URLString"] as? String, !url.isEmpty {
            records.append(BookmarkRecord(
                id: "\(sourceID)|\(records.count)|\(url)",
                title: title.isEmpty ? url : title,
                url: url,
                folder: folder,
                sourceID: sourceID
            ))
            return
        }
        let nextFolder: String
        if type == "WebBookmarkTypeList" && !title.isEmpty {
            nextFolder = folder.isEmpty ? title : "\(folder)/\(title)"
        } else {
            nextFolder = folder
        }
        if let children = node["Children"] as? [[String: Any]] {
            for child in children {
                walkSafari(node: child, folder: nextFolder, sourceID: sourceID, into: &records)
            }
        }
    }

    // MARK: - Chromium

    private static func profiles(withBookmarksAt base: URL) -> [URL] {
        let fileManager = FileManager.default
        var result: [URL] = []
        if fileManager.fileExists(atPath: base.appendingPathComponent("Bookmarks").path) {
            result.append(base)
        }
        guard let entries = try? fileManager.contentsOfDirectory(
            at: base,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return result }
        for entry in entries {
            guard (try? entry.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { continue }
            let name = entry.lastPathComponent
            if name == "Guest Profile" || name == "System Profile" || name == "Snapshots" { continue }
            if fileManager.fileExists(atPath: entry.appendingPathComponent("Bookmarks").path) {
                result.append(entry)
            }
        }
        return result
    }

    private static func parseChromium(data: Data, sourceID: String, profile: String) throws -> [BookmarkRecord] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let roots = object["roots"] as? [String: Any] else {
            throw PlaybookError(message: "The bookmarks file has an unexpected format.")
        }
        var records: [BookmarkRecord] = []
        for key in ["bookmark_bar", "other", "synced"] {
            guard let root = roots[key] as? [String: Any] else { continue }
            walkChromium(node: root, folder: "", sourceID: sourceID, into: &records)
        }
        // Some builds nest an "children" root directly.
        if records.isEmpty, let children = object["children"] as? [[String: Any]] {
            for child in children {
                walkChromium(node: child, folder: "", sourceID: sourceID, into: &records)
            }
        }
        return records
    }

    private static func walkChromium(
        node: [String: Any],
        folder: String,
        sourceID: String,
        into records: inout [BookmarkRecord]
    ) {
        let type = node["type"] as? String ?? ""
        let name = node["name"] as? String ?? ""
        if type == "url", let url = node["url"] as? String, !url.isEmpty {
            records.append(BookmarkRecord(
                id: "\(sourceID)|\(records.count)|\(url)",
                title: name.isEmpty ? url : name,
                url: url,
                folder: folder,
                sourceID: sourceID
            ))
            return
        }
        let nextFolder: String
        if type == "folder" && !name.isEmpty {
            nextFolder = folder.isEmpty ? name : "\(folder)/\(name)"
        } else {
            nextFolder = folder
        }
        if let children = node["children"] as? [[String: Any]] {
            for child in children {
                walkChromium(node: child, folder: nextFolder, sourceID: sourceID, into: &records)
            }
        }
    }

    // MARK: - Export

    /// Netscape bookmark format, accepted by Safari, Chrome, Edge, Brave, Arc,
    /// Firefox, and most other browsers.
    static func html(for records: [BookmarkRecord], title: String) -> String {
        var lines = [
            "<!DOCTYPE NETSCAPE-Bookmark-file-1>",
            "<META HTTP-EQUIV=\"Content-Type\" CONTENT=\"text/html; charset=UTF-8\">",
            "<TITLE>LUMORA Bookmark Export</TITLE>",
            "<H1>\(escape(title))</H1>",
            "<DL><p>"
        ]
        for record in records {
            lines.append("    <DT><A HREF=\"\(escape(record.url))\">\(escape(record.title))</A>")
        }
        lines.append("</DL><p>")
        return lines.joined(separator: "\n")
    }

    static func snapshotDirectory() -> URL {
        Database.appSupportDirectory.appendingPathComponent("Bookmark Backups", isDirectory: true)
    }

    static func writeSnapshot(
        records: [BookmarkRecord],
        label: String,
        snapshots: BookmarkSnapshotStore
    ) throws -> BookmarkSnapshot {
        let directory = snapshotDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let safeLabel = label.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: " ", with: "-")
        let url = directory.appendingPathComponent("\(safeLabel)-\(stamp).html")
        try html(for: records, title: label).write(to: url, atomically: true, encoding: .utf8)
        let snapshot = BookmarkSnapshot(
            id: UUID().uuidString,
            browser: label,
            sourcePath: "",
            backupPath: url.path,
            itemCount: records.count,
            createdAt: Date()
        )
        try snapshots.add(snapshot)
        return snapshot
    }

    static func escape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}
