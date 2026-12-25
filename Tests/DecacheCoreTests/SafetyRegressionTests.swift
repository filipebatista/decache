import Foundation
import Testing
@testable import DecacheCore
import DecacheTestSupport

/// Cases where a cleanup could remove something the user still had a use for.
@Suite("Safety regressions")
struct SafetyRegressionTests {
    func ago(_ home: TempHome, _ days: Int) -> Date { home.now.addingTimeInterval(-Double(days) * 86_400) }

    func makeRepo(_ home: TempHome, _ rel: String = "Projects/app") -> URL {
        let repo = GitFixture.makeRepo(home.at(rel), files: [".gitignore": ".worktrees/\n"], commitDate: ago(home, 20))
        GitFixture.ageIndex(repo, to: ago(home, 20))
        return ProjectDiscovery.canonical(repo)
    }

    func write(_ text: String, to url: URL) { try! text.write(to: url, atomically: true, encoding: .utf8) }

    // MARK: Worktrees

    /// Tools such as Codex keep `<id>/<repo>` worktrees, so several detached ones share a folder name.
    @Test func detachedWorktreesWithTheSameFolderNameKeepSeparateBackups() async {
        let home = TempHome()
        let repo = makeRepo(home)
        var heads: Set<String> = []
        for id in ["a1", "b2"] {
            let wt = home.at("agents/\(id)/app")
            GitFixture.git(repo, "worktree", "add", "-q", "--detach", wt.path)
            GitFixture.commitFile(wt, "\(id).txt", date: ago(home, 20))
            heads.insert(GitFixture.git(wt, "rev-parse", "HEAD"))
        }
        var s = Settings(); s.allWorktrees = true
        let ctx = home.context(s)
        let scanner = WorktreeScanner()
        let items = await scanner.scan(ctx).items
        let summary = await Executor(engine: Engine(scanners: [scanner])).execute(items, context: ctx)
        #expect(summary.results.count == 2 && summary.failures.isEmpty)
        let backups = Set(GitFixture.git(repo, "for-each-ref", "--format=%(objectname)", "refs/heads/backup").split(separator: "\n").map(String.init))
        #expect(backups == heads, "every detached HEAD must stay reachable")
    }

    @Test func worktreeFolderNamesThatAreNotBranchNamesStillGetABackup() async {
        let home = TempHome()
        let repo = makeRepo(home)
        let wt = home.at("agents/my wip..1")
        GitFixture.git(repo, "worktree", "add", "-q", "--detach", wt.path)
        var s = Settings(); s.allWorktrees = true
        let ctx = home.context(s)
        let scanner = WorktreeScanner()
        let summary = await Executor(engine: Engine(scanners: [scanner])).execute(await scanner.scan(ctx).items, context: ctx)
        #expect(summary.failures.isEmpty, "\(summary.results.map(\.outcome))")
    }

    @Test func aWorktreeHoldingAnotherOneWithUnsavedWorkIsKept() async {
        let home = TempHome()
        let repo = makeRepo(home)
        let outer = repo.appendingPathComponent(".worktrees/outer")
        GitFixture.git(repo, "worktree", "add", "-q", outer.path, "-b", "outer")
        let inner = outer.appendingPathComponent(".worktrees/inner")       // ignored by .gitignore, so outer looks clean
        GitFixture.git(repo, "worktree", "add", "-q", inner.path, "-b", "inner")
        write("unsaved", to: inner.appendingPathComponent("wip.txt"))
        for wt in [outer, inner] { GitFixture.ageIndex(wt, to: ago(home, 20)) }

        let ctx = home.context()
        let engine = Engine(scanners: [WorktreeScanner()])
        let report = await engine.scan(ctx, sections: [.worktrees])
        _ = await Executor(engine: engine).execute(report.allItems, context: ctx)
        #expect(FileManager.default.fileExists(atPath: inner.appendingPathComponent("wip.txt").path))
    }

