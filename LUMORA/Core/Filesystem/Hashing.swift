//
//  Hashing.swift
//  LUMORA
//
//  SHA-256 streaming and a cheap pre-hash used by Duplicate Finder. Exact
//  duplicate decisions always end with a full SHA-256 of the file contents;
//  names and sizes alone are never sufficient.
//

import Foundation
import CryptoKit

enum Hashing {
    static let chunkSize = 4 * 1024 * 1024

    static func sha256(file url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            try Task.checkCancellation()
            let data = try handle.read(upToCount: chunkSize) ?? Data()
            if data.isEmpty { break }
            hasher.update(data: data)
        }
        return hex(hasher.finalize())
    }

    static func sha256(data: Data) -> String {
        hex(SHA256.hash(data: data))
    }

    /// Hash of the size plus the first and last 64 KB. Used only to split large
    /// size groups before the full hash, never as proof of equality.
    static func quickFingerprint(file url: URL, size: Int64) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        withUnsafeBytes(of: size.littleEndian) { hasher.update(bufferPointer: $0) }
        let sample: UInt64 = 64 * 1024
        let head = try handle.read(upToCount: Int(min(sample, UInt64(max(0, size))))) ?? Data()
        hasher.update(data: head)
        if size > Int64(sample * 2) {
            try handle.seek(toOffset: UInt64(size - Int64(sample)))
            let tail = try handle.read(upToCount: Int(sample)) ?? Data()
            hasher.update(data: tail)
        }
        return hex(hasher.finalize())
    }

    static func hex<D: Digest>(_ digest: D) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    static func hammingDistance(_ lhs: UInt64, _ rhs: UInt64) -> Int {
        (lhs ^ rhs).nonzeroBitCount
    }
}
