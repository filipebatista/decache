import Foundation
import Testing
@testable import DecacheCore
import DecacheTestSupport

@Suite("AndroidDeviceScanner")
struct AndroidDeviceScannerTests {
    static let images = "Library/Android/sdk/system-images"

    /// An AVD folder + its `.ini`, last used `days` ago.
    func avd(_ home: TempHome, _ name: String, image: String, days: Int, running: Bool = false) {
        let rel = ".android/avd/\(name).avd"
        home.file("\(rel)/config.ini", contents: "avd.ini.encoding=UTF-8\nimage.sysdir.1=system-images/\(image)//\nhw.ramSize=2048\n")
        home.file("\(rel)/userdata-qemu.img", kb: 4)
        if running { home.file("\(rel)/hardware-qemu.ini.lock", contents: "") }
        home.file(".android/avd/\(name).ini", contents: "path=\(home.at(rel).path)\n")
        home.age(rel, days: days, recursive: true)
        if running { home.age("\(rel)/hardware-qemu.ini.lock", days: days) }
    }

    func makeFixture() -> TempHome {
        let home = TempHome()
        avd(home, "Pixel_8_Running", image: "android-34/google_apis/arm64-v8a", days: 200, running: true)
        avd(home, "Pixel_5_API_30", image: "android-30/google_apis/arm64-v8a", days: 120)
        avd(home, "Pixel_9_Recent", image: "android-35/google_apis_playstore/arm64-v8a", days: 2)
        avd(home, "Old_Shared", image: "android-35/google_apis_playstore/arm64-v8a", days: 150)
        for img in ["android-34/google_apis/arm64-v8a", "android-30/google_apis/arm64-v8a", "android-30/google_apis/x86_64",
                    "android-35/google_apis_playstore/arm64-v8a", "android-29/default/x86_64"] {
            home.dir("\(Self.images)/\(img)", kb: 2)
        }
        return home
    }

    @Test func cleanDevicesOn() async {
        let home = makeFixture()
        var s = Settings(); s.cleanDevices = true
        let out = await AndroidDeviceScanner().scan(home.context(s, runner: FakeProcessRunner()))
        func item(_ title: String) -> CleanupItem? { out.items.first { $0.title == title } }

        #expect(item("Pixel_8_Running")?.disposition == .keep)
        #expect(item("Pixel_8_Running")?.detail == "running")
        #expect(item("Pixel_9_Recent")?.disposition == .keep)

        let stale = item("Pixel_5_API_30")!
        #expect(stale.disposition == .remove && stale.risk == .rebuildCost)
        #expect(stale.detail == "last used 120 days ago · android-30/google_apis/arm64-v8a")
        #expect(stale.action == .deletePath(home.at(".android/avd/Pixel_5_API_30.avd")))
        #expect(item("Old_Shared")?.disposition == .remove)
        // An emulator holds the user's own state, so it can never be rated better than "review first".
        #expect(stale.holdsUserState == true)
        #expect(stale.consequence?.contains("saved files") == true)
        #expect(ItemPresentation.confidence(of: stale, now: home.now) == .review)

        // Running emulator's image is used, even though the emulator is old.
        #expect(item("android-34/google_apis/arm64-v8a")?.disposition == .keep)
        #expect(item("android-34/google_apis/arm64-v8a")?.detail == "used by an emulator")
        // Still used by the recent emulator although a stale one using it is removed.
        #expect(item("android-35/google_apis_playstore/arm64-v8a")?.disposition == .keep)
        // Only user is the stale emulator being removed → becomes unused.
        let img30 = item("android-30/google_apis/arm64-v8a")!
        #expect(img30.disposition == .remove && img30.risk == .rebuildCost && img30.detail == "no emulator uses it")
        #expect(img30.holdsUserState == nil && img30.consequence == nil)   // a system image downloads again
        #expect(item("android-29/default/x86_64")?.disposition == .remove)
        #expect(item("android-30/google_apis/x86_64")?.disposition == .remove)
    }

    @Test func cleanDevicesOff() async {
        let home = makeFixture()
        let out = await AndroidDeviceScanner().scan(home.context(runner: FakeProcessRunner()))
        func item(_ title: String) -> CleanupItem? { out.items.first { $0.title == title } }

        #expect(!out.items.contains { $0.disposition == .remove })
        let stale = item("Pixel_5_API_30")!
        #expect(stale.disposition == .info && stale.action == nil)
        #expect(stale.detail == "unused 120 days — turn on device cleanup to remove")
        // Not removed, so its image still counts as used.
        #expect(item("android-30/google_apis/arm64-v8a")?.disposition == .keep)
        #expect(item("android-29/default/x86_64")?.disposition == .info)
        #expect(item("android-29/default/x86_64")?.action == nil)
    }

    @Test func idleThresholdIsInclusive() async {
        let home = TempHome()
        avd(home, "Edge", image: "android-34/google_apis/arm64-v8a", days: 90)
        avd(home, "Young", image: "android-34/google_apis/arm64-v8a", days: 89)
        var s = Settings(); s.cleanDevices = true
        let out = await AndroidDeviceScanner().scan(home.context(s, runner: FakeProcessRunner()))
        #expect(out.items.first { $0.title == "Edge" }?.disposition == .remove)
        #expect(out.items.first { $0.title == "Young" }?.disposition == .keep)
    }

    @Test func didRemoveDeletesIniAndEmptyParents() async throws {
        let home = makeFixture()
        var s = Settings(); s.cleanDevices = true
        let ctx = home.context(s, runner: FakeProcessRunner())
        let scanner = AndroidDeviceScanner()
        let out = await scanner.scan(ctx)
        func item(_ title: String) -> CleanupItem { out.items.first { $0.title == title }! }

        let summary = await Executor(engine: Engine(scanners: [scanner]))
            .execute([item("Pixel_5_API_30"), item("android-29/default/x86_64"), item("android-30/google_apis/arm64-v8a")], context: ctx)
        #expect(summary.results.allSatisfy { $0.outcome == .deleted }, "\(summary.results.map(\.outcome))")

        #expect(!home.exists(".android/avd/Pixel_5_API_30.avd"))
        #expect(!home.exists(".android/avd/Pixel_5_API_30.ini"))
        #expect(home.exists(".android/avd/Pixel_9_Recent.ini"))
        // android-29 had only one image: both parents removed, system-images kept.
        #expect(!home.exists("\(Self.images)/android-29"))
        #expect(home.exists(Self.images))
        // android-30/google_apis still holds x86_64.
        #expect(!home.exists("\(Self.images)/android-30/google_apis/arm64-v8a"))
        #expect(home.exists("\(Self.images)/android-30/google_apis/x86_64"))
    }

    @Test func revalidateDetectsEmulatorStartedSinceScan() async {
        let home = makeFixture()
        var s = Settings(); s.cleanDevices = true
        let ctx = home.context(s, runner: FakeProcessRunner())
        let out = await AndroidDeviceScanner().scan(ctx)
        let stale = out.items.first { $0.title == "Pixel_5_API_30" }!
        #expect(await AndroidDeviceScanner().revalidate(stale, in: ctx) == .ok)
        home.file(".android/avd/Pixel_5_API_30.avd/multiinstance.lock", contents: "")
        #expect(await AndroidDeviceScanner().revalidate(stale, in: ctx) == .changed("running"))
    }

    @Test func nothingFound() async {
        let out = await AndroidDeviceScanner().scan(TempHome().context(runner: FakeProcessRunner()))
        #expect(out.items.isEmpty)
        #expect(!out.notes.isEmpty)
    }
}
