import Foundation
import Testing
@testable import DecacheCore
import DecacheTestSupport

@Suite("Foundation")
struct FoundationTests {

    // MARK: FileSystem / sizes

    @Test func sizeMatchesAllocatedBlocks() {
        let home = TempHome()
        home.file("a/one", kb: 100)
        home.file("a/b/two", kb: 50)
        let size = SizeCalculator().allocatedSize(of: home.at("a"))
        #expect(size >= 150 * 1024)
        #expect(size < 200 * 1024)
        #expect(SizeCalculator().allocatedSize(of: home.at("missing")) == 0)
    }

    @Test func sizeDoesNotFollowSymlinks() throws {
        let home = TempHome()
        home.file("big/blob", kb: 500)
        home.dir("small")
        try FileManager.default.createSymbolicLink(at: home.at("small/link"), withDestinationURL: home.at("big"))
        #expect(SizeCalculator().allocatedSize(of: home.at("small")) < 100 * 1024)
    }

    @Test func parallelSizes() async {
        let home = TempHome()
        let urls = (0..<6).map { home.dir("d\($0)", kb: 10) }
        let sizes = await SizeCalculator().allocatedSizes(of: urls, maxConcurrency: 3)
        #expect(sizes.count == 6)
        #expect(sizes.values.allSatisfy { $0 >= 10 * 1024 })
    }

    @Test func globAndDates() {
        let home = TempHome()
        home.dir(".gradle/caches/8.14.3/transforms")
        home.dir(".gradle/caches/9.5.0/transforms")
        home.dir(".gradle/caches/modules-2")
        let fs = FileSystem(home: home.url)
        let found = fs.glob(home.at(".gradle"), "caches/*/transforms").map { $0.deletingLastPathComponent().lastPathComponent }
        #expect(found == ["8.14.3", "9.5.0"])
        home.age(".gradle/caches/8.14.3", days: 10)
        #expect(fs.modificationDate(home.at(".gradle/caches/8.14.3"))!.days(until: home.now) == 10)
    }

    @Test func trashFallbackUsesReadableUniqueNames() throws {
        let home = TempHome()
        let fs = FileSystem(home: home.url)
        home.dir("Projects/a/build", kb: 1)
        home.dir("Projects/b/build", kb: 1)
        let first = try fs.trash(home.at("Projects/a/build"), displayName: "app build")
        let second = try fs.trash(home.at("Projects/b/build"), displayName: "app build")
        #if !os(macOS)
        #expect(first?.lastPathComponent == "app build")
        #expect(second?.lastPathComponent == "app build 2")
        #endif
        #expect(!home.exists("Projects/a/build"))
        #expect(!home.exists("Projects/b/build"))
    }

    @Test func byteFormat() {
        #expect(ByteFormat.string(3_758_096_384) == "3.8 GB")
        #expect(ByteFormat.string(512_000_000) == "512 MB")
        #expect(ByteFormat.string(12_000) == "12 KB")
    }

    // MARK: Settings

