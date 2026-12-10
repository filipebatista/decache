import Foundation
import DecacheCore

public enum RelativeTime {
    /// "just now", "5 min ago", "2 h ago", "3 d ago", "6 w ago". Deterministic (no locale), for menus and tests.
    public static func string(from date: Date, to now: Date) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        let minutes = Int(seconds / 60)
        if minutes < 1 { return "just now" }
        if minutes < 60 { return "\(minutes) min ago" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours) h ago" }
        let days = hours / 24
        if days < 14 { return "\(days) d ago" }
        return "\(days / 7) w ago"
    }
}

public enum FreeSpaceText {
    /// Decimal GB, as Finder and Disk Utility use.
    private static let gb = 1_000_000_000.0

    /// "46 GB" for the menu-bar label (whole GB; smaller amounts use `ByteFormat`).
    public static func short(_ bytes: Int64) -> String {
        let value = Double(bytes) / gb
        return value >= 1 ? "\(Int(value.rounded())) GB" : ByteFormat.string(bytes)
    }

    public static func isLow(_ freeSpace: Int64?, thresholdGB: Int) -> Bool {
        guard let freeSpace, thresholdGB > 0 else { return false }
        return Double(freeSpace) < Double(thresholdGB) * gb
    }
}

public enum PermissionHint {
    public static let fullDiskAccessSettingsURL =
        "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"

    private static let markers = ["operation not permitted", "permission denied", "full disk access", "not authorized"]

    public static func suggestsFullDiskAccess(_ text: String) -> Bool {
        let lower = text.lowercased()
        return markers.contains { lower.contains($0) }
    }

    /// True when a scan note or an execution failure looks like a macOS privacy (TCC) refusal.
    public static func suggestsFullDiskAccess(sections: [SectionResult], summary: ExecutionSummary?) -> Bool {
        if sections.contains(where: { $0.notes.contains(where: suggestsFullDiskAccess) }) { return true }
        guard let summary else { return false }
        return summary.failures.contains { result in
            if case .failed(let why) = result.outcome { return suggestsFullDiskAccess(why) }
            return false
        }
    }
}

/// What the menu-bar extra shows. Computed by `AppModel.menuBarStatus(now:)`.
public struct MenuBarStatus: Equatable, Sendable {
    public enum Icon: String, Equatable, Sendable {
        case normal = "internaldrive"
        case lowSpace = "exclamationmark.triangle"
    }

    public var icon: Icon
    /// "46 GB" next to the icon; `nil` when hidden by preference or unknown.
    public var label: String?
    /// "46.2 GB free" (+ " · low space").
    public var header: String
    /// "31.4 GB can be freed · scanned 2 h ago" or "Not scanned yet".
    public var lastScan: String
    /// "Scanning… (5 of 11 sections)" while a scan runs.
    public var scanning: String?
    public var canReview: Bool
    public var quickCleanBytes: Int64
    public var canQuickClean: Bool
    public var canStopDaemons: Bool
    public var canOpenTrash: Bool

    /// "Quick Clean (12.3 GB)…"
    public var quickCleanTitle: String { "Quick Clean (\(ByteFormat.string(quickCleanBytes)))…" }
}