    @Test func aWorktreeHoldingAnIgnoredCloneIsKept() async {
        let home = TempHome()
        let repo = makeRepo(home)
        let wt = repo.appendingPathComponent(".worktrees/outer")
        GitFixture.git(repo, "worktree", "add", "-q", wt.path, "-b", "outer")
        write(".worktrees/\nvendor/\n", to: wt.appendingPathComponent(".gitignore"))
        GitFixture.git(wt, "commit", "-qam", "ignore vendor", date: ago(home, 20))
        GitFixture.git(repo, "merge", "-q", "outer")
        GitFixture.makeRepo(wt.appendingPathComponent("vendor/lib"))
        GitFixture.ageIndex(wt, to: ago(home, 20))
        var s = Settings(); s.worktreeIdleDays = 0
        let items = await WorktreeScanner().scan(home.context(s)).items
        #expect(items.first?.disposition == .keep)
    }

    @Test func aSubmoduleIsNotAnotherCheckout() {
        let home = TempHome()
        let fs = FileSystem(home: home.url)
        home.file("wt/lib/.git", contents: "gitdir: /p/app/.git/worktrees/wt/modules/lib\n")
        #expect(ProjectDiscovery.nestedCheckout(in: home.at("wt"), fileSystem: fs) == nil)
        home.file("wt/agents/x/.git", contents: "gitdir: /p/app/.git/worktrees/x\n")
        #expect(ProjectDiscovery.nestedCheckout(in: home.at("wt"), fileSystem: fs)?.lastPathComponent == "x")
    }

    @Test func untrackedFilesCountEvenWhenGitIsConfiguredToHideThem() async {
        let home = TempHome()
        let repo = makeRepo(home)
        GitFixture.git(repo, "config", "status.showUntrackedFiles", "no")
        let wt = repo.appendingPathComponent(".worktrees/w")
        GitFixture.git(repo, "worktree", "add", "-q", wt.path, "-b", "w")
        write("only copy", to: wt.appendingPathComponent("notes.txt"))
        GitFixture.ageIndex(wt, to: ago(home, 20))
        #expect(await WorktreeScanner().scan(home.context()).items.first?.disposition == .keep)
    }

    @Test func aWorktreeGitCannotReadIsKept() async {
        let home = TempHome()
        let repo = makeRepo(home)
        let wt = repo.appendingPathComponent(".worktrees/w")
        GitFixture.git(repo, "worktree", "add", "-q", wt.path, "-b", "w")
        let index = URL(fileURLWithPath: GitFixture.git(wt, "rev-parse", "--absolute-git-dir")).appendingPathComponent("index")
        try! Data("broken".utf8).write(to: index)
        GitFixture.ageIndex(wt, to: ago(home, 20))
        #expect(await WorktreeScanner().scan(home.context()).items.first?.disposition == .keep)
    }

    // MARK: Emulators

    func staleAVD(_ home: TempHome) -> String {
        let rel = ".android/avd/Old.avd"
        home.file("\(rel)/config.ini", contents: "image.sysdir.1=system-images/android-30/google_apis/arm64-v8a/\n")
        home.file("\(rel)/userdata-qemu.img", kb: 4)
        home.file(".android/avd/Old.ini", contents: "path=\(home.at(rel).path)\n")
        home.age(rel, days: 120, recursive: true)
        return rel
    }

    @Test func trashingAnEmulatorKeepsItsIniRecoverable() async throws {
        let home = TempHome()
        _ = staleAVD(home)
        var s = Settings(); s.cleanDevices = true; s.deletionMode = .trash
        let ctx = home.context(s, runner: FakeProcessRunner())
        let scanner = AndroidDeviceScanner()
        let summary = await Executor(engine: Engine(scanners: [scanner])).execute(await scanner.scan(ctx).items, context: ctx)
        #expect(summary.trashedBytes >= 0 && summary.failures.isEmpty)
        #expect(!home.exists(".android/avd/Old.ini"))
        #if !os(macOS)   // macOS uses the real Trash, not the one in the test home
        let trashed = try FileManager.default.contentsOfDirectory(atPath: home.at(".Trash").path)
        #expect(!home.exists(".android/avd/Old.ini"))
        #expect(trashed.contains { $0.hasSuffix("Old.ini") }, "without its .ini a restored emulator is invisible: \(trashed)")
        #endif
    }

    @Test func anEmulatorUsedSinceTheScanIsNotRemoved() async {
        let home = TempHome()
        let rel = staleAVD(home)
        var s = Settings(); s.cleanDevices = true
        let ctx = home.context(s, runner: FakeProcessRunner())
        let item = await AndroidDeviceScanner().scan(ctx).items.first!
        home.file("\(rel)/userdata-qemu.img", kb: 8)       // started and closed again: no lock left behind
        guard case .changed = await AndroidDeviceScanner().revalidate(item, in: ctx) else {
            Issue.record("an emulator used after the scan must not be removed"); return
        }
    }

