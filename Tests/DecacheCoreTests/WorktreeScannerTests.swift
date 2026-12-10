import Foundation
import Testing
@testable import DecacheCore
import DecacheTestSupport

@Suite("WorktreeScanner")
struct WorktreeScannerTests {

    // MARK: Fixtures

    func ago(_ home: TempHome, _ days: Int) -> Date { home.now.addingTimeInterval(-Double(days) * 86_400) }

    /// `~/Projects/app` with one commit 20 days old. `.worktrees/` is ignored so the main checkout stays clean.
    func makeRepo(_ home: TempHome) -> URL {
        let repo = GitFixture.makeRepo(home.at("Projects/app"), files: [".gitignore": ".worktrees/\n"],
                                       commitDate: ago(home, 20))
        GitFixture.ageIndex(repo, to: ago(home, 20))
        return ProjectDiscovery.canonical(repo)
    }

    /// Adds `.worktrees/<name>` on a new branch `<name>` (or detached). `prepare` runs before the
    /// index is aged to `idleDays` (nil keeps it fresh, i.e. active today).
    @discardableResult
    func addWorktree(_ home: TempHome, _ repo: URL, _ name: String, detached: Bool = false, idleDays: Int? = 20,
                     prepare: (URL) -> Void = { _ in }) -> URL {
        let wt = repo.appendingPathComponent(".worktrees/\(name)")
        if detached {
            GitFixture.git(repo, "worktree", "add", "-q", "--detach", wt.path)
        } else {
            GitFixture.git(repo, "worktree", "add", "-q", wt.path, "-b", name)
        }
        prepare(wt)
        if let idleDays { GitFixture.ageIndex(wt, to: ago(home, idleDays)) }
        return wt
    }

    func write(_ text: String, to url: URL) {
        try! text.write(to: url, atomically: true, encoding: .utf8)
    }

    func scan(_ home: TempHome, _ settings: Settings = Settings()) async -> [CleanupItem] {
        await WorktreeScanner().scan(home.context(settings)).items
    }

    func item(_ items: [CleanupItem], _ folder: String) -> CleanupItem? {
        items.first { $0.path?.lastPathComponent == folder }
    }

    func removal(_ item: CleanupItem?) -> WorktreeRemoval? {
        if case .removeWorktree(let w)? = item?.action { return w }
        return nil
    }

    // MARK: Default rules

