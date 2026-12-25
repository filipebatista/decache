import Foundation
import Testing
@testable import DecacheCore
@testable import DecacheAppModel
import DecacheTestSupport

@Suite("AppModel")
@MainActor
struct AppModelTests {

    // MARK: Scan + selection

    @Test func scanFillsSectionsAndSelectsDefaults() async throws {
        let home = TempHome()
        let fx = Fixture(scanners: Sample.scanners(home), home: home)
        let model = fx.model()
        #expect(model.phase == .idle)
        await model.scan()

        #expect(model.phase == .reviewing)
        #expect(model.sections.map(\.section) == [.gradleVersions, .worktrees, .projectBuilds, .packageCaches, .docker])
        let byTitle = Dictionary(uniqueKeysWithValues: model.allItems.map { ($0.title, $0) })
        let app = try #require(byTitle["app/build"])
        let wt = try #require(byTitle["app-wt"])
        let kept = try #require(byTitle["active/build"])
        let blocked = try #require(byTitle["gradle-7.0"])
        let info = try #require(byTitle["Volumes"])
        let caches = try #require(byTitle["caches 8.0"])

        #expect(model.isSelected(app))
        #expect(model.isSelected(caches))         // rebuild cost is still pre-selected
        #expect(!model.isSelected(wt))            // data loss is never pre-selected
        #expect(!model.isSelected(kept))
        #expect(!model.isSelected(blocked))
        #expect(!model.isSelected(info))

        // Blocked / kept / info can't be selected at all.
        model.setSelected(blocked, true)
        model.setSelected(info, true)
        model.setSelected(kept, true)
        #expect(!model.isSelected(blocked) && !model.isSelected(info) && !model.isSelected(kept))
        model.setAllSelected(true, in: .gradleVersions)
        #expect(!model.isSelected(blocked))
        #expect(model.selectionState(in: .gradleVersions) == .unavailable)
        #expect(model.gradleDaemonsBlocking)
    }

    @Test func totalsAndPerSectionSelection() async throws {
        let home = TempHome()
        let model = Fixture(scanners: Sample.scanners(home), home: home).model()
        await model.scan()

        let builds = try #require(model.section(.projectBuilds))
        #expect(builds.candidateBytes > 90 * 1024)  // measured by the engine
        #expect(model.selectedBytes(in: .projectBuilds) == builds.candidateBytes)
        #expect(model.selectionState(in: .projectBuilds) == .all)

        let expected = model.allItems.filter { model.isSelected($0) }.reduce(0) { $0 + $1.bytes }
        #expect(model.selectedBytes == expected)

        model.setAllSelected(false, in: .projectBuilds)
        #expect(model.selectedBytes(in: .projectBuilds) == 0)
        #expect(model.selectionState(in: .projectBuilds) == .none)
        #expect(model.selectedBytes == expected - builds.candidateBytes)

        let app = try #require(model.allItems.first { $0.title == "app/build" })
        model.toggle(app)
        #expect(model.selectionState(in: .projectBuilds) == .some)
        #expect(model.largestSectionBytes >= builds.candidateBytes)
    }

    @Test func dataLossItemsAreCounted() async throws {
        let home = TempHome()
        let model = Fixture(scanners: Sample.scanners(home), home: home).model()
        await model.scan()
        #expect(model.selectedDataLossItems.isEmpty)
        model.setAllSelected(true, in: .worktrees)
        #expect(model.selectedDataLossItems.map(\.title) == ["app-wt"])
        model.requestClean()
        #expect(model.confirmation?.dataLossCount == 1)
    }

    @Test func cancelScanReturnsToIdle() async {
        let home = TempHome()
        let base = Fixture(scanners: [], home: home)
        let slow = EngineServices(
            scan: { _, _, _ in
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                return ScanReport(sections: [], freeSpaceBefore: nil, gradleDaemonsRunning: false, finishedAt: Date())
            },
            execute: base.environment.services.execute,
            sectionCount: { _ in 11 }, freeSpace: { nil }, runner: base.runner)
        var env = base.environment
        env.services = slow
        let model = AppModel(environment: env)
        model.startScan()
        #expect(model.phase == .scanning)
        #expect(model.menuBarStatus(now: Date()).scanning == "Scanning… (0 of 11 sections)")
        model.cancelScan()
        #expect(model.phase == .idle)
        #expect(model.sections.isEmpty)
    }

