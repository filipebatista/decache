import Foundation
import Testing
@testable import DecacheCore
@testable import DecacheAppModel

@Suite("ActionBarText")
struct ActionBarTextTests {
    let url = URL(fileURLWithPath: "/tmp/x")
    var trashing: Settings { var s = Settings(); s.deletionMode = .trash; return s }

    func file(_ bytes: Int64) -> CleanupItem { .removal(.projectBuilds, path: url, detail: "d", bytes: bytes) }
    func command() -> CleanupItem {
        CleanupItem(section: .docker, title: "prune", detail: "d", bytes: 5, disposition: .remove,
                    action: .command(executable: "docker", arguments: ["builder", "prune"]))
    }

    @Test func nothingSelected() {
        #expect(ActionBarText.buttonTitle(for: [], settings: trashing) == "Clean…")
        #expect(ActionBarText.note(for: [], settings: trashing) == nil)
    }

    @Test func everythingCanBePutBack() {
        let items = [file(1_000_000), file(2_000_000)]
        #expect(ActionBarText.buttonTitle(for: items, settings: trashing) == "Move \(ByteFormat.string(3_000_000)) to Trash")
        #expect(ActionBarText.note(for: items, settings: trashing) == "Put Back works from the Trash.")
    }

    @Test func oneCommandMakesItIrreversible() {
        let items = [file(1_000), command()]
        #expect(ActionBarText.buttonTitle(for: items, settings: trashing) == "Review and delete")
        #expect(ActionBarText.note(for: items, settings: trashing) == "1 item skips the Trash. No undo.")
    }

    @Test func deleteModeMakesEverythingPermanent() {
        var s = Settings(); s.deletionMode = .delete
        let items = [file(1_000), file(2_000)]
        #expect(ActionBarText.buttonTitle(for: items, settings: s) == "Review and delete")
        #expect(ActionBarText.note(for: items, settings: s) == "Deleted for good. No undo.")
    }
}
