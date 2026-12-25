import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Measures allocated disk usage like `du -sk` (blocks actually used, symlinks not followed,
/// hard links counted once per measurement). When the task is cancelled it stops early, so the size is then too small:
/// only use it if the task is still running.
public struct SizeCalculator: Sendable {
    public init() {}

    /// Allocated bytes of a file or folder tree. 0 if it doesn't exist.
    public func allocatedSize(of url: URL) -> Int64 {
        var seen = Set<HardLinkKey>()
        return measure(url.path, &seen)
    }

    /// Measure many paths in parallel. Result is keyed by the input URL.
    public func allocatedSizes(of urls: [URL], maxConcurrency: Int = 4) async -> [URL: Int64] {
        var result: [URL: Int64] = [:]
        await withTaskGroup(of: (URL, Int64).self) { group in
            var iterator = urls.makeIterator()
            func addNext() -> Bool {
                guard let u = iterator.next() else { return false }
                group.addTask { (u, self.allocatedSize(of: u)) }
                return true
            }
            for _ in 0..<max(1, maxConcurrency) where !addNext() { break }
            while let (u, size) = await group.next() {
                result[u] = size
                _ = addNext()
            }
        }
        return result
    }

    private struct HardLinkKey: Hashable { let dev: UInt64; let ino: UInt64 }

    private func measure(_ path: String, _ seen: inout Set<HardLinkKey>) -> Int64 {
        var st = stat()
        guard lstat(path, &st) == 0 else { return 0 }
        let mode = st.st_mode & S_IFMT
        var total: Int64 = 0
        if mode != S_IFDIR && st.st_nlink > 1 {
            let key = HardLinkKey(dev: UInt64(st.st_dev), ino: UInt64(st.st_ino))
            if seen.contains(key) { return 0 }
            seen.insert(key)
        }
        total += Int64(st.st_blocks) * 512
        guard mode == S_IFDIR, let dir = opendir(path) else { return total }
        defer { closedir(dir) }
        while !Task.isCancelled, let entry = readdir(dir) {
            let name = withUnsafePointer(to: entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(NAME_MAX) + 1) { String(cString: $0) }
            }
            if name == "." || name == ".." { continue }
            total += measure(path + "/" + name, &seen)
        }
        return total
    }
}
