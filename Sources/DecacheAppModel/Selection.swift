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

    /// The default selection: candidates that can't lose data.
    public static func defaults(for items: [CleanupItem]) -> Selection {
        var s = Selection()
        s.addDefaults(for: items)
        return s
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

    public mutating func addDefaults(for items: [CleanupItem]) {
        for item in items where Self.isSelectable(item) && item.selectedByDefault { ids.insert(item.id) }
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
    /// Items Quick Clean may remove without review: pre-selected candidates with no risk at all
    /// (pure caches and build output). Never rebuild-cost, data-loss, blocked, kept or info items.
    public static func items(from items: [CleanupItem]) -> [CleanupItem] {
        items.filter { Selection.isSelectable($0) && $0.selectedByDefault && $0.risk == .none }
    }
}
