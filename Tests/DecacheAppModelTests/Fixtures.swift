import Foundation
@testable import DecacheCore
import DecacheAppModel
import DecacheTestSupport

/// A scanner that returns whatever the test builds from the context.
struct FakeScanner: CleanupScanner {
    let section: SectionID
    let produce: @Sendable (ScanContext) -> ScanOutput

    func scan(_ context: ScanContext) async -> ScanOutput { produce(context) }
}

/// Fixed clock that tests can move.
final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date
    init(_ date: Date) { value = date }
    var now: Date {
        get { lock.lock(); defer { lock.unlock() }; return value }
        set { lock.lock(); value = newValue; lock.unlock() }
    }
    func advance(hours: Double) { now = now.addingTimeInterval(hours * 3600) }
}

struct Fixture {
    let home: TempHome
    let clock: TestClock
    let runner: FakeProcessRunner
    let environment: AppEnvironment

    /// `welcomed: false` leaves the first-run choice (Trash or delete) unmade, like a fresh install.
    init(scanners: [any CleanupScanner], freeSpace: Int64? = nil, home: TempHome = TempHome(),
         runner: FakeProcessRunner = FakeProcessRunner(), welcomed: Bool = true) {
        self.home = home
        self.runner = runner
        let clock = TestClock(home.now)
        self.clock = clock
        let base = EngineServices(engine: Engine(scanners: scanners),
                                  makeContext: { home.context($0, runner: runner) })
        let services: EngineServices
        if let freeSpace {
            services = EngineServices(scan: base.scan, execute: base.execute, sectionCount: base.sectionCount,
                                      freeSpace: { freeSpace }, runner: runner)
        } else {
            services = base
        }
        environment = AppEnvironment(services: services, home: home.url,
                                     settingsURL: home.at("Support/settings.json"),
                                     preferencesURL: home.at("Support/preferences.json"),
                                     stateURL: home.at("Support/state.json"),
                                     historyURL: home.at("Logs/history.log"),
                                     now: { clock.now })
        if welcomed {
            var prefs = AppPreferences()
            prefs.hasChosenDeletionMode = true
            try? JSONFileStore<AppPreferences>(url: environment.preferencesURL).save(prefs)
        }
    }

    @MainActor func model() -> AppModel { AppModel(environment: environment) }
}

/// A representative mix of items on a TempHome.
enum Sample {
    static func scanners(_ home: TempHome) -> [any CleanupScanner] {
        home.dir("Projects/app/build", kb: 64)
        home.dir("Projects/lib/build", kb: 32)
        home.dir(".gradle/caches/8.0", kb: 16)
        home.dir("Projects/app-wt", kb: 8)
        home.dir(".gradle/wrapper/dists/gradle-7.0", kb: 16)
        return [
            FakeScanner(section: .projectBuilds) { _ in
                ScanOutput(items: [
                    .removal(.projectBuilds, path: home.at("Projects/app/build"), title: "app/build", detail: "idle 40 days"),
                    .removal(.projectBuilds, path: home.at("Projects/lib/build"), title: "lib/build", detail: "idle 35 days"),
                    .kept(.projectBuilds, path: home.at("Projects/active/build"), title: "active/build", detail: "active project", bytes: 1000),
                ], notes: ["2 idle projects"])
            },
            FakeScanner(section: .gradleVersions) { _ in
                ScanOutput(items: [
                    CleanupItem(section: .gradleVersions, title: "gradle-7.0", detail: "unused Gradle 7.0",
                                bytes: 20_000, disposition: .blocked, risk: .rebuildCost,
                                action: .deletePath(home.at(".gradle/wrapper/dists/gradle-7.0")),
                                path: home.at(".gradle/wrapper/dists/gradle-7.0")),
                ])
            },
            FakeScanner(section: .worktrees) { _ in
                ScanOutput(items: [
                    .removal(.worktrees, path: home.at("Projects/app-wt"), title: "app-wt", detail: "3 uncommitted files",
                             risk: .dataLoss),
                ])
            },
            FakeScanner(section: .packageCaches) { _ in
                ScanOutput(items: [
                    .removal(.packageCaches, path: home.at(".gradle/caches/8.0"), title: "caches 8.0", detail: "unused",
                             risk: .rebuildCost),
                    CleanupItem(section: .packageCaches, title: "npm cache", detail: "npm cache clean --force",
                                bytes: 4096, disposition: .remove, action: .command(executable: "npm", arguments: ["cache", "clean", "--force"])),
                ])
            },
            FakeScanner(section: .docker) { _ in
                ScanOutput(items: [
                    CleanupItem(section: .docker, title: "Volumes", detail: "3 volumes", bytes: 9_999, disposition: .info),
                ], notes: ["Docker: report only"])
            },
        ]
    }
}

extension ExecutionSummary {
    static func make(_ results: [ItemResult], freed: Int64, trashed: Int64, cancelled: Bool = false) -> ExecutionSummary {
        ExecutionSummary(results: results, freedBytes: freed, trashedBytes: trashed, wasCancelled: cancelled)
    }
}
