import Foundation
import Testing
@testable import DecacheCore
@testable import DecacheAppModel
import DecacheTestSupport

@Suite("First-run welcome and inline delete")
@MainActor
struct WelcomeAndInlineDeleteTests {

    // MARK: Welcome

    @Test func nothingCanBeCleanedBeforeTheChoice() async {
        let home = TempHome()
        let model = Fixture(scanners: Sample.scanners(home), home: home, welcomed: false).model()
        #expect(model.needsWelcome)
        await model.scan()
        #expect(!model.selectedItems.isEmpty)
        #expect(!model.canClean)
        model.requestClean()
        #expect(model.phase == .reviewing)          // did not move to the confirmation sheet
        #expect(model.quickCleanSummary(now: Date()) == nil)
    }

    @Test func choosingSavesTheModeAndUnlocksCleaning() async throws {
        let home = TempHome()
        let fx = Fixture(scanners: Sample.scanners(home), home: home, welcomed: false)
        let model = fx.model()
        model.chooseDeletionMode(.trash)
        #expect(!model.needsWelcome)
        #expect(model.settings.deletionMode == .trash)
        await model.scan()
        #expect(model.canClean)

        // A second launch: the choice and the mode are remembered.
        let again = fx.model()
        #expect(!again.needsWelcome)
        #expect(again.settings.deletionMode == .trash)
    }

    @Test func choosingDeleteIsRememberedToo() {
        let home = TempHome()
        let fx = Fixture(scanners: [], home: home, welcomed: false)
        let model = fx.model()
        model.chooseDeletionMode(.delete)
        #expect(fx.model().settings.deletionMode == .delete)
        #expect(!fx.model().needsWelcome)
    }

    @Test func olderPreferencesFilesCountAsNotYetWelcomed() throws {
        let data = Data("{\"menuBarModeEnabled\":true,\"showInDock\":true}".utf8)
        let prefs = try JSONDecoder().decode(AppPreferences.self, from: data)
        #expect(prefs.hasChosenDeletionMode == false)
    }

    // MARK: Inline delete

    @Test func deleteNowRemovesOnlyThatItem() async throws {
        let home = TempHome()
        let fx = Fixture(scanners: Sample.scanners(home), home: home)
        fx.runner.on("npm")
        let model = fx.model()
        await model.scan()
        let npm = try #require(model.allItems.first { $0.title == "npm cache" })   // a command: always permanent

        await model.deleteNowAndWait(npm)

        #expect(model.phase == .done)
        let summary = try #require(model.summary)
        #expect(summary.results.map(\.id) == [npm.id])
        #expect(fx.runner.calls(to: "npm") == [["cache", "clean", "--force"]])
        // Everything else that was selected is untouched.
        #expect(home.exists("Projects/app/build"))
        #expect(home.exists(".gradle/caches/8.0"))
    }

    @Test func deleteNowIsRefusedForItemsThatGoToTheTrash() async throws {
        let home = TempHome()
        let fx = Fixture(scanners: Sample.scanners(home), home: home)
        let model = fx.model()
        model.chooseDeletionMode(.trash)
        await model.scan()
        let build = try #require(model.allItems.first { $0.title == "app/build" })   // a folder: Trash is possible

        await model.deleteNowAndWait(build)

        #expect(model.phase == .reviewing)           // nothing ran; such rows go through the normal flow
        #expect(home.exists("Projects/app/build"))
    }

    @Test func deleteNowIsRefusedForKeptBlockedAndInfoRows() async throws {
        let home = TempHome()
        let model = Fixture(scanners: Sample.scanners(home), home: home).model()
        await model.scan()
        for title in ["active/build", "gradle-7.0", "Volumes"] {
            let item = try #require(model.allItems.first { $0.title == title })
            await model.deleteNowAndWait(item)
            #expect(model.phase == .reviewing)
        }
    }

    @Test func deleteNowWorksOnADataLossFolderWhenTheSectionDeletesRightAway() async throws {
        let home = TempHome()
        let fx = Fixture(scanners: Sample.scanners(home), home: home)
        let model = fx.model()
        model.chooseDeletionMode(.delete)
        await model.scan()
        let worktree = try #require(model.allItems.first { $0.title == "app-wt" })   // data loss, not pre-selected
        #expect(!model.isSelected(worktree))

        await model.deleteNowAndWait(worktree)

        #expect(model.phase == .done)
        #expect(!home.exists("Projects/app-wt"))
        #expect(home.exists("Projects/app/build"))   // selected items were not part of this run
    }

    @Test func theWelcomeChoiceClearsOlderPerSectionOverrides() {
        let home = TempHome()
        let model = Fixture(scanners: [], home: home, welcomed: false).model()
        var s = model.settings
        s.deletionOverrides[.androidSDK] = .delete
        model.settings = s
        model.chooseDeletionMode(.trash)
        #expect(model.settings.deletionMode(for: .androidSDK) == .trash)
    }
}
