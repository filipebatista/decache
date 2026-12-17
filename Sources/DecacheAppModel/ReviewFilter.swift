import Foundation
import DecacheCore

/// The one control above a category's rows: All, Safe, Review.
public enum ReviewFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case safe
    case review

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: return "All"
        case .safe: return "Safe"
        case .review: return "Review"
        }
    }

    /// `all` shows everything, including kept, blocked and info rows.
    /// `safe` is safe + likely safe candidates; `review` is candidates that need a look first.
    public func includes(_ item: CleanupItem, now: Date) -> Bool {
        switch self {
        case .all:
            return true
        case .safe:
            let c = ItemPresentation.confidence(of: item, now: now)
            return c == .safe || c == .likelySafe
        case .review:
            return ItemPresentation.confidence(of: item, now: now) == .review
        }
    }

    /// Row counts for the segmented control. Info rows are context, not things to remove, so they are
    /// not counted (Docker with one removable item reads "All · 1"); the page still lists them.
    public static func counts(in items: [CleanupItem], now: Date) -> [ReviewFilter: Int] {
        let countable = items.filter { $0.disposition != .info }
        var result: [ReviewFilter: Int] = [:]
        for filter in allCases { result[filter] = countable.filter { filter.includes($0, now: now) }.count }
        return result
    }
}