    @Test func settingsDecodeToleratesMissingKeys() throws {
        let s = try JSONDecoder().decode(Settings.self, from: Data(#"{"keepIDEs": 3, "deletionMode": "trash"}"#.utf8))
        #expect(s.keepIDEs == 3)
        #expect(s.deletionMode == .trash)
        #expect(s.projectIdleDays == 30)
        var t = s
        t.deletionOverrides[.packageCaches] = .delete
        #expect(t.deletionMode(for: .packageCaches) == .delete)
        #expect(t.deletionMode(for: .worktrees) == .trash)
        let roundTrip = try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(t))
        #expect(roundTrip == t)
    }

    // MARK: Git

    @Test func parsesWorktreePorcelain() {
        let text = """
        worktree /repo
        HEAD 1111
        branch refs/heads/main

        worktree /repo/.worktrees/a
        HEAD 2222
        detached
        locked by an agent

        worktree /repo/.worktrees/gone
        HEAD 3333
        branch refs/heads/feature/x
        prunable gitdir file points to non-existent location

        """
        let e = GitClient.parseWorktreeList(text)
        #expect(e.count == 3)
        #expect(e[0].isMain && e[0].branch == "main")
        #expect(e[1].isDetached && e[1].isLocked && e[1].branch == nil && !e[1].isMain)
        #expect(e[2].branch == "feature/x" && e[2].isPrunable)
    }

    @Test func gitQueries() async {
        let home = TempHome()
        let old = home.now.addingTimeInterval(-20 * 86_400)
        let repo = GitFixture.makeRepo(home.at("Projects/app"), commitDate: old)
        GitFixture.git(repo, "worktree", "add", "-q", home.at("Projects/app/.worktrees/f").path, "-b", "f")
        let wt = home.at("Projects/app/.worktrees/f")
        GitFixture.commitFile(wt, "f.txt", date: old)
        GitFixture.ageIndex(wt, to: old)
        let git = home.context().git

        #expect(await git.defaultBranch(of: repo) == "main")
        let last = await git.lastActivity(of: wt)
        #expect(last.map { $0.days(until: home.now) } == 20)
        #expect(await git.uncommittedCount(in: wt) == 0)
        // --no-optional-locks: checking status must not refresh the index date
        #expect(await git.lastActivity(of: wt).map { $0.days(until: home.now) } == 20)
        #expect(await git.unpushedCount(in: wt, base: "main") == 1)
        #expect(await !git.isHeadMerged(in: wt, into: "main"))
        let entries = await git.worktrees(of: repo)
        #expect(entries.count == 2)
        #expect(entries[1].branch == "f")
    }

    // MARK: Executor

    struct PathScanner: CleanupScanner {
        var section: SectionID = .projectBuilds
        func scan(_ context: ScanContext) async -> ScanOutput { ScanOutput() }
    }

    @Test func executorDeletesAndTrashes() async {
        let home = TempHome()
        home.dir("Projects/a/build", kb: 10)
        home.dir("Projects/b/build", kb: 10)
        var settings = Settings()
        settings.deletionOverrides[.projectBuilds] = .trash
        let ctx = home.context(settings)
        let items = [
            CleanupItem.removal(.projectBuilds, path: home.at("Projects/a/build"), detail: "idle", bytes: 10_240),
            CleanupItem.removal(.packageCaches, path: home.at("Projects/b/build"), detail: "cache", bytes: 10_240),
            CleanupItem.removal(.projectBuilds, path: home.at("Projects/missing"), detail: "gone"),
            CleanupItem.kept(.projectBuilds, path: home.at("Projects"), title: "kept", detail: "not selected"),
        ]
        let summary = await Executor(engine: Engine(scanners: [PathScanner()])).execute(items, context: ctx)
        #expect(summary.results.count == 3)    // kept item ignored
        if case .trashed = summary.results[0].outcome {} else { Issue.record("expected trashed, got \(summary.results[0].outcome)") }
        #expect(summary.results[1].outcome == .deleted)
        #expect(summary.results[2].outcome == .skipped("already gone"))
        #expect(summary.trashedBytes == 10_240 && summary.freedBytes == 10_240)
        #expect(!home.exists("Projects/a/build") && !home.exists("Projects/b/build"))
    }

    @Test func executorRunsCommandsAndReportsFailures() async {
        let home = TempHome()
        let runner = FakeProcessRunner()
        runner.on("docker", ["builder", "prune"], stdout: "Total reclaimed space: 1GB")
        runner.on("brew", ["cleanup"], status: 1, stderr: "boom")
        let ctx = home.context(runner: runner)
        let items = [
            CleanupItem(section: .docker, title: "build cache", detail: "", bytes: 1 << 30, disposition: .remove,
                        action: .command(executable: "docker", arguments: ["builder", "prune", "-af"])),
            CleanupItem(section: .packageCaches, title: "brew", detail: "", disposition: .remove,
                        action: .command(executable: "brew", arguments: ["cleanup", "-s"])),
        ]
        var settings = Settings(); settings.deletionMode = .trash   // commands ignore Trash mode
        var c = ctx; c.settings = settings
        let summary = await Executor(engine: Engine(scanners: [])).execute(items, context: c)
        #expect(summary.results[0].outcome == .ran)
        if case .failed(let msg) = summary.results[1].outcome { #expect(msg.contains("boom")) } else { Issue.record("expected failure") }
        #expect(runner.calls(to: "docker") == [["builder", "prune", "-af"]])
    }

    @Test func executorSkipsGradleItemsWhileDaemonRuns() async {
        let home = TempHome()
        home.dir(".gradle/caches/9.3.1", kb: 10)
        let runner = FakeProcessRunner()
        runner.on("pgrep", stdout: "12345\n")
        let item = CleanupItem.removal(.gradleVersions, path: home.at(".gradle/caches/9.3.1"), detail: "unused")
        let summary = await Executor(engine: Engine(scanners: [])).execute([item], context: home.context(runner: runner))
        #expect(summary.results[0].outcome == .skipped("a Gradle daemon is running"))
        #expect(home.exists(".gradle/caches/9.3.1"))
    }

    @Test func executorRemovesWorktrees() async {
        let home = TempHome()
        let repo = GitFixture.makeRepo(home.at("Projects/app"), files: [".gitignore": ".worktrees/\n"])
        let wtA = home.at("Projects/app/.worktrees/clean"), wtB = home.at("Projects/app/.worktrees/detached")
        GitFixture.git(repo, "worktree", "add", "-q", wtA.path, "-b", "clean")
        GitFixture.git(repo, "worktree", "add", "-q", "--detach", wtB.path)
        GitFixture.commitFile(wtB, "d.txt")
        let detachedHead = GitFixture.git(wtB, "rev-parse", "HEAD")
        try? "wip".write(to: wtB.appendingPathComponent("wip.txt"), atomically: true, encoding: .utf8)
        GitFixture.git(repo, "worktree", "lock", wtB.path)

        var settings = Settings()
        settings.deletionOverrides[.worktrees] = .trash
        let ctx = home.context(settings)
        let items = [
            CleanupItem(section: .worktrees, title: "clean", detail: "", disposition: .remove,
                        action: .removeWorktree(WorktreeRemoval(repository: repo, worktree: wtA, branch: "clean", locked: false,
                                                                 needsForce: false, deleteBranchAfter: true)), path: wtA),
            CleanupItem(section: .worktrees, title: "detached", detail: "", disposition: .remove, risk: .dataLoss,
                        action: .removeWorktree(WorktreeRemoval(repository: repo, worktree: wtB, branch: nil, locked: true,
                                                                 needsForce: true)), path: wtB),
        ]
        let summary = await Executor(engine: Engine(scanners: [])).execute(items, context: ctx)
        #expect(summary.results.allSatisfy { $0.outcome.isSuccess }, "\(summary.results.map(\.outcome))")
        #expect(GitFixture.git(repo, "worktree", "list").split(separator: "\n").count == 1)
        #expect(GitFixture.git(repo, "rev-parse", "backup/detached") == detachedHead)
        #expect(summary.results[0].notes.contains("branch clean deleted"))
        #if !os(macOS)
        #expect(FileManager.default.fileExists(atPath: home.at(".Trash/app worktree detached/wip.txt").path))
        #endif
    }

    // MARK: Engine

    struct FixedScanner: CleanupScanner {
        var section: SectionID
        var items: [CleanupItem]
        func scan(_ context: ScanContext) async -> ScanOutput { ScanOutput(items: items, notes: ["note"]) }
    }

    @Test func engineMeasuresBlocksAndDeduplicates() async {
        let home = TempHome()
        home.dir("Projects/app/.worktrees/w/build", kb: 20)
        home.dir(".gradle/caches/9.3.1", kb: 30)
        let runner = FakeProcessRunner(passThrough: ["git"])
        runner.on("pgrep", stdout: "4242\n")
        let engine = Engine(scanners: [
            FixedScanner(section: .worktrees, items: [.removal(.worktrees, path: home.at("Projects/app/.worktrees/w"), detail: "merged")]),
            FixedScanner(section: .projectBuilds, items: [.removal(.projectBuilds, path: home.at("Projects/app/.worktrees/w/build"), detail: "idle")]),
            FixedScanner(section: .gradleVersions, items: [.removal(.gradleVersions, path: home.at(".gradle/caches/9.3.1"), detail: "unused")]),
        ])
        let report = await engine.scan(home.context(runner: runner))
        #expect(report.gradleDaemonsRunning)
        #expect(report.sections.map(\.section) == [.gradleVersions, .worktrees, .projectBuilds])
        let gradle = report.sections[0].items[0]
        #expect(gradle.disposition == .blocked && gradle.bytes >= 30 * 1024)
        #expect(report.sections[2].items.isEmpty)          // nested in the worktree being removed
        #expect(report.sections[1].items[0].bytes >= 20 * 1024)
        #expect(report.blockedBytes == gradle.bytes)
        #expect(report.sections[1].items[0].detail.contains("includes build"))
    }

    @Test func keptItemsInsideACandidateAreAbsorbed() async {
        let home = TempHome()
        home.dir(".gradle/caches/9.7.1/transforms/a/transformed/idea-1/lib", kb: 5)
        let runner = FakeProcessRunner()
        let engine = Engine(scanners: [
            FixedScanner(section: .gradleVersions, items: [.removal(.gradleVersions, path: home.at(".gradle/caches/9.7.1"), detail: "unused Gradle 9.7.1")]),
            FixedScanner(section: .gradleIDEs, items: [.kept(.gradleIDEs, path: home.at(".gradle/caches/9.7.1/transforms/a"), title: "idea-1", detail: "kept")]),
        ])
        let report = await engine.scan(home.context(runner: runner))
        let ides = report.sections.first { $0.section == .gradleIDEs }
        #expect(ides?.items.isEmpty == true)
        let cache = report.sections.first { $0.section == .gradleVersions }?.items.first
        #expect(cache?.detail == "unused Gradle 9.7.1 · includes idea-1")
    }
}
