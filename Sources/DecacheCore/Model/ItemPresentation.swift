import Foundation

/// How sure Decache is that removing an item will not hurt. Shown as one pill per row.
public enum Confidence: String, Codable, Hashable, Sendable {
    /// Regenerable cache, or something no project uses, idle long enough.
    case safe
    /// Regenerable, but used recently.
    case likelySafe
    /// May hold the user's own state, or can lose work. Never pre-selected by the new review screen.
    case review

    public var label: String {
        switch self {
        case .safe: return "Safe to delete"
        case .likelySafe: return "Likely safe"
        case .review: return "Review first"
        }
    }
}

/// Pure rules that turn a scanner's `CleanupItem` into what the review screen shows.
/// Nothing here touches the disk, so every rule is unit-tested.
public enum ItemPresentation {
    /// An item must have been idle this many days to be rated "safe" (the user can change it later).
    public static let defaultSafeIdleDays = 30

    /// `nil` for items that are not removal candidates (kept, blocked, info).
    ///
    /// - Anything that can hold user state, or lose work, is `review`, whatever its age.
    /// - `likelySafe` when a project folder that might use it could not be read.
    /// - Otherwise `safe` when idle for `safeIdleDays` or more, or when the scanner could not date it
    ///   (scanners only list candidates that already passed their own "unused" checks).
    /// - Otherwise `likelySafe`: regenerable, but used recently.
    public static func confidence(of item: CleanupItem, now: Date,
                                  safeIdleDays: Int = defaultSafeIdleDays) -> Confidence? {
        guard item.disposition == .remove else { return nil }
        if item.holdsUserState == true || item.risk == .dataLoss { return .review }
        if item.usageUnverified == true { return .likelySafe }
        guard let last = item.lastUsed else { return .safe }
        return last.days(until: now) >= safeIdleDays ? .safe : .likelySafe
    }

    /// True when removing the item cannot be undone from the Trash.
    /// Commands (Docker, simulators, package managers) are always permanent; so is everything in a
    /// section whose deletion mode is "delete".
    public static func isPermanent(_ item: CleanupItem, settings: Settings) -> Bool {
        guard let action = item.action else { return false }
        return !action.canUseTrash || settings.deletionMode(for: item.section) != .trash
    }

    /// "today", "1 day ago", "9 days ago", "3 weeks ago", "5 months ago", "2 years ago".
    /// Deterministic (no locale), so it can be tested.
    public static func lastUsedText(_ date: Date, now: Date) -> String {
        let days = date.days(until: now)
        func plural(_ n: Int, _ unit: String) -> String { "\(n) \(unit)\(n == 1 ? "" : "s") ago" }
        if days < 1 { return "today" }
        if days < 14 { return plural(days, "day") }
        if days < 60 { return plural(days / 7, "week") }
        if days < 730 { return plural(days / 30, "month") }
        return plural(days / 365, "year")
    }

    /// The one plain line under a row's name: what it is, and when it was last used.
    /// The scanner's own `detail` wins when it already says how long ago ("last used 12 days ago").
    public static func plainLine(for item: CleanupItem, now: Date) -> String {
        var parts = [item.detail].filter { !$0.isEmpty }
        let lower = item.detail.lowercased()
        let mentionsUse = lower.contains("used") || lower.contains("days old") || lower.contains("idle")
        if let last = item.lastUsed, !mentionsUse {
            parts.append("used \(lastUsedText(last, now: now))")
        }
        return parts.joined(separator: " · ")
    }

    /// Bytes that are both selectable and rated `safe`: the "Safe to clear now" number.
    public static func safeNowBytes(in items: [CleanupItem], now: Date,
                                    safeIdleDays: Int = defaultSafeIdleDays) -> Int64 {
        items.filter { $0.action != nil && confidence(of: $0, now: now, safeIdleDays: safeIdleDays) == .safe }
            .reduce(0) { $0 + $1.bytes }
    }

    /// Bytes of every removal candidate: the "found" number.
    public static func foundBytes(in items: [CleanupItem]) -> Int64 {
        items.filter { $0.disposition == .remove }.reduce(0) { $0 + $1.bytes }
    }
}