    /// Cancel Scan also stops the work, whether the scan came from the window or the weekly schedule.
    @Test(arguments: [true, false]) func cancelScanCancelsTheWork(inBackground: Bool) async {
        let base = Fixture(scanners: [])
        let (stopped, continuation) = AsyncStream<Bool>.makeStream()
        var env = base.environment
        env.services = EngineServices(
            scan: { _, _, _ in
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                continuation.yield(Task.isCancelled)
                return ScanReport(sections: [], freeSpaceBefore: nil, gradleDaemonsRunning: false, finishedAt: Date())
            },
            execute: base.environment.services.execute,
            sectionCount: { _ in 11 }, freeSpace: { nil }, runner: base.runner)
        let model = AppModel(environment: env)
        let background = inBackground ? Task { await model.runBackgroundScan() } : nil
        if !inBackground { model.startScan() }
        while model.phase != .scanning { await Task.yield() }
        model.cancelScan()
        var results = stopped.makeAsyncIterator()
        #expect(await results.next() == true)
        #expect(await background?.value == nil)
        #expect(model.phase == .idle)
    }

    // MARK: Execution

    @Test func cleanDeletesSelectedItemsAndLogsHistory() async throws {
        let home = TempHome()
        let fx = Fixture(scanners: Sample.scanners(home), home: home)
        fx.runner.on("npm")
        let model = fx.model()
        await model.scan()
        model.requestClean()
        #expect(model.phase == .confirming)
        let confirmation = try #require(model.confirmation)
        #expect(confirmation.kind == .delete)
        #expect(confirmation.title == "Delete \(ByteFormat.string(model.selectedBytes))?")

        await model.clean()
        #expect(model.phase == .done)
        let summary = try #require(model.summary)
        #expect(summary.failures.isEmpty)
        #expect(summary.results.count == 4)  // app, lib, caches, npm
        #expect(summary.trashedBytes == 0)
        #expect(summary.freedBytes > 100 * 1024)
        #expect(!home.exists("Projects/app/build"))
        #expect(!home.exists("Projects/lib/build"))
        #expect(!home.exists(".gradle/caches/8.0"))
        #expect(home.exists("Projects/app-wt"))                    // data loss, not selected
        #expect(home.exists(".gradle/wrapper/dists/gradle-7.0"))   // blocked
        #expect(fx.runner.calls(to: "npm") == [["cache", "clean", "--force"]])
        #expect(model.progress?.completed == 4)

        let log = try #require(HistoryLog(url: fx.environment.historyURL).read())
        #expect(log.contains("mode: Delete"))
        #expect(log.contains("deleted"))
        #expect(log.contains(home.at("Projects/app/build").path))
        #expect(log.contains("ran"))
        #expect(log.contains("Freed \(ByteFormat.string(summary.freedBytes))"))

        // Results dismissed: cleaned items disappear, the rest stays.
        model.dismissResults()
        #expect(model.phase == .reviewing)
        #expect(model.allItems.contains { $0.title == "app-wt" })
        #expect(!model.allItems.contains { $0.title == "app/build" })
        #expect(model.state.lastCleanDate == fx.clock.now)
    }

    @Test func trashModeMovesItemsToTheTrash() async throws {
        let home = TempHome()
        let fx = Fixture(scanners: Sample.scanners(home), home: home)
        fx.runner.on("npm")
        let model = fx.model()
        var s = model.settings
        s.deletionMode = .trash
        s.deletionOverrides[.packageCaches] = .delete
        model.settings = s
        await model.scan()
        model.setAllSelected(false, in: .packageCaches)
        model.requestClean()
        #expect(model.confirmation?.kind == .trash)
        #expect(model.confirmation?.title.hasPrefix("Move ") == true)
        await model.clean()

        let summary = try #require(model.summary)
        #expect(summary.freedBytes == 0)
        #expect(summary.trashedBytes > 90 * 1024)
        #expect(summary.results.allSatisfy { if case .trashed = $0.outcome { return true }; return false })
        #expect(!home.exists("Projects/app/build"))
        #if !os(macOS)
        #expect(home.exists(".Trash/app build") || home.exists(".Trash/Projects build"))
        #endif
        #expect(model.menuBarStatus(now: fx.clock.now).canOpenTrash)
        let log = try #require(HistoryLog(url: fx.environment.historyURL).read())
        #expect(log.contains("mode: Trash (overrides: Package manager caches → Delete)"))
        #expect(log.contains("trashed"))
    }