    // MARK: "Not used by any project"

    @Test func compileSdkInConventionPluginsCounts() async {
        let home = TempHome()
        home.file("Projects/app/build.gradle.kts", contents: "plugins { id(\"com.android.application\") apply false }")
        home.file("Projects/app/build-logic/convention/src/main/kotlin/com/acme/build/AndroidConventionPlugin.kt",
                  contents: "extensions.configure<LibraryExtension> { compileSdk = 34 }")
        home.file("Projects/lib/buildSrc/src/main/java/Versions.kt", contents: "object Versions { const val COMPILE_SDK = 33 }")
        home.file("Projects/other/build-logic/src/main/kotlin/android-library.gradle.kts", contents: "android { compileSdk = 32 }")
        home.file("Projects/other/gradle/android.versions.toml", contents: "[versions]\ncompileSdk = \"31\"\n")
        for api in [30, 31, 32, 33, 34, 36] { home.dir("Library/Android/sdk/platforms/android-\(api)", kb: 1) }
        let items = await AndroidSDKScanner().scan(home.context()).items
        #expect(items.filter { $0.disposition == .remove }.map(\.title) == ["Platform android-30"])
    }

    @Test func kotlinNativeUsedByAProjectIsKept() async {
        let home = TempHome()
        home.file("Projects/work/gradle/libs.versions.toml", contents: "[versions]\nkotlin = \"2.1.20\"\n")
        home.file("Projects/old/build.gradle.kts", contents: "plugins { kotlin(\"multiplatform\") version \"2.0.21\" }")
        for (v, days) in [("2.3.21", 1), ("2.3.20", 5), ("2.1.20", 60), ("2.0.21", 90), ("1.9.24", 200)] {
            home.dir(".konan/kotlin-native-prebuilt-macos-aarch64-\(v)", kb: 1, daysOld: days)
        }
        let items = await KotlinNativeScanner().scan(home.context()).items
        #expect(items.filter { $0.disposition == .remove }.map { KotlinNativeScanner.version(of: $0.title) } == ["1.9.24"])
    }

