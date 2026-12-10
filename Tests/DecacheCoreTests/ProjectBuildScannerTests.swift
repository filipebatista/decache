import Foundation
import Testing
@testable import DecacheCore
import DecacheTestSupport

@Suite("ProjectBuildScanner")
struct ProjectBuildScannerTests {

    // MARK: Fixtures

    func ago(_ home: TempHome, _ days: Int) -> Date { home.now.addingTimeInterval(-Double(days) * 86_400) }

    static let gradleFiles = [
        "settings.gradle.kts": "", "build.gradle.kts": "", "gradlew": "",
        "app/build.gradle.kts": "",
        "src/main/kotlin/x/build/Builder.kt": "package x.build",   // a source package named `build`
    ]

    /// A Gradle repository at `~/Projects/<name>`, last active `idleDays` ago, with build output.
    @discardableResult
    func gradleRepo(_ home: TempHome, _ name: String, idleDays: Int) -> URL {
        let repo = GitFixture.makeRepo(home.at("Projects/\(name)"), files: Self.gradleFiles, commitDate: ago(home, idleDays))
        for d in ["build", "app/build", ".gradle", ".kotlin", "app/.cxx"] { home.dir("Projects/\(name)/\(d)", kb: 4) }
        GitFixture.ageIndex(repo, to: ago(home, idleDays))
        return repo
    }

    func scan(_ home: TempHome, _ settings: Settings = Settings()) async -> [CleanupItem] {
        await ProjectBuildScanner().scan(home.context(settings)).items
    }

    func titles(_ items: [CleanupItem]) -> [String] { items.map(\.title).sorted() }

    // MARK: Idle vs active

    @Test func idleProjectBuildOutput() async {
        let home = TempHome()
        gradleRepo(home, "old", idleDays: 40)
        gradleRepo(home, "new", idleDays: 2)

        let items = await scan(home)
        #expect(titles(items) == ["old/.gradle", "old/.kotlin", "old/app/.cxx", "old/app/build", "old/build"])
        #expect(items.allSatisfy { $0.disposition == .remove && $0.risk == Risk.none && $0.detail == "idle 40 days" })
        #expect(items.allSatisfy { $0.lastUsed.map { $0.days(until: home.now) } == 40 })
        let build = items.first { $0.title == "old/build" }
        #expect(build?.path?.path == ProjectDiscovery.canonical(home.at("Projects/old/build")).path)
        #expect(build?.action == .deletePath(build!.path!))
        #expect(build?.id == "projectBuilds:\(build!.path!.path)")
    }

    @Test func idleThresholdIsConfigurable() async {
        let home = TempHome()
        gradleRepo(home, "p", idleDays: 10)
        #expect(await scan(home).isEmpty)
        var settings = Settings()
        settings.projectIdleDays = 7
        #expect(await scan(home, settings).count == 5)
    }

    @Test func allBuildsIncludesActiveProjects() async {
        let home = TempHome()
        gradleRepo(home, "new", idleDays: 2)
        home.dir("Projects/new/.intellijPlatform/sandbox")
        var settings = Settings()
        settings.allBuilds = true

        let items = await scan(home, settings)
        // The active project's sandbox needs `sandboxes` even with allBuilds.
        #expect(titles(items) == ["new/.gradle", "new/.kotlin", "new/app/.cxx", "new/app/build", "new/build"])
        #expect(items.allSatisfy { $0.detail == "active project" })

        settings.sandboxes = true
        #expect(await scan(home, settings).contains { $0.title == "new/.intellijPlatform" })
    }

    // MARK: Plugin sandboxes

