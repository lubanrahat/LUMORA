//
//  PathSafety.swift
//  LUMORA
//
//  Defence in depth for every destructive operation. A scanner proposing a path
//  is never trusted: the path is re-validated against an explicit allow-list of
//  roots, canonicalized, checked for symbolic links, and checked against a
//  denylist of system and personal data that LUMORA must never auto-remove.
//

import Foundation

enum DeletionValidationError: LocalizedError, Sendable {
    case protectedPath(String)
    case outsideAllowedRoots(String)
    case symbolicLink(String)
    case missing(String)
    case invalidRoot(String)
    case rootItself(String)

    var errorDescription: String? {
        switch self {
        case .protectedPath(let path): return "Protected location: \(Format.abbreviatedPath(path))"
        case .outsideAllowedRoots(let path): return "Outside the approved scan area: \(Format.abbreviatedPath(path))"
        case .symbolicLink(let path): return "Symbolic links are not followed: \(Format.abbreviatedPath(path))"
        case .missing(let path): return "Item no longer exists: \(Format.abbreviatedPath(path))"
        case .invalidRoot(let path): return "Unsafe cleanup root: \(path)"
        case .rootItself(let path): return "LUMORA will not remove the cleanup root itself: \(Format.abbreviatedPath(path))"
        }
    }
}

enum PathSafety {
    /// System locations that are never modified, with or without Full Disk Access.
    static let protectedSystemPrefixes: [String] = [
        "/System",
        "/usr",
        "/bin",
        "/sbin",
        "/etc",
        "/private/etc",
        "/private/var/db",
        "/private/var/vm",
        "/private/var/root",
        "/private/var/audit",
        "/Library/Apple",
        "/Library/Extensions",
        "/Library/SystemExtensions",
        "/Library/PrivilegedHelperTools",
        "/Library/LaunchDaemons",
        "/Library/LaunchAgents",
        "/dev",
        "/cores"
    ]

    /// Personal or security data that generic cleanup must never touch.
    /// Some modules (Cloud Cleaner) can opt in to their own explicit roots.
    static let protectedUserComponents: [String] = [
        "Library/Keychains",
        "Library/Mail",
        "Library/Messages",
        "Library/Application Support/com.apple.TCC",
        "Library/Application Support/AddressBook",
        "Library/Application Support/com.apple.sharedfilelist",
        "Library/Containers/com.apple.mail",
        "Library/Containers/com.apple.MobileSMS",
        "Library/Containers/com.apple.AddressBook",
        "Library/Group Containers/group.com.apple.Photos",
        "Library/Mobile Documents",
        "Library/CloudStorage",
        "Pictures/Photos Library.photoslibrary"
    ]

    static let protectedExactNames: Set<String> = [
        "Photos Library.photoslibrary",
        "Photo Booth Library",
        "Keychains"
    ]

    /// Paths that may never be removed, although their children may be.
    static func protectedExactPaths() -> Set<String> {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        var paths: Set<String> = [
            "/", "/Users", "/Applications", "/Library", "/private", "/Volumes",
            home,
            home + "/Desktop", home + "/Documents", home + "/Downloads",
            home + "/Pictures", home + "/Music", home + "/Movies",
            home + "/Public", home + "/Applications", home + "/Library",
            home + "/.Trash"
        ]
        if let volumes = try? FileManager.default.contentsOfDirectory(atPath: "/Volumes") {
            for volume in volumes {
                paths.insert("/Volumes/" + volume)
            }
        }
        return paths
    }

    static func isProtected(_ path: String, allowPersonalData: Bool = false) -> Bool {
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
        for candidate in [standardized, resolved] {
            for prefix in protectedSystemPrefixes where candidate == prefix || candidate.hasPrefix(prefix + "/") {
                return true
            }
            if !allowPersonalData {
                let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
                for component in protectedUserComponents {
                    let protected = home + "/" + component
                    if candidate == protected || candidate.hasPrefix(protected + "/") {
                        return true
                    }
                }
            }
            let name = URL(fileURLWithPath: candidate).lastPathComponent
            if protectedExactNames.contains(name) {
                return true
            }
        }
        return false
    }

    static func validateForDeletion(
        _ url: URL,
        allowedRoots: [URL],
        allowPersonalData: Bool = false
    ) throws {
        let standardized = url.standardizedFileURL
        let resolved = standardized.resolvingSymlinksInPath()

        guard !standardized.path.isEmpty, standardized.path != "/" else {
            throw DeletionValidationError.protectedPath(standardized.path)
        }

        let values = try? standardized.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        guard FileManager.default.fileExists(atPath: standardized.path) || values != nil else {
            throw DeletionValidationError.missing(standardized.path)
        }
        if values?.isSymbolicLink == true {
            throw DeletionValidationError.symbolicLink(standardized.path)
        }
        if isProtected(standardized.path, allowPersonalData: allowPersonalData) {
            throw DeletionValidationError.protectedPath(standardized.path)
        }
        if protectedExactPaths().contains(standardized.path) || protectedExactPaths().contains(resolved.path) {
            throw DeletionValidationError.protectedPath(standardized.path)
        }

        var matchedRoot: URL?
        for root in allowedRoots {
            let rootResolved = root.standardizedFileURL.resolvingSymlinksInPath()
            guard isSafeRoot(rootResolved) else { continue }
            let candidatePath = resolved.path
            let rootPath = rootResolved.path
            if candidatePath == rootPath {
                throw DeletionValidationError.rootItself(candidatePath)
            }
            if isDescendant(candidatePath, of: rootPath) {
                matchedRoot = rootResolved
                break
            }
        }
        guard matchedRoot != nil else {
            throw DeletionValidationError.outsideAllowedRoots(standardized.path)
        }
    }

    static func isSafeRoot(_ root: URL) -> Bool {
        let path = root.standardizedFileURL.path
        guard path != "/", path != "/Users" else { return false }
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        guard path != home else { return false }
        // A volume mount point is a valid root, but its parent is not.
        if path.hasPrefix("/Volumes/") {
            let components = path.split(separator: "/")
            guard components.count >= 2 else { return false }
        }
        return true
    }

    static func isDescendant(_ path: String, of root: String) -> Bool {
        guard path != root else { return false }
        if root == "/" { return path.hasPrefix("/") }
        return path.hasPrefix(root.hasSuffix("/") ? root : root + "/")
    }

    static func isInside(_ url: URL, root: URL) -> Bool {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        let base = root.standardizedFileURL.resolvingSymlinksInPath().path
        return path == base || isDescendant(path, of: base)
    }

    /// True when every component below the home directory is a real directory,
    /// not a symlink. Cheap protection against link farms.
    static func hasSymlinkedAncestor(_ url: URL) -> Bool {
        let standardized = url.standardizedFileURL
        var cursor = standardized.deletingLastPathComponent()
        let home = FileManager.default.homeDirectoryForCurrentUser
        while cursor.path.count > home.path.count, cursor.path != "/" {
            let values = try? cursor.resourceValues(forKeys: [.isSymbolicLinkKey])
            if values?.isSymbolicLink == true { return true }
            cursor = cursor.deletingLastPathComponent()
        }
        return false
    }
}
