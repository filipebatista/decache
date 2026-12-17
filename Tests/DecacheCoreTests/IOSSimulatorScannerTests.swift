import Foundation
import Testing
@testable import DecacheCore
import DecacheTestSupport

@Suite("IOSSimulatorScanner")
struct IOSSimulatorScannerTests {

    static func iso(_ date: Date, fractional: Bool = false) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = fractional ? [.withInternetDateTime, .withFractionalSeconds] : [.withInternetDateTime]
        return f.string(from: date)
    }

    static func json(home: TempHome, bootedState: String = "Booted", includeStale: Bool = true) -> String {
        let ago = { (days: Int) in home.now.addingTimeInterval(-Double(days) * 86_400 - 3600) }
        let data = { (udid: String) in home.at("Library/Developer/CoreSimulator/Devices/\(udid)/data").path }
        let stale = includeStale ? """
              {
                "lastBootedAt" : "\(iso(ago(200)))",
                "dataPath" : "\(data("C3D4"))",
                "dataPathSize" : 1630294016,
                "logPath" : "/Users/me/Library/Logs/CoreSimulator/C3D4",
                "udid" : "C3D4",
                "isAvailable" : true,
                "deviceTypeIdentifier" : "com.apple.CoreSimulator.SimDeviceType.iPhone-15",
                "state" : "Shutdown",
                "name" : "iPhone 15"
              },
        """ : ""
        return """
        {
          "devices" : {
            "com.apple.CoreSimulator.SimRuntime.iOS-17-5" : [
        \(stale)
              {
                "dataPath" : "\(data("E5F6"))",
                "udid" : "E5F6",
                "isAvailable" : true,
                "state" : "Shutdown",
                "name" : "iPad Air 11-inch (M2)"
              }
            ],
            "com.apple.CoreSimulator.SimRuntime.iOS-16-4" : [
              {
                "lastBootedAt" : "\(iso(ago(3)))",
                "dataPath" : "\(data("A7B8"))",
                "udid" : "A7B8",
                "isAvailable" : false,
                "availabilityError" : "runtime profile not found",
                "state" : "Shutdown",
                "name" : "iPhone 14"
              }
            ],
            "com.apple.CoreSimulator.SimRuntime.iOS-26-0" : [
              {
                "lastBootedAt" : "\(iso(ago(400)))",
                "dataPath" : "\(data("B00T"))",
                "udid" : "B00T",
                "isAvailable" : true,
                "state" : "\(bootedState)",
                "name" : "iPhone 17 Pro"
              },
              {
                "lastBootedAt" : "\(iso(ago(5), fractional: true))",
                "dataPath" : "\(data("RCNT"))",
                "udid" : "RCNT",
                "isAvailable" : true,
                "state" : "Shutdown",
                "name" : "iPhone 17"
              }
            ],
            "com.apple.CoreSimulator.SimRuntime.watchOS-11-0" : []
          }
        }
        """
    }

    static let runtimes = """
    == Disk Images ==
    -- iOS --
    iOS 17.5 (21F79) - 6B3A1C2E-0000-4000-8000-000000000001 (Ready)
    iOS 26.0 (23A339) - 6B3A1C2E-0000-4000-8000-000000000002 (Ready)
    -- watchOS --
    watchOS 11.0 (22R349) - 6B3A1C2E-0000-4000-8000-000000000003 (Ready)

    Total Disk Images: 3 (21.4G)
    """

    func runner(_ home: TempHome, json: String? = nil) -> FakeProcessRunner {
        let r = FakeProcessRunner()
        r.on("xcrun", ["simctl", "list", "devices", "--json"], stdout: json ?? Self.json(home: home))
        r.on("xcrun", ["simctl", "runtime", "list"], stdout: Self.runtimes)
        return r
    }

    @Test func mapsDevicesWithCleanDevices() async {
        let home = TempHome()
        var s = Settings(); s.cleanDevices = true
        let out = await IOSSimulatorScanner().scan(home.context(s, runner: runner(home)))
        func item(_ udid: String) -> CleanupItem { out.items.first { $0.id == "iosSimulators:\(udid)" }! }

        let booted = item("B00T")
        #expect(booted.disposition == .keep && booted.title == "iPhone 17 Pro" && booted.detail.contains("booted"))
        #expect(item("RCNT").disposition == .keep)
        #expect(item("RCNT").detail == "iOS-26-0 · booted 5 days ago")

        let stale = item("C3D4")
        #expect(stale.disposition == .remove && stale.risk == .rebuildCost)
        #expect(stale.detail == "iOS-17-5 · booted 200 days ago")
        #expect(stale.action == .command(executable: "xcrun", arguments: ["simctl", "delete", "C3D4"]))
        #expect(stale.path == home.at("Library/Developer/CoreSimulator/Devices/C3D4/data"))
        #expect(stale.title == "iPhone 15")
        #expect(stale.holdsUserState == true && stale.consequence != nil)

        #expect(item("E5F6").disposition == .remove)
        #expect(item("E5F6").detail == "iOS-17-5 · never booted")
        #expect(item("A7B8").disposition == .remove)
        #expect(item("A7B8").detail == "iOS-16-4 · runtime missing")
        #expect(item("A7B8").holdsUserState == false && item("A7B8").consequence == nil)   // its data is unreachable anyway

        let runtimes = out.items.filter { $0.id.hasPrefix("iosSimulators:runtime:") }
        #expect(runtimes.map(\.title) == ["iOS 17.5 (21F79) - 6B3A1C2E-0000-4000-8000-000000000001 (Ready)",
                                          "iOS 26.0 (23A339) - 6B3A1C2E-0000-4000-8000-000000000002 (Ready)",
                                          "watchOS 11.0 (22R349) - 6B3A1C2E-0000-4000-8000-000000000003 (Ready)"])
        #expect(runtimes.allSatisfy { $0.disposition == .info && $0.action == nil })
        #expect(runtimes[0].detail == "never removed automatically — use Xcode → Settings → Components")
    }

    @Test func staleIsInfoWithoutCleanDevices() async {
        let home = TempHome()
        let out = await IOSSimulatorScanner().scan(home.context(runner: runner(home)))
        let stale = out.items.filter { ["iosSimulators:C3D4", "iosSimulators:E5F6", "iosSimulators:A7B8"].contains($0.id) }
        #expect(stale.count == 3)
        #expect(stale.allSatisfy { $0.disposition == .info && $0.action == nil })
        #expect(!out.items.contains { $0.disposition == .remove })
    }

    @Test func revalidate() async {
        let home = TempHome()
        var s = Settings(); s.cleanDevices = true
        let scanRunner = runner(home, json: Self.json(home: home, bootedState: "Shutdown"))
        s.deviceIdleDays = 90
        let out = await IOSSimulatorScanner().scan(home.context(s, runner: scanRunner))
        let staleBooted = out.items.first { $0.id == "iosSimulators:B00T" }!   // 400 days idle, not booted at scan time
        let stale = out.items.first { $0.id == "iosSimulators:C3D4" }!
        #expect(staleBooted.disposition == .remove)
        #expect(await IOSSimulatorScanner().revalidate(stale, in: home.context(s, runner: scanRunner)) == .ok)

        // Now B00T is booted and C3D4 was deleted elsewhere.
        let later = runner(home, json: Self.json(home: home, bootedState: "Booted", includeStale: false))
        let ctx = home.context(s, runner: later)
        #expect(await IOSSimulatorScanner().revalidate(staleBooted, in: ctx) == .changed("booted"))
        #expect(await IOSSimulatorScanner().revalidate(stale, in: ctx) == .gone)
    }

    @Test func missingXcrunAndFailures() async {
        let home = TempHome()
        let none = await IOSSimulatorScanner().scan(home.context(runner: FakeProcessRunner()))
        #expect(none.items.isEmpty && none.notes == ["Xcode command-line tools not found"])
        #expect(none.unavailable == "Xcode tools not found")

        let r = FakeProcessRunner()
        r.on("xcrun", ["simctl", "list"], stdout: "not json")
        r.on("xcrun", ["simctl", "runtime", "list"], status: 1, stderr: "unknown subcommand")
        let out = await IOSSimulatorScanner().scan(home.context(runner: r))
        #expect(out.items.isEmpty)
        #expect(out.notes.count == 2)
    }
}
