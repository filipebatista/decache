import Foundation
import DecacheCore

/// Which cleanup items are ticked. Only actionable candidates can ever be selected:
/// kept, blocked and info items are ignored by every mutation.
public struct Selection: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        /// Nothing in the group can be selected.
        case unavailable
        case none
        case some
        case all
    }

    public private(set) var ids: Set<CleanupItem.ID>

    public init(ids: Set<CleanupItem.ID> = []) { self.ids = ids }

    public static func isSelectable(_ item: CleanupItem) -> Bool {
        item.disposition == .remove && item.action != nil
    }

    /// The default selection: only candidates rated Safe (see `ItemPresentation.confidence`).
    /// "Likely safe" and "Review first" items are never ticked for you.
    public static func defaults(for items: [CleanupItem], now: Date) -> Selection {
        var s = Selection()
        s.addDefaults(for: items, now: now)
        return s
    }

    public static func isPreselected(_ item: CleanupItem, now: Date) -> Bool {
        isSelectable(item) && ItemPresentation.confidence(of: item, now: now) == .safe
    }

    public var count: Int { ids.count }
    public var isEmpty: Bool { ids.isEmpty }

    public func contains(_ item: CleanupItem) -> Bool { ids.contains(item.id) }

    public mutating func set(_ item: CleanupItem, selected: Bool) {
        guard Self.isSelectable(item) else { return }
        if selected { ids.insert(item.id) } else { ids.remove(item.id) }
    }

    public mutating func toggle(_ item: CleanupItem) { set(item, selected: !contains(item)) }

    public mutating func setAll(_ items: [CleanupItem], selected: Bool) {
        for item in items { set(item, selected: selected) }
    }

    public mutating func addDefaults(for items: [CleanupItem], now: Date) {
        for item in items where Self.isPreselected(item, now: now) { ids.insert(item.id) }
    }

    /// Drop ids that are not (or no longer) selectable items of `items`.
    public mutating func restrict(to items: [CleanupItem]) {
        let valid = Set(items.filter(Self.isSelectable).map(\.id))
        ids.formIntersection(valid)
    }

    public func selectedItems(in items: [CleanupItem]) -> [CleanupItem] {
        items.filter { Self.isSelectable($0) && ids.contains($0.id) }
    }

    public func bytes(in items: [CleanupItem]) -> Int64 {
        selectedItems(in: items).reduce(0) { $0 + $1.bytes }
    }

    public func state(of items: [CleanupItem]) -> State {
        let selectable = items.filter(Self.isSelectable)
        guard !selectable.isEmpty else { return .unavailable }
        let n = selectable.filter { ids.contains($0.id) }.count
        if n == 0 { return .none }
        return n == selectable.count ? .all : .some
    }
}

public enum QuickClean {
    /// Items Quick Clean may remove without review: candidates rated Safe with no risk at all
    /// (pure caches and build output). Never rebuild-cost, data-loss, blocked, kept or info items.
    public static func items(from items: [CleanupItem], now: Date) -> [CleanupItem] {
        items.filter { Selection.isPreselected($0, now: now) && $0.risk == .none && isCache($0) }
    }

    /// A worktree is a checkout, not a cache: it can hold ignored files such as `.env`. Commands do more than
    /// clear a cache (`brew cleanup` removes old versions, `simctl delete` whole simulators), except Docker's
    /// prunes, which are only rated no-risk for the build cache and untagged images.
    static func isCache(_ item: CleanupItem) -> Bool {
        switch item.action {
        case .deletePath?: return item.section != .worktrees
        case .command?: return item.section == .docker
        case .removeWorktree?, nil: return false
        }
    }
}