    // MARK: Confirmation summary

    @Test func confirmationSummaryHonoursTrashOverrides() {
        let a = CleanupItem.removal(.projectBuilds, path: URL(fileURLWithPath: "/p/a/build"), detail: "", bytes: 1_000)
        let wt = CleanupItem.removal(.worktrees, path: URL(fileURLWithPath: "/p/wt"), detail: "", bytes: 2_000, risk: .dataLoss)
        let cmd = CleanupItem(section: .packageCaches, title: "npm", detail: "", bytes: 4_000, disposition: .remove,
                              action: .command(executable: "npm", arguments: ["cache", "clean"]))
        let info = CleanupItem(section: .docker, title: "volumes", detail: "", bytes: 99, disposition: .info)

        var s = Settings()
        s.deletionMode = .delete
        s.deletionOverrides[.worktrees] = .trash
        s.deletionOverrides[.packageCaches] = .trash
        let mixed = ConfirmationSummary(items: [a, wt, cmd, info], settings: s)
        #expect(mixed.itemCount == 3)              // info is never part of a run
        #expect(mixed.totalBytes == 7_000)
        #expect(mixed.trashBytes == 2_000)         // only the worktree; commands can't use the Trash
        #expect(mixed.permanentBytes == 5_000)
        #expect(mixed.permanentCommands.map(\.title) == ["npm"])
        #expect(mixed.dataLossCount == 1)
        #expect(mixed.kind == .mixed)
        #expect(mixed.usesTrash)
        #expect(mixed.title == "Clean 7 KB?")
        #expect(mixed.sections.map(\.section) == [.worktrees, .projectBuilds, .packageCaches])
        #expect(mixed.sections.first { $0.section == .worktrees }?.mode == .trash)
        #expect(mixed.sections.first { $0.section == .projectBuilds }?.mode == .delete)

        var t = Settings()
        t.deletionMode = .trash
        let allTrash = ConfirmationSummary(items: [a, wt], settings: t)
        #expect(allTrash.kind == .trash)
        #expect(allTrash.title == "Move 3 KB to the Trash?")
        #expect(allTrash.permanentCommands.isEmpty)

        let delete = ConfirmationSummary(items: [a, cmd], settings: Settings())
        #expect(delete.kind == .delete)
        #expect(delete.title == "Delete 5 KB?")
        #expect(delete.permanentCommands.isEmpty)   // not in Trash mode: nothing "permanent even in Trash"

        let quick = ConfirmationSummary(items: [a], settings: Settings(), scope: .quickClean)
        #expect(quick.title == "Delete 1000 KB of caches and build output?" || quick.title.hasPrefix("Delete "))
        #expect(quick.title.hasSuffix("of caches and build output?"))
    }

    // MARK: Persistence

    @Test func settingsAndPreferencesRoundTrip() {
        let fx = Fixture(scanners: [])
        let model = fx.model()
        var s = model.settings
        s.keepIDEs = 5
        s.deletionMode = .trash
        s.deletionOverrides[.docker] = .delete
        s.enabledSections.remove(.docker)
        s.weeklyScan = true
        model.settings = s
        var p = model.preferences
        p.showInDock = false
        p.showFreeSpaceInMenuBar = false
        model.preferences = p
        model.addProjectRoots([fx.home.at("Work/Android"), URL(fileURLWithPath: "/Volumes/Data/src")])
        model.removeProjectRoot("~/StudioProjects")

        let reloaded = fx.model()
        #expect(reloaded.settings == model.settings)
        #expect(reloaded.settings.keepIDEs == 5)
        #expect(reloaded.settings.deletionMode(for: .docker) == .delete)
        #expect(reloaded.settings.projectRoots.contains("~/Work/Android"))
        #expect(reloaded.settings.projectRoots.contains("/Volumes/Data/src"))
        #expect(!reloaded.settings.projectRoots.contains("~/StudioProjects"))
        #expect(reloaded.preferences == p)
        #expect(reloaded.preferences.activationPolicy == .accessory)
        #expect(reloaded.warnings.isEmpty)
    }