    @Test func nothingIsRatedSafeWhenAProjectFolderCouldNotBeRead() {
        let home = TempHome()
        home.dir("Open"); home.dir("Locked")
        try? FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: home.at("Locked").path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: home.at("Locked").path) }
        guard FileSystem(home: home.url).isUnreadableDirectory(home.at("Locked")) else { return }   // root ignores permissions
        var s = Settings(); s.projectRoots = ["~/Open", "~/Locked"]
        let item = CleanupItem.removal(.gradleVersions, path: home.at("x"), detail: "unused Gradle 8.9", risk: .rebuildCost)
        let out = Engine.checkAccess(ScanOutput(items: [item]), section: .gradleVersions, context: home.context(s))
        #expect(ItemPresentation.confidence(of: out.items[0], now: home.now) == .likelySafe)
    }

    // MARK: IDE caches

    @Test func anOlderIDEStillInUseIsNotRatedSafe() async {
        let home = TempHome()
        let caches = "Library/Caches/JetBrains"
        home.dir("\(caches)/IntelliJIdea2026.2", kb: 1)
        home.dir("\(caches)/IntelliJIdea2025.3/caches", kb: 1)
        home.age("\(caches)/IntelliJIdea2025.3/caches", days: 1)
        home.age("\(caches)/IntelliJIdea2025.3", days: 200)
        let item = await JetBrainsScanner().scan(home.context()).items.first!
        #expect(ItemPresentation.confidence(of: item, now: home.now) == .likelySafe)
    }

    @Test func androidStudioCachesAreFoundUnderGoogle() async {
        let home = TempHome()
        for name in ["AndroidStudio2025.1.1", "AndroidStudio2025.1.2", "AndroidStudioPreview2025.2.1", "Chrome", "Other2024.1"] {
            home.dir("Library/Caches/Google/\(name)", kb: 1, daysOld: 60)
        }
        home.dir("Library/Caches/Google/Other2025.1", kb: 1)
        let items = await JetBrainsScanner().scan(home.context()).items
        #expect(items.map(\.title) == ["AndroidStudio2025.1.1"])
    }

    // MARK: Settings

    @Test func settingsFromANewerVersionKeepTheTrashChoice() throws {
        let json = #"{"deletionMode":"trash","enabledSections":["docker","swiftPM"],"knownSections":["docker","swiftPM"],"deletionOverrides":["swiftPM","delete","xcode","trash"]}"#
        let s = try JSONDecoder().decode(Settings.self, from: Data(json.utf8))
        #expect(s.deletionMode == .trash)
        #expect(s.enabledSections.contains(.docker))
        #expect(s.deletionOverrides == [.xcode: .trash])
    }

    // MARK: Hanging tools

    @Test func aToolThatHangsIsStopped() async throws {
        let start = Date()
        let r = try await SystemProcessRunner().run("sleep", ["20"], timeout: 1)
        #expect(!r.succeeded)
        #expect(Date().timeIntervalSince(start) < 10)
    }

    // MARK: Used again since the scan

    func outcome(_ scanner: any CleanupScanner, _ item: CleanupItem, _ ctx: ScanContext) async -> ItemOutcome? {
        await Executor(engine: Engine(scanners: [scanner])).execute([item], context: ctx).results.first?.outcome
    }

    @Test func aGradleVersionAProjectStartedUsingIsKept() async throws {
        let home = TempHome()
        let runner = FakeProcessRunner()
        let wrapper = "Projects/app/gradle/wrapper/gradle-wrapper.properties"
        home.file(wrapper, contents: "distributionUrl=https://x/gradle-8.9-bin.zip")
        for v in ["8.4", "8.5"] { home.dir(".gradle/caches/\(v)", kb: 4) }
        let scanner = GradleVersionScanner()
        let ctx = home.context(runner: runner)
        let items = await scanner.scan(ctx).items.filter { $0.disposition == .remove }
        #expect(items.count == 2)

        home.file(wrapper, contents: "distributionUrl=https://x/gradle-8.5-bin.zip")
        let summary = await Executor(engine: Engine(scanners: [scanner])).execute(items, context: ctx)
        #expect(summary.results.map(\.outcome) == [.deleted, .skipped("changed since the scan: kept · in use by a project")])
        #expect(home.exists(".gradle/caches/8.5") && !home.exists(".gradle/caches/8.4"))
    }

    @Test(arguments: [true, false]) func buildOutputOfAProjectThatBecameActiveIsKept(isRepository: Bool) async throws {
        let home = TempHome()
        if isRepository {
            let repo = GitFixture.makeRepo(home.at("Projects/app"), files: ["settings.gradle": ""], commitDate: ago(home, 60))
            home.dir("Projects/app/build", kb: 4)
            GitFixture.ageIndex(repo, to: ago(home, 60))
        } else {
            home.file("Projects/app/settings.gradle", contents: "")
            home.dir("Projects/app/build", kb: 4)
            home.age("Projects/app", days: 60)
        }
        let scanner = ProjectBuildScanner()
        let ctx = home.context()
        let item = try #require(await scanner.scan(ctx).items.first { $0.title == "app/build" })
        #expect(await scanner.revalidate(item, in: ctx) == .ok)

        if isRepository { GitFixture.commitFile(home.at("Projects/app"), "new.txt", date: home.now) }
        else { home.age("Projects/app", days: 0) }
        #expect(await outcome(scanner, item, ctx) == .skipped("changed since the scan: the project is active again"))
        #expect(home.exists("Projects/app/build"))

        var all = Settings(); all.allBuilds = true      // the user asked for active projects too
        #expect(await scanner.revalidate(item, in: home.context(all)) == .ok)
    }

    @Test func derivedDataBuiltAgainIsKept() async throws {
        let home = TempHome()
        let folder = "Library/Developer/Xcode/DerivedData/App-abc"
        home.dir(folder, kb: 4, daysOld: 40)
        let scanner = XcodeScanner()
        let ctx = home.context(runner: FakeProcessRunner())
        let item = try #require(await scanner.scan(ctx).items.first { $0.disposition == .remove })
        #expect(await scanner.revalidate(item, in: ctx) == .ok)
        home.file(folder + "/Build", kb: 1)
        #expect(await outcome(scanner, item, ctx) == .skipped("changed since the scan: Xcode used it again"))
        #expect(home.exists(folder))
    }
}
