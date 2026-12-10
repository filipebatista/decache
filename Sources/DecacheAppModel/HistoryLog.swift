import Foundation
import DecacheCore

/// Human-readable, append-only record of every cleanup run (`~/Library/Logs/Decache/history.log`).
public struct HistoryLog: Sendable {
    public let url: URL

    public init(url: URL) { self.url = url }

    public func append(_ entry: String) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = Data(entry.utf8)
        guard fm.fileExists(atPath: url.path) else {
            try data.write(to: url, options: .atomic)
            return
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        _ = try handle.seekToEnd()
        try handle.write(contentsOf: data)
    }

    public func read() -> String? { try? String(contentsOf: url, encoding: .utf8) }

    /// "Trash" / "Delete", plus any per-section overrides that differ.
    public static func modeDescription(_ settings: Settings) -> String {
        func name(_ m: DeletionMode) -> String { m == .trash ? "Trash" : "Delete" }
        var text = name(settings.deletionMode)
        let overrides = SectionID.allCases.compactMap { section -> String? in
            guard let m = settings.deletionOverrides[section], m != settings.deletionMode else { return nil }
            return "\(section.title) → \(name(m))"
        }
        if !overrides.isEmpty { text += " (overrides: \(overrides.joined(separator: "; ")))" }
        return text
    }

    public static func entry(for summary: ExecutionSummary, settings: Settings, date: Date,
                             freeSpaceBefore: Int64?, freeSpaceAfter: Int64?,
                             timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss ZZZZZ"

        var lines: [String] = []
        lines.append("=== \(formatter.string(from: date)) · mode: \(modeDescription(settings)) ===")
        for result in summary.results {
            let item = result.item
            let label: String
            var reason = ""
            switch result.outcome {
            case .deleted: label = "deleted"
            case .trashed: label = "trashed"
            case .ran: label = "ran"
            case .skipped(let why): label = "skipped"; reason = " — \(why)"
            case .failed(let why): label = "FAILED"; reason = " — \(why)"
            }
            var line = "  " + label.padding(toLength: 8, withPad: " ", startingAt: 0)
            line += " " + ByteFormat.string(item.bytes).leftPadded(to: 9)
            line += "  [\(item.section.title)] \(item.title)"
            if !item.detail.isEmpty { line += " (\(item.detail))" }
            line += reason
            if let path = item.path { line += "\n             \(path.path)" }
            for note in result.notes { line += "\n             note: \(note)" }
            lines.append(line)
        }
        if summary.results.isEmpty { lines.append("  (nothing was processed)") }

        let skipped = summary.results.filter { if case .skipped = $0.outcome { return true }; return false }.count
        var totals = "Freed \(ByteFormat.string(summary.freedBytes))"
        totals += " · moved to the Trash \(ByteFormat.string(summary.trashedBytes))"
        totals += " · \(summary.failures.count) failed · \(skipped) skipped"
        if summary.wasCancelled { totals += " · cancelled" }
        lines.append(totals)
        if let before = freeSpaceBefore, let after = freeSpaceAfter {
            lines.append("Free space: \(ByteFormat.string(before)) → \(ByteFormat.string(after))")
        }
        return lines.joined(separator: "\n") + "\n\n"
    }
}

extension String {
    fileprivate func leftPadded(to width: Int) -> String {
        count >= width ? self : String(repeating: " ", count: width - count) + self
    }
}