    @Test func sandboxRules() async {
        let home = TempHome()
        gradleRepo(home, "old", idleDays: 40)
        gradleRepo(home, "new", idleDays: 2)
        home.dir("Projects/old/.intellijPlatform/sandbox", kb: 4)
        home.dir("Projects/new/.intellijPlatform/sandbox", kb: 4)
        home.dir("Projects/new/plugin/.intellijPlatform/sandbox", kb: 4)
        GitFixture.ageIndex(home.at("Projects/old"), to: ago(home, 40))

        // Default: an idle project's sandbox goes with its build output; an active project's stays.
        let items = await scan(home)
        let sandbox = items.first { $0.title == "old/.intellijPlatform" }
        #expect(sandbox?.risk == .rebuildCost)
        #expect(sandbox?.detail == "plugin sandbox · idle 40 days")
        #expect(!items.contains { $0.title.hasPrefix("new/") })

        // `sandboxes`: active projects' sandboxes too, but not their build output.
        var settings = Settings()
        settings.sandboxes = true
        let active = await scan(home, settings).filter { $0.title.hasPrefix("new/") }
        #expect(titles(active) == ["new/.intellijPlatform", "new/plugin/.intellijPlatform"])
        #expect(active.allSatisfy { $0.risk == .rebuildCost && $0.detail == "plugin sandbox · active project" })
    }

    // MARK: Folder rules

