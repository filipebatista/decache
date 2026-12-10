import Foundation
import Testing
@testable import DecacheCore
import DecacheTestSupport

@Suite("PackageCacheScanner")
struct PackageCacheScannerTests {

    @Test func listsExistingCachesAndBrew() async {
        let home = TempHome()
        home.dir(".npm/_cacache", kb: 4)
        home.dir("Library/Caches/CocoaPods", kb: 4)
        let brewCache = home.dir("Library/Caches/Homebrew", kb: 8)
        let runner = FakeProcessRunner()
        runner.on("brew", ["--cache"], stdout: brewCache.path + "\n")

        let out = await PackageCacheScanner().scan(home.context(runner: runner))
        #expect(out.items.map(\.title) == ["npm cache", "CocoaPods cache", "Homebrew downloads"])
        #expect(out.items.allSatisfy { $0.disposition == .remove && $0.risk == .none })
        let brew = out.items[2]
        #expect(brew.action == .command(executable: "brew", arguments: ["cleanup", "-s", "--prune=all"]))
        #expect(brew.path == brewCache)
        #expect(out.items[0].action == .deletePath(home.at(".npm/_cacache")))

        // The engine measures the brew cache through its path.
        let measured = await Engine.measure(out.items, home.context(runner: runner))
        #expect(measured[2].bytes >= 8 * 1024)
    }

    @Test func nothingPresentAndBrewMissing() async {
        let home = TempHome()
        let runner = FakeProcessRunner()
        let out = await PackageCacheScanner().scan(home.context(runner: runner))
        #expect(out.items.isEmpty)
        #expect(runner.calls(to: "brew").isEmpty)
    }

    @Test func allCachesFound() async {
        let home = TempHome()
        for p in [".npm/_cacache", ".cache/uv", "Library/Caches/pip", "Library/Caches/CocoaPods"] { home.dir(p) }
        let out = await PackageCacheScanner().scan(home.context(runner: FakeProcessRunner()))
        #expect(out.items.map(\.title) == ["npm cache", "uv cache", "pip cache", "CocoaPods cache"])
    }
}
