import Foundation
import Testing
@testable import DecacheCore
@testable import DecacheAppModel
import DecacheTestSupport

@Suite("Pre-selection: only Safe items")
@MainActor
struct PreselectionTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func ago(_ days: Int) -> Date { now.addingTimeInterval(-Double(days) * 86_400) }
    private func url(_ name: String) -> URL { URL(fileURLWithPath: "/tmp/preselect/\(name)") }

    private func items() -> [CleanupItem] {
        [
            .removal(.gradleVersions, path: url("old"), title: "old", detail: "unused", bytes: 10, lastUsed: ago(90)),
            .removal(.gradleVersions, path: url("recent"), title: "recent", detail: "cache", bytes: 20, lastUsed: ago(2)),
            .removal(.androidDevices, path: url("emulator"), title: "emulator", detail: "device", bytes: 30, risk: .rebuildCost,
                     lastUsed: ago(90), holdsUserState: true),
            .removal(.worktrees, path: url("dirty"), title: "dirty", detail: "uncommitted", bytes: 40, risk: .dataLoss, lastUsed: ago(90)),
            .removal(.packageCaches, path: url("undated"), title: "undated", detail: "cache", bytes: 50),
        ]
    }

    @Test func onlySafeItemsAreTicked() {
        let all = items()
        let selection = Selection.defaults(for: all, now: now)
        let titles = Set(selection.selectedItems(in: all).map(\.title))
        #expect(titles == ["old", "undated"])   // recent = likely safe, emulator and dirty = review
    }

    @Test func quickCleanTakesOnlySafeNoRiskItems() {
        var all = items()
        all.append(.removal(.packageCaches, path: url("old rebuild"), title: "old rebuild", detail: "x", bytes: 60,
                            risk: .rebuildCost, lastUsed: ago(90)))
        let titles = Set(QuickClean.items(from: all, now: now).map(\.title))
        #expect(titles == ["old", "undated"])   // recent is not Safe yet; rebuild-cost never goes in Quick Clean
    }

    @Test func recentlyUsedItemsBecomeSafeWithTime() {
        let all = items()
        let later = now.addingTimeInterval(40 * 86_400)
        let titles = Set(Selection.defaults(for: all, now: later).selectedItems(in: all).map(\.title))
        #expect(titles.contains("recent"))
        #expect(!titles.contains("emulator"))
    }
}

@Suite("Quick Clean and old results")
@MainActor
struct QuickCleanFreshnessTests {
    /// A weekly scan that runs while old results are on screen refreshes the saved summary, not those results.
    @Test func aBackgroundScanDoesNotMakeOldResultsQuickCleanable() async {
        let home = TempHome()
        let fx = Fixture(scanners: Sample.scanners(home), home: home)
        let model = fx.model()
        await model.scan()
        #expect(model.quickCleanSummary(now: fx.clock.now) != nil)
        fx.clock.advance(hours: 24 * 8)
        #expect(model.quickCleanSummary(now: fx.clock.now) == nil)
        _ = await model.runBackgroundScan()
        #expect(model.quickCleanSummary(now: fx.clock.now) == nil)
    }

    /// After an unreadable settings file the deletion mode falls back to a default the user never picked.
    @Test func unreadableSettingsAskForTheDeletionModeAgain() {
        let fx = Fixture(scanners: [])
        fx.home.file("Support/settings.json", contents: "{ this is not json")
        #expect(fx.model().needsWelcome)
    }
}

@Suite("What Quick Clean leaves alone, and old results")
struct QuickCleanScopeTests {
    let now = Date(timeIntervalSince1970: 1_750_000_000)

    func command(_ section: SectionID, _ title: String) -> CleanupItem {
        CleanupItem(section: section, title: title, detail: "", bytes: 10, disposition: .remove,
                    action: .command(executable: "tool", arguments: []))
    }

    @Test func onlyCachesAndBuildOutput() {
        let worktree = URL(fileURLWithPath: "/Users/x/Projects/app/.worktrees/feat")
        let removal = WorktreeRemoval(repository: URL(fileURLWithPath: "/Users/x/Projects/app"), worktree: worktree,
                                      branch: "feat", locked: false, needsForce: false)
        let items = [
            CleanupItem(section: .worktrees, title: "worktree", detail: "", bytes: 10, disposition: .remove,
                        action: .removeWorktree(removal), path: worktree),
            command(.worktrees, "git worktree prune"),
            command(.packageCaches, "brew cleanup"),
            command(.xcode, "simctl delete unavailable"),
            command(.docker, "docker builder prune"),
            CleanupItem.removal(.projectBuilds, path: URL(fileURLWithPath: "/Users/x/Projects/app/build"), detail: ""),
        ]
        #expect(QuickClean.items(from: items, now: now).map(\.title) == ["docker builder prune", "build"])
    }

    @Test @MainActor func resultsOlderThanADayNeedANewScan() async throws {
        let home = TempHome()
        let fx = Fixture(scanners: Sample.scanners(home), home: home)
        let model = fx.model()
        await model.scan()
        #expect(model.canClean && !model.resultsExpired)

        fx.clock.advance(hours: 25)
        model.requestClean()                        // checked on request, even before the minute timer fires
        #expect(model.phase == .reviewing && model.resultsExpired && !model.canClean)
        await model.deleteNowAndWait(try #require(model.allItems.first { $0.title == "app/build" }))
        #expect(home.exists("Projects/app/build"))

        await model.scan()
        #expect(!model.resultsExpired && model.canClean)
        fx.clock.advance(hours: 25)
        model.refreshFreeSpace()
        #expect(model.resultsExpired)
    }
}
