import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public enum FileSystemError: Error, CustomStringConvertible, Sendable {
    case trashFailed(String)
    case removeFailed(String)

    public var description: String {
        switch self {
        case .trashFailed(let m): return "could not move to the Trash: \(m)"
        case .removeFailed(let m): return "could not delete: \(m)"
        }
    }
}

/// Thin, testable wrapper over the file operations the scanners need.
/// Never follows symlinks when measuring or deleting.
public struct FileSystem: Sendable {
    /// Used for the `~/.Trash` fallback when the system Trash API is unavailable (Linux, tests).
    public var home: URL

    public init(home: URL) { self.home = home }

    // MARK: Queries

    public func exists(_ url: URL) -> Bool {
        var st = stat()
        return lstat(url.path, &st) == 0
    }

    public func isDirectory(_ url: URL) -> Bool {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFDIR
    }

    public func isSymlink(_ url: URL) -> Bool {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFLNK
    }

    /// Modification time (not following symlinks). `nil` if the path doesn't exist.
    public func modificationDate(_ url: URL) -> Date? {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return nil }
        #if canImport(Darwin)
        let ts = st.st_mtimespec
        #else
        let ts = st.st_mtim
        #endif
        return Date(timeIntervalSince1970: TimeInterval(ts.tv_sec) + TimeInterval(ts.tv_nsec) / 1e9)
    }

    /// Newest modification time of the folder itself and its direct children.
    public func newestModificationDate(in url: URL) -> Date? {
        var newest = modificationDate(url)
        for child in children(url) {
            if let d = modificationDate(child), d > (newest ?? .distantPast) { newest = d }
        }
        return newest
    }

    /// True when the folder exists but cannot be listed (macOS privacy protection for Documents, Desktop,
    /// Downloads and similar, or plain permissions). `children` returns nothing in that case, so scanners
    /// need this to tell "empty" from "not allowed".
    public func isUnreadableDirectory(_ url: URL) -> Bool {
        guard isDirectory(url) else { return false }
        return (try? FileManager.default.contentsOfDirectory(atPath: url.path)) == nil
    }

    /// Direct children (hidden files included), sorted by name. Empty if not a directory.
    public func children(_ url: URL) -> [URL] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: url.path) else { return [] }
        return names.sorted().map { url.appendingPathComponent($0) }
    }

    /// Direct child directories (not following symlinks), sorted by name.
    public func childDirectories(_ url: URL) -> [URL] {
        children(url).filter { isDirectory($0) }
    }

    /// Expand a simple glob made of literal components and `*` components, e.g.
    /// `caches/*/transforms` under the Gradle home. Only directories are matched for intermediate parts.
    public func glob(_ base: URL, _ pattern: String) -> [URL] {
        var current = [base]
        for part in pattern.split(separator: "/").map(String.init) {
            var next: [URL] = []
            for dir in current {
                if Task.isCancelled { return [] }
                if part.contains("*") {
                    let regex = "^" + NSRegularExpression.escapedPattern(for: part).replacingOccurrences(of: "\\*", with: ".*") + "$"
                    for c in children(dir) where c.lastPathComponent.range(of: regex, options: .regularExpression) != nil {
                        next.append(c)
                    }
                } else {
                    let c = dir.appendingPathComponent(part)
                    if exists(c) { next.append(c) }
                }
            }
            current = next
        }
        return current
    }

    public func readText(_ url: URL) -> String? {
        try? String(contentsOf: url, encoding: .utf8)
    }

    /// Free space on the volume containing `url`, in bytes (what Finder calls "available").
    public func freeSpace(at url: URL) -> Int64? {
        #if os(macOS)
        if let v = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let cap = v.volumeAvailableCapacityForImportantUsage { return cap }
        #endif
        guard let attrs = try? FileManager.default.attributesOfFileSystem(forPath: url.path),
              let free = attrs[.systemFreeSize] as? NSNumber else { return nil }
        return free.int64Value
    }

    // MARK: Mutations

    /// Delete permanently.
    public func remove(_ url: URL) throws {
        do { try FileManager.default.removeItem(at: url) }
        catch { throw FileSystemError.removeFailed("\(url.path): \(error.localizedDescription)") }
    }

    /// Move to the Trash. On macOS uses the system API (keeps Finder's "Put Back").
    /// Elsewhere — and if the system API fails — moves into `~/.Trash` under a readable unique name.
    /// - Parameter displayName: name to use in the fallback, e.g. "app build" or "app worktree wip".
    /// - Returns: where the item ended up, when known.
    @discardableResult
    public func trash(_ url: URL, displayName: String? = nil) throws -> URL? {
        #if os(macOS)
        var resulting: NSURL?
        if (try? FileManager.default.trashItem(at: url, resultingItemURL: &resulting)) != nil {
            return resulting as URL?
        }
        #endif
        let trashDir = home.appendingPathComponent(".Trash")
        do {
            try FileManager.default.createDirectory(at: trashDir, withIntermediateDirectories: true)
            var base = displayName ?? "\(url.deletingLastPathComponent().lastPathComponent) \(url.lastPathComponent)"
            // A leading dot would hide the item in the Trash (".npm _cacache").
            while base.hasPrefix(".") { base.removeFirst() }
            if base.isEmpty { base = "item" }
            var dest = trashDir.appendingPathComponent(base)
            var n = 2
            while exists(dest) {
                dest = trashDir.appendingPathComponent("\(base) \(n)")
                n += 1
            }
            try FileManager.default.moveItem(at: url, to: dest)
            return dest
        } catch {
            throw FileSystemError.trashFailed("\(url.path): \(error.localizedDescription)")
        }
    }

    /// Remove `dir` if it is empty (used to tidy up empty parents, e.g. after removing a system image).
    public func removeIfEmpty(_ dir: URL) {
        if isDirectory(dir), children(dir).isEmpty { try? FileManager.default.removeItem(at: dir) }
    }
}

public enum ByteFormat {
    /// "3.8 GB", "512 MB", "12 KB" — decimal units (1 GB = 1,000,000,000 bytes), as Finder and Disk Utility show them.
    public static func string(_ bytes: Int64) -> String {
        let d = Double(bytes)
        if d >= 1_000_000_000 { return String(format: "%.1f GB", d / 1_000_000_000) }
        if d >= 1_000_000 { return String(format: "%.0f MB", d / 1_000_000) }
        return String(format: "%.0f KB", d / 1_000)
    }
}

extension Date {
    /// Whole days from `self` until `now` (0 if in the future).
    public func days(until now: Date) -> Int {
        max(0, Int(now.timeIntervalSince(self) / 86_400))
    }
}
