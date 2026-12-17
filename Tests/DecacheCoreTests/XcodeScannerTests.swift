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
        runner.on("xcrun", ["simctl", "list", "devices", "unavailable"], stdout: Self.unavailableListing)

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
        #expect(simctl?.detail == "2 simulators Xcode can no longer start")
        // The scan only lists; it never deletes.
        #expect(runner.calls(to: "xcrun").allSatisfy { !$0.contains("delete") })
    }

    static let unavailableListing = """
    == Devices ==
    -- Unavailable: com.apple.CoreSimulator.SimRuntime.iOS-16-0 --
        iPhone 14 (AAAAAAAA-0000-0000-0000-000000000001) (Shutdown) (unavailable, runtime profile not found)
        iPad (10th generation) (AAAAAAAA-0000-0000-0000-000000000002) (Shutdown) (unavailable, runtime profile not found)

    """

    @Test func noSimulatorRowWhenNothingIsUnavailable() async {
        let home = TempHome()
        let runner = FakeProcessRunner(installed: ["xcrun"])
        runner.on("xcrun", ["simctl", "list", "devices", "unavailable"], stdout: "== Devices ==\n")
        let out = await XcodeScanner().scan(home.context(runner: runner))
        #expect(!out.items.contains { $0.title == "Simulators for removed runtimes" })
    }

    @Test func customThresholdAndNoXcrun() async {
        let home = TempHome()
        home.dir("\(dd)/App-a", daysOld: 5)
        var s = Settings(); s.derivedDataDays = 3
        let out = await XcodeScanner().scan(home.context(s, runner: FakeProcessRunner()))
        #expect(out.items.map(\.title) == ["App-a"])
        #expect(out.notes == ["Xcode command-line tools not found"])
    }

    static func plist(_ workspace: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict><key>WorkspacePath</key><string>\(workspace)</string></dict></plist>
        """
    }

    @Test func derivedDataIsNamedAfterItsProject() async {
        let home = TempHome()
        // Create the files first, then age the folders: adding a file would refresh the folder's date.
        home.file("\(dd)/iosApp-abcd1234/info.plist", contents: Self.plist("/Users/me/Projects/Vocara/iosApp.xcworkspace"))
        home.file("\(dd)/other-ffff9999/info.plist", contents: "not a plist")
        home.age("\(dd)/iosApp-abcd1234", days: 30, recursive: true)
        home.age("\(dd)/other-ffff9999", days: 30, recursive: true)
        let out = await XcodeScanner().scan(home.context(runner: FakeProcessRunner()))
        #expect(Set(out.items.map(\.title)) == ["iosApp", "other-ffff9999"])   // unreadable plist falls back to the folder name
    }

    @Test func twoFoldersForTheSameProjectGetAShortHash() async {
        let home = TempHome()
        for hash in ["aaaa1111", "bbbb2222"] {
            home.file("\(dd)/iosApp-\(hash)/info.plist", contents: Self.plist("/p/iosApp.xcodeproj"))
            home.age("\(dd)/iosApp-\(hash)", days: 30, recursive: true)
        }
        let out = await XcodeScanner().scan(home.context(runner: FakeProcessRunner()))
        #expect(Set(out.items.map(\.title)) == ["iosApp (aaaa)", "iosApp (bbbb)"])
    }
}