    @Test func corruptSettingsFallBackToDefaults() throws {
        let fx = Fixture(scanners: [])
        fx.home.file("Support/settings.json", contents: "{ this is not json")
        fx.home.file("Support/preferences.json", contents: "garbage")
        let model = fx.model()
        #expect(model.settings == Settings())
        #expect(model.preferences == AppPreferences())
        #expect(model.warnings.count == 1)
        #expect(fx.home.exists("Support/settings.json.corrupt"))
        // Saving works again afterwards.
        model.settings.keepIDEs = 4
        #expect(fx.model().settings.keepIDEs == 4)
    }

    @Test func preferencesActivationPolicy() throws {
        var p = AppPreferences()
        #expect(p.activationPolicy == .regular)
        #expect(!p.terminatesAfterLastWindowClosed)
        p.showInDock = false
        #expect(p.activationPolicy == .accessory)
        p.menuBarModeEnabled = false              // no menu bar → the Dock icon must stay
        #expect(p.activationPolicy == .regular)
        #expect(p.terminatesAfterLastWindowClosed)
        let partial = try JSONDecoder().decode(AppPreferences.self, from: Data(#"{"showInDock": false}"#.utf8))
        #expect(partial.showInDock == false)
        #expect(partial.menuBarModeEnabled)
    }

    // MARK: Weekly scan / low space

    @Test func weeklyScanLogic() async {
        let home = TempHome()
        let fx = Fixture(scanners: Sample.scanners(home), freeSpace: 5 * 1_000_000_000, home: home)
        let model = fx.model()
        let now = fx.clock.now
        #expect(!model.shouldRunWeeklyScan(now: now))          // off by default
        model.settings.weeklyScan = true
        #expect(model.shouldRunWeeklyScan(now: now))           // never scanned

        let result = await model.runBackgroundScan()
        #expect(model.phase == .reviewing)                     // idle → results loaded for review
        #expect(model.state.lastScanDate == now)
        #expect(result?.isLowOnSpace == true)                  // 5 GB < 20 GB default
        #expect(result?.notificationBody?.contains("5.0 GB free") == true)
        #expect(!model.shouldRunWeeklyScan(now: now.addingTimeInterval(3 * 86_400)))
        #expect(model.shouldRunWeeklyScan(now: now.addingTimeInterval(7 * 86_400 + 1)))

        // Persisted across launches.
        let relaunched = fx.model()
        #expect(relaunched.state.lastScanDate == now)
        #expect(!relaunched.shouldRunWeeklyScan(now: now.addingTimeInterval(86_400)))

        // A background scan while reviewing doesn't disturb the window.
        fx.clock.advance(hours: 200)
        let before = model.sections.count
        _ = await model.runBackgroundScan()
        #expect(model.phase == .reviewing)
        #expect(model.sections.count == before)
        #expect(model.state.lastScanDate == fx.clock.now)
    }

    @Test func lowSpaceThreshold() {
        let gb: Int64 = 1_000_000_000
        #expect(FreeSpaceText.isLow(19 * gb, thresholdGB: 20))
        #expect(!FreeSpaceText.isLow(21 * gb, thresholdGB: 20))
        #expect(!FreeSpaceText.isLow(nil, thresholdGB: 20))
        #expect(!FreeSpaceText.isLow(1, thresholdGB: 0))
        #expect(FreeSpaceText.short(46 * gb + gb / 4) == "46 GB")
        #expect(FreeSpaceText.short(512_000_000) == "512 MB")
    }

    // MARK: History log

    @Test func historyLogEntryContents() throws {
        let home = TempHome()
        let log = HistoryLog(url: home.at("Logs/history.log"))
        let a = CleanupItem.removal(.projectBuilds, path: home.at("Projects/app/build"), title: "app/build",
                                    detail: "idle 40 days", bytes: 2 * 1_000_000_000)
        let b = CleanupItem.removal(.worktrees, path: home.at("Projects/wt"), title: "wt", detail: "", bytes: 1024 * 1024)
        let c = CleanupItem.removal(.xcode, path: home.at("DD"), title: "DerivedData", detail: "", bytes: 10)
        let d = CleanupItem.removal(.xcode, path: home.at("gone"), title: "gone", detail: "", bytes: 10)
        let summary = ExecutionSummary.make([
            ItemResult(item: a, outcome: .deleted, notes: []),
            ItemResult(item: b, outcome: .trashed(nil), notes: ["HEAD saved as branch backup/wt"]),
            ItemResult(item: c, outcome: .failed("could not delete: Operation not permitted"), notes: []),
            ItemResult(item: d, outcome: .skipped("already gone"), notes: []),
        ], freed: a.bytes, trashed: b.bytes, cancelled: true)
        var settings = Settings()
        settings.deletionMode = .trash
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let entry = HistoryLog.entry(for: summary, settings: settings, date: date,
                                     freeSpaceBefore: 10 * 1_000_000_000, freeSpaceAfter: 12 * 1_000_000_000,
                                     timeZone: TimeZone(identifier: "UTC") ?? .current)
        #expect(entry.hasPrefix("=== 2027-01-15 08:00:00 Z · mode: Trash ==="))
        #expect(entry.contains("deleted     2.0 GB  [Project build output] app/build (idle 40 days)"))
        #expect(entry.contains("trashed"))
        #expect(entry.contains("note: HEAD saved as branch backup/wt"))
        #expect(entry.contains("FAILED"))
        #expect(entry.contains("— could not delete: Operation not permitted"))
        #expect(entry.contains("skipped"))
        #expect(entry.contains("Freed 2.0 GB · moved to the Trash 1 MB · 1 failed · 1 skipped · cancelled"))
        #expect(entry.contains("Free space: 10.0 GB → 12.0 GB"))

        try log.append(entry)
        try log.append("second\n")
        let text = try #require(log.read())
        #expect(text.hasPrefix("=== 2027"))
        #expect(text.hasSuffix("second\n"))

        let model = Fixture(scanners: []).model()
        #expect(!model.needsFullDiskAccess)
        #expect(PermissionHint.suggestsFullDiskAccess(sections: [], summary: summary))
        #expect(PermissionHint.suggestsFullDiskAccess("ls: Library/Mail: Operation not permitted"))
        #expect(!PermissionHint.suggestsFullDiskAccess("Docker isn't running"))
    }

    // MARK: Progress

    @Test func progressAccumulates() {
        let a = CleanupItem.removal(.xcode, path: URL(fileURLWithPath: "/a"), detail: "", bytes: 100)
        let b = CleanupItem.removal(.xcode, path: URL(fileURLWithPath: "/b"), detail: "", bytes: 50)
        var p = ExecutionProgress(total: 2, totalBytes: 150)
        p.apply(.started(a, index: 0, total: 2))
        #expect(p.currentItem == a)
        #expect(p.positionText == "Item 1 of 2")
        p.apply(.finished(ItemResult(item: a, outcome: .deleted, notes: [])))
        p.apply(.started(b, index: 1, total: 2))
        p.apply(.finished(ItemResult(item: b, outcome: .failed("x"), notes: [])))
        #expect(p.completed == 2)
        #expect(p.bytesDone == 100)
        #expect(p.fraction == 1)
    }
}

@Suite("Results layout")
struct ResultsLayoutTests {
    static func sample() -> [SectionResult] {
        [
            SectionResult(section: .gradleIDEs, items: [
                CleanupItem.kept(.gradleIDEs, path: nil, title: "ideaIC-2026", detail: "newest", bytes: 4_000),
            ], notes: [], duration: 0),
            SectionResult(section: .docker, items: [
                CleanupItem.removal(.docker, path: URL(fileURLWithPath: "/tmp/docker"), title: "Build cache", detail: "prune", bytes: 9_000),
            ], notes: [], duration: 0),
            SectionResult(section: .projectBuilds, items: [
                CleanupItem.kept(.projectBuilds, path: nil, title: "active", detail: "active project", bytes: 100),
                CleanupItem.removal(.projectBuilds, path: URL(fileURLWithPath: "/tmp/build"), detail: "idle", bytes: 500),
            ], notes: [], duration: 0),
        ]
    }

    @Test("sections with something to clean come first, largest first")
    func sectionOrder() {
        let ordered = ResultsLayout.orderedSections(Self.sample()).map(\.section)
        #expect(ordered == [.docker, .projectBuilds, .gradleIDEs])
    }

    @Test("candidates come first and kept rows are separated")
    func itemSplit() {
        for section in Self.sample() {
            let parts = ResultsLayout.split(section)
            #expect(parts.visible.allSatisfy { $0.disposition != .keep })
            #expect(parts.kept.allSatisfy { $0.disposition == .keep })
            #expect(parts.visible.count + parts.kept.count == section.items.count)
        }
    }
}