    @Test func siblingFileRules() async {
        let home = TempHome()
        GitFixture.makeRepo(home.at("Projects/mixed"), files: [
            "rust/Cargo.toml": "", "maven/pom.xml": "", "other/README.md": "",
            "ios/App.xcodeproj/project.pbxproj": "",
            "wrapper-only/gradlew": "",
            "lib/build.gradle": "",
            "src/main/kotlin/x/build/Builder.kt": "package x.build",
        ], commitDate: ago(home, 40))
        for d in ["rust/target", "maven/target", "other/target", "other/build", "other/.gradle",
                  "ios/build", "wrapper-only/.gradle", "lib/build", "lib/.gradle",
                  "native/.externalNativeBuild", "src/main/kotlin/x/build/inner/build"] {
            home.dir("Projects/mixed/\(d)", kb: 1)
        }
        GitFixture.ageIndex(home.at("Projects/mixed"), to: ago(home, 40))

        let items = await scan(home)
        #expect(titles(items) == ["mixed/ios/build", "mixed/lib/build", "mixed/maven/target",
                                  "mixed/native/.externalNativeBuild", "mixed/rust/target", "mixed/wrapper-only/.gradle"])
    }

    @Test func dependencyFoldersAreNotDescended() async {
        let home = TempHome()
        gradleRepo(home, "app", idleDays: 40)
        home.file("Projects/app/node_modules/pkg/android/build.gradle")
        home.dir("Projects/app/node_modules/pkg/android/build", kb: 1)
        home.dir("Projects/app/ios/Pods/Lib/Lib.xcodeproj")
        home.dir("Projects/app/ios/Pods/Lib/build", kb: 1)
        // a leftover linked-worktree folder (its .git file points into .git/worktrees) is not descended
        home.file("Projects/app/agents/old/.git", contents: "gitdir: /elsewhere/app/.git/worktrees/old\n")
        home.file("Projects/app/agents/old/build.gradle.kts")
        home.dir("Projects/app/agents/old/build", kb: 1)
        GitFixture.ageIndex(home.at("Projects/app"), to: ago(home, 40))

        let items = await scan(home)
        #expect(titles(items) == ["app/.gradle", "app/.kotlin", "app/app/.cxx", "app/app/build", "app/build"])
    }

    @Test func symlinksAreNotFollowed() async throws {
        let home = TempHome()
        gradleRepo(home, "app", idleDays: 40)
        home.file("Elsewhere/lib/build.gradle")
        home.dir("Elsewhere/lib/build", kb: 1)
        try FileManager.default.createSymbolicLink(at: home.at("Projects/app/linked"), withDestinationURL: home.at("Elsewhere"))
        GitFixture.ageIndex(home.at("Projects/app"), to: ago(home, 40))
        #expect(!(await scan(home)).contains { $0.title.contains("linked") })
    }

    // MARK: Checkouts

    @Test func nestedRepoInsidePlainFolderReportedOnce() async {
        let home = TempHome()
        // Non-git folder with a Gradle project and a nested repository (the real-world bug).
        home.file("Projects/plugins/other/build.gradle.kts")
        home.dir("Projects/plugins/other/build", kb: 1)
        let nested = GitFixture.makeRepo(home.at("Projects/plugins/pluginnavigation/compose-nav-graph-plugin"),
                                         files: ["build.gradle.kts": ""], commitDate: ago(home, 50))
        home.dir("Projects/plugins/pluginnavigation/compose-nav-graph-plugin/build", kb: 1)
        GitFixture.ageIndex(nested, to: ago(home, 50))
        home.age("Projects/plugins", days: 35)

        let items = await scan(home)
        #expect(titles(items) == ["plugins/other/build", "plugins/pluginnavigation/compose-nav-graph-plugin/build"])
        // Each is judged by its own checkout: the folder by its date, the repo by git activity.
        #expect(items.first { $0.title == "plugins/other/build" }?.detail == "idle 35 days")
        #expect(items.first { $0.title.hasSuffix("compose-nav-graph-plugin/build") }?.detail == "idle 50 days")

        // An active nested repo keeps its output even though the folder around it is idle.
        GitFixture.ageIndex(nested, to: home.now)
        #expect(titles(await scan(home)) == ["plugins/other/build"])
    }

    @Test func activePlainFolderIsSkipped() async {
        let home = TempHome()
        home.file("Projects/scratch/build.gradle")
        home.dir("Projects/scratch/build", kb: 1)
        #expect(await scan(home).isEmpty)
        home.age("Projects/scratch", days: 31)
        #expect(titles(await scan(home)) == ["scratch/build"])
    }

    @Test func linkedWorktreeOutputIsAttributedToTheWorktree() async {
        let home = TempHome()
        let repo = GitFixture.makeRepo(home.at("Projects/app"), files: [".gitignore": ".worktrees/\nbuild/\n", "build.gradle.kts": ""],
                                       commitDate: ago(home, 60))
        GitFixture.ageIndex(repo, to: ago(home, 40))
        let wt = home.at("Projects/app/.worktrees/feat")
        GitFixture.git(repo, "worktree", "add", "-q", wt.path, "-b", "feat")
        home.dir("Projects/app/build", kb: 1)
        home.dir("Projects/app/.worktrees/feat/build", kb: 1)

        // The worktree is active: only the main checkout's output is listed.
        #expect(titles(await scan(home)) == ["app/build"])

        // Once idle, its output is listed with its own idle time.
        GitFixture.ageIndex(wt, to: ago(home, 50))
        let items = await scan(home)
        #expect(titles(items) == ["app/.worktrees/feat/build", "app/build"])
        #expect(items.first { $0.title == "app/.worktrees/feat/build" }?.detail == "idle 50 days")
        #expect(items.first { $0.title == "app/build" }?.detail == "idle 40 days")
    }

    @Test func checkoutList() async {
        let home = TempHome()
        let repo = GitFixture.makeRepo(home.at("Projects/app"))
        GitFixture.git(repo, "worktree", "add", "-q", home.at("Projects/app/.worktrees/w").path, "-b", "w")
        GitFixture.git(repo, "worktree", "add", "-q", home.at("Projects/app-gone").path, "-b", "gone")
        try? FileManager.default.removeItem(at: home.at("Projects/app-gone"))
        home.dir("Projects/notes")
        home.dir("Projects/.hidden")
        home.dir("StudioProjects/legacy")

        let checkouts = await ProjectDiscovery.checkouts(home.context())
        let projects = ProjectDiscovery.canonical(home.at("Projects")).path
        let studio = ProjectDiscovery.canonical(home.at("StudioProjects")).path
        #expect(checkouts.map(\.url.path) == [projects + "/app", projects + "/app/.worktrees/w",
                                              projects + "/notes", studio + "/legacy"])
        #expect(checkouts.map(\.kind) == [.repository, .linkedWorktree, .plainFolder, .plainFolder])
    }
}
