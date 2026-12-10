import Foundation
import DecacheCore

/// What the confirmation sheet (or the Quick Clean alert) tells the user before anything is removed.
public struct ConfirmationSummary: Equatable, Sendable {
    public enum Scope: Equatable, Sendable {
        /// The items the user ticked in the main window.
        case selection
        /// Menu-bar Quick Clean: only no-risk caches and build output.
        case quickClean
    }

    public enum Kind: Equatable, Sendable {
        /// Everything is deleted permanently.
        case delete
        /// Everything goes to the Trash.
        case trash
        /// Some items go to the Trash, others are permanent (commands, or per-section overrides).
        case mixed
    }

    public struct SectionPlan: Identifiable, Equatable, Sendable {
        public var id: SectionID { section }
        public var section: SectionID
        public var mode: DeletionMode
        public var itemCount: Int
        public var bytes: Int64
    }

    public var scope: Scope
    public var items: [CleanupItem]
    public var totalBytes: Int64
    /// Items that can lose user work (uncommitted changes…).
    public var dataLossItems: [CleanupItem]
    /// Bytes that will be moved to the Trash.
    public var trashBytes: Int64
    /// Bytes that will be removed permanently.
    public var permanentBytes: Int64
    public var trashItemCount: Int
    /// Commands (Docker, simulators, package managers) in sections set to Trash: they stay permanent.
    public var permanentCommands: [CleanupItem]
    /// Per section, in display order.
    public var sections: [SectionPlan]

    public init(items: [CleanupItem], settings: Settings, scope: Scope = .selection) {
        let items = items.filter(Selection.isSelectable)
        func goesToTrash(_ item: CleanupItem) -> Bool {
            (item.action?.canUseTrash ?? false) && settings.deletionMode(for: item.section) == .trash
        }
        self.scope = scope
        self.items = items
        totalBytes = items.reduce(0) { $0 + $1.bytes }
        dataLossItems = items.filter { $0.risk == .dataLoss }
        let trashed = items.filter(goesToTrash)
        trashItemCount = trashed.count
        trashBytes = trashed.reduce(0) { $0 + $1.bytes }
        permanentBytes = totalBytes - trashBytes
        permanentCommands = items.filter { item in
            if case .command? = item.action { return settings.deletionMode(for: item.section) == .trash }
            return false
        }
        sections = SectionID.allCases.compactMap { section in
            let inSection = items.filter { $0.section == section }
            guard !inSection.isEmpty else { return nil }
            return SectionPlan(section: section, mode: settings.deletionMode(for: section),
                               itemCount: inSection.count, bytes: inSection.reduce(0) { $0 + $1.bytes })
        }
    }

    public var itemCount: Int { items.count }
    public var dataLossCount: Int { dataLossItems.count }
    public var usesTrash: Bool { trashItemCount > 0 }
    public var isEmpty: Bool { items.isEmpty }

    public var kind: Kind {
        if trashItemCount == 0 { return .delete }
        return trashItemCount == items.count ? .trash : .mixed
    }

    /// "Delete 31.2 GB?", "Move 31.2 GB to the Trash?", "Clean 31.2 GB?" (mixed);
    /// Quick Clean adds "of caches and build output".
    public var title: String {
        let size = ByteFormat.string(totalBytes)
        let what = scope == .quickClean ? "\(size) of caches and build output" : size
        switch kind {
        case .delete: return "Delete \(what)?"
        case .trash: return "Move \(what) to the Trash?"
        case .mixed: return "Clean \(what)?"
        }
    }

    public var message: String {
        let count = itemCount == 1 ? "1 item" : "\(itemCount) items"
        switch kind {
        case .delete:
            return "\(count) will be deleted right away. This can't be undone."
        case .trash:
            return "\(count) will be moved to the Trash. Space is freed when you empty the Trash."
        case .mixed:
            return "\(ByteFormat.string(trashBytes)) will be moved to the Trash and \(ByteFormat.string(permanentBytes)) deleted permanently (\(count))."
        }
    }

    /// Label for the destructive button.
    public var confirmButtonTitle: String {
        switch kind {
        case .delete: return "Delete"
        case .trash: return "Move to Trash"
        case .mixed: return "Clean"
        }
    }
}
