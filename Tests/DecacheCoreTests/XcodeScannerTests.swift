import Foundation
import Testing
@testable import DecacheCore
import DecacheTestSupport

@Suite("XcodeScanner")
struct XcodeScannerTests {
    let dd = "Library/Developer/Xcode/DerivedData"
    let ds = "Library/Developer/Xcode/iOS DeviceSupport"

    @Test func derivedDataThresholdAndDeviceSupportKeepTwo() async {
        let home = TempHome()
        home.dir("\(dd)/App-old", kb: 2, daysOld: 30)
        home.dir("\(dd)/App-edge", kb: 2, daysOld: 14)
        home.dir("\(dd)/App-new", kb: 2, daysOld: 13)
        home.dir("\(ds)/17.5 (21F79)", kb: 1, daysOld: 300)
        home.dir("\(ds)/18.2 (22C152)", kb: 1, daysOld: 100)
        home.dir("\(ds)/26.0 (23A341)", kb: 1, daysOld: 5)
        home.dir("\(ds)/26.1 (23B85)", kb: 1, daysOld: 1)
        let runner = FakeProcessRunner(installed: ["xcrun"])

        let out = await XcodeScanner().scan(home.context(runner: runner))
        let candidates = out.items.filter { $0.disposition == .remove }

        let derived = candidates.filter { $0.path?.path.contains("DerivedData") == true }
        #expect(Set(derived.map(\.title)) == ["App-old", "App-edge"])
        #expect(derived.first { $0.title == "App-old" }!.detail == "DerivedData · 30 days old")
        #expect(!out.items.contains { $0.title == "App-new" })

        let support = candidates.filter { $0.path?.path.contains("DeviceSupport") == true }
        #expect(Set(support.map(\.title)) == ["17.5 (21F79)", "18.2 (22C152)"])
        #expect(support.allSatisfy { $0.risk == .rebuildCost })
        let kept = out.items.filter { $0.disposition == .keep }.map(\.title)
        #expect(Set(kept) == ["26.0 (23A341)", "26.1 (23B85)"])

        let simctl = candidates.first { $0.title == "Simulators for removed runtimes" }
        #expect(simctl?.action == .command(executable: "xcrun", arguments: ["simctl", "delete", "unavailable"]))
        #expect(simctl?.bytes == 0 && simctl?.path == nil)
        #expect(runner.calls.isEmpty)   // scan has no side effects
    }

    @Test func customThresholdAndNoXcrun() async {
        let home = TempHome()
        home.dir("\(dd)/App-a", daysOld: 5)
        var s = Settings(); s.derivedDataDays = 3
        let out = await XcodeScanner().scan(home.context(s, runner: FakeProcessRunner()))
        #expect(out.items.map(\.title) == ["App-a"])
        #expect(out.notes == ["Xcode command-line tools not found"])
    }
}