    @Test func defaultRules() async {
        let home = TempHome()
        let repo = makeRepo(home)
        addWorktree(home, repo, "merged")
        addWorktree(home, repo, "dirty") { wt in self.write("wip", to: wt.appendingPathComponent("wip.txt")) }
        addWorktree(home, repo, "locked") { wt in GitFixture.git(repo, "worktree", "lock", wt.path) }
        addWorktree(home, repo, "unpushed") { wt in GitFixture.commitFile(wt, "u.txt", date: self.ago(home, 20)) }
        addWorktree(home, repo, "pushed") { wt in
            GitFixture.commitFile(wt, "p.txt", date: self.ago(home, 20))
            GitFixture.git(wt, "update-ref", "refs/remotes/origin/pushed", "HEAD")   // as if pushed
        }
        addWorktree(home, repo, "recent", idleDays: nil)
        addWorktree(home, repo, "detached", detached: true)

        let items = await scan(home)
        #expect(items.count == 7)
        #expect(!items.contains { $0.title == "stale worktree entries" })

        let merged = item(items, "merged")
        #expect(merged?.disposition == .remove)
        #expect(merged?.detail == "merged into main · idle 20 days")
        #expect(merged?.risk == Risk.none)
        #expect(merged?.title == "app · merged [merged]")
        #expect(merged?.lastUsed.map { $0.days(until: home.now) } == 20)
        #expect(removal(merged) == WorktreeRemoval(repository: repo, worktree: repo.appendingPathComponent(".worktrees/merged"),
                                                   branch: "merged", locked: false, needsForce: false, deleteBranchAfter: false))

        #expect(item(items, "dirty")?.disposition == .keep)
        #expect(item(items, "dirty")?.detail == "1 uncommitted/untracked file")
        #expect(item(items, "locked")?.disposition == .keep)
        #expect(item(items, "locked")?.detail == "locked")
        #expect(item(items, "unpushed")?.disposition == .keep)
        #expect(item(items, "unpushed")?.detail == "1 commit not merged into main and not pushed")
        #expect(item(items, "recent")?.disposition == .keep)
        #expect(item(items, "recent")?.detail == "active 0 days ago")
        #expect(items.filter { $0.disposition == .keep }.allSatisfy { $0.action == nil })

        #expect(item(items, "pushed")?.disposition == .remove)
        #expect(item(items, "pushed")?.detail == "pushed · idle 20 days")

        // A detached, merged, idle worktree is a candidate; the executor backs up its HEAD.
        let detached = item(items, "detached")
        #expect(detached?.disposition == .remove)
        #expect(detached?.title == "app · detached")
        #expect(removal(detached)?.branch == nil)
    }

    @Test func idleThresholdIsConfigurable() async {
        let home = TempHome()
        let repo = makeRepo(home)
        addWorktree(home, repo, "w", idleDays: 5)
        #expect(item(await scan(home), "w")?.detail == "active 5 days ago")
        var settings = Settings()
        settings.worktreeIdleDays = 3
        #expect(item(await scan(home, settings), "w")?.disposition == .remove)
    }

    @Test func staleEntriesArePruned() async throws {
        let home = TempHome()
        let repo = makeRepo(home)
        let gone = addWorktree(home, repo, "gone")
        try FileManager.default.removeItem(at: gone)

        let items = await scan(home)
        #expect(items.count == 1)       // the missing worktree itself is skipped
        let prune = items.first
        #expect(prune?.id == "worktrees:prune:\(repo.path)")
        #expect(prune?.title == "stale worktree entries")
        #expect(prune?.disposition == .remove && prune?.risk == Risk.none && prune?.path == nil)
        #expect(prune?.action == .command(executable: "git", arguments: ["-C", repo.path, "worktree", "prune"]))
    }

    @Test func scanningDoesNotTouchTheIndex() async throws {
        let home = TempHome()
        let repo = makeRepo(home)
        // A modified tracked file: a plain `git status` would refresh (rewrite) the index.
        let wt = addWorktree(home, repo, "edited") { wt in self.write("changed\n", to: wt.appendingPathComponent(".gitignore")) }
        let index = URL(fileURLWithPath: GitFixture.git(wt, "rev-parse", "--absolute-git-dir")).appendingPathComponent("index")
        let fs = FileSystem(home: home.url)
        let before = try #require(fs.modificationDate(index))

        let items = await scan(home)
        #expect(item(items, "edited")?.detail == "1 uncommitted/untracked file")
        #expect(fs.modificationDate(index) == before)
        // Scanning again still sees the old activity date.
        _ = await scan(home)
        #expect(fs.modificationDate(index) == before)
        #expect(before.days(until: home.now) == 20)
    }

    // MARK: --all-worktrees

    @Test func allWorktreesMakesEveryLinkedWorktreeACandidate() async {
        let home = TempHome()
        let repo = makeRepo(home)
        addWorktree(home, repo, "merged")
        addWorktree(home, repo, "dirty") { wt in
            self.write("a", to: wt.appendingPathComponent("a.txt"))
            self.write("b", to: wt.appendingPathComponent("b.txt"))
        }
        addWorktree(home, repo, "locked") { wt in GitFixture.git(repo, "worktree", "lock", wt.path) }
        addWorktree(home, repo, "unpushed") { wt in GitFixture.commitFile(wt, "u.txt", date: self.ago(home, 20)) }
        addWorktree(home, repo, "recent", idleDays: nil)
        addWorktree(home, repo, "detached", detached: true) { wt in GitFixture.commitFile(wt, "d.txt", date: self.ago(home, 20)) }

        var settings = Settings()
        settings.allWorktrees = true
        let items = await scan(home, settings)
        #expect(items.count == 6)
        #expect(items.allSatisfy { $0.disposition == .remove })
        #expect(items.filter { $0.risk == .dataLoss }.map { $0.path?.lastPathComponent } == ["dirty"])
        #expect(item(items, "dirty")?.selectedByDefault == false)
        #expect(item(items, "merged")?.selectedByDefault == true)

        #expect(item(items, "merged")?.detail == "idle 20 days")
        #expect(item(items, "recent")?.detail == "idle 0 days")
        #expect(item(items, "dirty")?.detail == "idle 20 days · 2 uncommitted files")
        #expect(removal(item(items, "dirty"))?.needsForce == true)
        #expect(item(items, "locked")?.detail == "idle 20 days · locked")
        #expect(removal(item(items, "locked")).map { $0.locked && $0.needsForce } == true)
        #expect(item(items, "unpushed")?.detail == "idle 20 days · 1 unpushed commit stays on branch unpushed")
        #expect(item(items, "detached")?.detail == "idle 20 days · detached — HEAD will be saved as branch backup/detached")
        #expect(removal(item(items, "merged"))?.needsForce == false)
    }

    @Test func deleteBranchAfterOnlyForMergedBranches() async {
        let home = TempHome()
        let repo = makeRepo(home)
        addWorktree(home, repo, "merged")
        addWorktree(home, repo, "unpushed") { wt in GitFixture.commitFile(wt, "u.txt", date: self.ago(home, 20)) }
        addWorktree(home, repo, "detached", detached: true)

        var settings = Settings()
        settings.allWorktrees = true
        #expect(await scan(home, settings).allSatisfy { removal($0)?.deleteBranchAfter == false })

        settings.deleteMergedBranches = true
        let items = await scan(home, settings)
        #expect(removal(item(items, "merged"))?.deleteBranchAfter == true)
        #expect(removal(item(items, "unpushed"))?.deleteBranchAfter == false)
        #expect(removal(item(items, "detached"))?.deleteBranchAfter == false)   // no branch to delete
    }

    // MARK: Revalidation

    @Test func revalidateDetectsChanges() async throws {
        let home = TempHome()
        let repo = makeRepo(home)
        let wt = addWorktree(home, repo, "w")
        let ctx = home.context()
        let scanner = WorktreeScanner()
        let candidate = try #require(item(await scanner.scan(ctx).items, "w"))
        #expect(candidate.disposition == .remove)
        #expect(await scanner.revalidate(candidate, in: ctx) == .ok)

        write("new work", to: wt.appendingPathComponent("new.txt"))
        guard case .changed(let why) = await scanner.revalidate(candidate, in: ctx) else {
            Issue.record("expected .changed"); return
        }
        #expect(why.contains("uncommitted"))

        // With --all-worktrees the user accepted dirty worktrees.
        var all = Settings(); all.allWorktrees = true
        #expect(await scanner.revalidate(candidate, in: home.context(all)) == .ok)

        try FileManager.default.removeItem(at: wt.appendingPathComponent("new.txt"))
        GitFixture.git(repo, "worktree", "lock", wt.path)
        #expect(await scanner.revalidate(candidate, in: ctx) == .changed("the worktree is now locked"))

        try FileManager.default.removeItem(at: wt)
        #expect(await scanner.revalidate(candidate, in: ctx) == .gone)
    }

    // MARK: Discovery

    @Test func repositoryDiscovery() {
        let home = TempHome()
        let fs = FileSystem(home: home.url)
        GitFixture.makeRepo(home.at("Projects/a"))
        GitFixture.makeRepo(home.at("Projects/group/sub/b"))           // .git at depth 4: found
        GitFixture.makeRepo(home.at("Projects/group/sub/deep/c"))      // .git at depth 5: too deep
        GitFixture.makeRepo(home.at("Projects/a/nested"))              // a repo inside a repo
        GitFixture.makeRepo(home.at("Projects/web/node_modules/pkg"))  // skipped
        GitFixture.makeRepo(home.at("Projects/x/build/gen"))           // skipped
        GitFixture.git(home.at("Projects/a"), "worktree", "add", "-q",
                       home.at("Projects/a/agents/wt").path, "-b", "wt")    // linked worktree: not a repo
        let roots = [home.at("Projects"), home.at("Missing")]
        let found = ProjectDiscovery.repositories(in: roots, fileSystem: fs).map {
            ProjectDiscovery.displayPath($0, roots: [ProjectDiscovery.canonical(home.at("Projects"))], home: home.url)
        }
        #expect(found == ["a", "a/nested", "group/sub/b"])
    }
}
