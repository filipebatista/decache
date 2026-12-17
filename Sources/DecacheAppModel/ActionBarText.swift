import Foundation
import DecacheCore

/// The words on the one primary button and the line next to it. The button says what will happen:
/// everything goes to the Trash, or something is permanent and needs a second look first.
public enum ActionBarText {
    public static func isAllTrash(_ items: [CleanupItem], settings: Settings) -> Bool {
        !items.isEmpty && !items.contains { ItemPresentation.isPermanent($0, settings: settings) }
    }

    /// "Clean…" with nothing selected, "Move 128 MB to Trash", or "Review and delete".
    public static func buttonTitle(for items: [CleanupItem], settings: Settings) -> String {
        guard !items.isEmpty else { return "Clean…" }
        if isAllTrash(items, settings: settings) {
            return "Move \(ByteFormat.string(items.reduce(0) { $0 + $1.bytes })) to Trash"
        }
        return "Review and delete"
    }

    /// The line under the selection count. `nil` with nothing selected.
    public static func note(for items: [CleanupItem], settings: Settings) -> String? {
        guard !items.isEmpty else { return nil }
        let permanent = items.filter { ItemPresentation.isPermanent($0, settings: settings) }.count
        switch permanent {
        case 0: return "Put Back works from the Trash."
        case items.count: return "Deleted for good. No undo."
        case 1: return "1 item skips the Trash. No undo."
        default: return "\(permanent) items skip the Trash. No undo."
        }
    }
}
