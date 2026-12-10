import Foundation
import Testing
@testable import DecacheCore
@testable import DecacheAppModel
import DecacheTestSupport

@Suite("Menu bar")
@MainActor
struct MenuBarTests {
    let gb: Int64 = 1_000_000_000

    @Test func iconSwitchesWhenLowOnSpace() {
        let fx = Fixture(scanners: [], freeSpace: 46 * gb + gb / 5)
        let model = fx.model()
        model.refreshFreeSpace()
        var status = model.menuBarStatus(now: fx.clock.now)
        #expect(status.icon == .normal)
        #expect(status.icon.rawValue == "internaldrive")
        #expect(status.header == "46.2 GB free")
        #expect(status.label == "46 GB")
        #expect(status.lastScan == "Not scanned yet")
        #expect(!status.canQuickClean && !status.canStopDaemons && !status.canOpenTrash && !status.canReview)

        model.settings.lowSpaceWarningGB = 50
        status = model.menuBarStatus(now: fx.clock.now)
        #expect(status.icon == .lowSpace)
        #expect(status.icon.rawValue == "exclamationmark.triangle")
        #expect(status.header == "46.2 GB free · low space")

        model.preferences.showFreeSpaceInMenuBar = false
        #expect(model.menuBarStatus(now: fx.clock.now).label == nil)
    }

    @Test func lastScanTextUsesInjectedClock() async {
        let home = TempHome()
        let fx = Fixture(scanners: Sample.scanners(home), freeSpace: 100 * gb, home: home)
        let model = fx.model()
        await model.scan()
        let bytes = ByteFormat.string(model.candidateBytes)
        #expect(model.menuBarStatus(now: fx.clock.now).lastScan == "\(bytes) can be freed · scanned just now")
        let later = fx.clock.now.addingTimeInterval(2 * 3600 + 120)
        #expect(model.menuBarStatus(now: later).lastScan == "\(bytes) can be freed · scanned 2 h ago")
        #expect(model.menuBarStatus(now: later).canReview)

        // After a relaunch the saved summary is used.
        let relaunched = fx.model()
        #expect(relaunched.menuBarStatus(now: later).lastScan == "\(bytes) can be freed · scanned 2 h ago")
        #expect(!relaunched.menuBarStatus(now: later).canQuickClean)   // no results loaded in this session

        #expect(RelativeTime.string(from: fx.clock.now, to: fx.clock.now.addingTimeInterval(5 * 60)) == "5 min ago")
        #expect(RelativeTime.string(from: fx.clock.now, to: fx.clock.now.addingTimeInterval(3 * 86_400)) == "3 d ago")
    }

    @Test func quickCleanOnlyTakesNoRiskCandidates() async throws {
        let home = TempHome()
        let fx = Fixture(scanners: Sample.scanners(home), home: home)
        fx.runner.on("npm")
        let model = fx.model()
        await model.scan()

        let titles = Set(model.quickCleanItems.map(\.title))
        #expect(titles == ["app/build", "lib/build", "npm cache"])
        // Excluded: caches 8.0 (rebuild cost), app-wt (data loss), gradle-7.0 (blocked), Volumes (info), kept.
        let status = model.menuBarStatus(now: fx.clock.now)
        #expect(status.canQuickClean)
        #expect(status.quickCleanBytes == model.quickCleanItems.reduce(0) { $0 + $1.bytes })
        #expect(status.quickCleanTitle == "Quick Clean (\(ByteFormat.string(status.quickCleanBytes)))…")

        let summary = try #require(model.quickCleanSummary(now: fx.clock.now))
        #expect(summary.title == "Delete \(ByteFormat.string(summary.totalBytes)) of caches and build output?")
        model.settings.deletionMode = .trash
        #expect(model.quickCleanSummary(now: fx.clock.now)?.kind == .mixed)   // npm stays permanent
        model.settings.deletionMode = .delete

        // A stale scan disables Quick Clean.
        #expect(model.quickCleanSummary(now: fx.clock.now.addingTimeInterval(25 * 3600)) == nil)

        // The user's own selection doesn't matter for Quick Clean, and it never touches risky items.
        model.setAllSelected(true, in: .worktrees)
        await model.quickClean()
        #expect(model.phase == .done)
        #expect(model.lastRunWasQuickClean)
        #expect(model.summary?.results.count == 3)
        #expect(!home.exists("Projects/app/build"))
        #expect(home.exists("Projects/app-wt"))
        #expect(home.exists(".gradle/caches/8.0"))
        #expect(home.exists(".gradle/wrapper/dists/gradle-7.0"))
    }

    @Test func quickCleanUnavailableWithoutCandidates() async {
        let home = TempHome()
        let fx = Fixture(scanners: [FakeScanner(section: .worktrees) { _ in
            ScanOutput(items: [.removal(.worktrees, path: home.at("wt"), detail: "", bytes: 10, risk: .dataLoss)])
        }], home: home)
        let model = fx.model()
        await model.scan()
        #expect(model.quickCleanItems.isEmpty)
        #expect(!model.menuBarStatus(now: fx.clock.now).canQuickClean)
        await model.quickClean()
        #expect(model.phase == .reviewing)
    }

    @Test func stopDaemonsIssuesPkill() async {
        let home = TempHome()
        let runner = FakeProcessRunner()
        runner.on("pkill", status: 0)
        let fx = Fixture(scanners: Sample.scanners(home), home: home, runner: runner)
        let model = fx.model()
        await model.scan()
        #expect(model.menuBarStatus(now: fx.clock.now).canStopDaemons)   // a blocked Gradle item

        #expect(await model.stopGradleDaemons())
        #expect(runner.calls(to: "pkill") == [["-f", "GradleDaemon|KotlinCompileDaemon"]])
        #expect(!model.menuBarStatus(now: fx.clock.now).canStopDaemons)
        #expect(!model.gradleDaemonsBlocking)

        // Rescanning clears the "stopped" flag (the fake scanner still reports a blocked item).
        await model.scan()
        #expect(model.canStopDaemons)
    }

    @Test func stopDaemonsReportsFailure() async {
        let runner = FakeProcessRunner()
        runner.on("pkill", status: 3, stderr: "boom")
        let model = Fixture(scanners: [], runner: runner).model()
        #expect(await model.stopGradleDaemons() == false)
        #expect(model.warnings.contains { $0.contains("boom") })

        let missing = Fixture(scanners: []).model()   // pkill not installed in the fake
        #expect(await missing.stopGradleDaemons() == false)
    }
}
