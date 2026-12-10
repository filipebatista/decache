import Foundation
import Testing
@testable import DecacheCore
import DecacheTestSupport

@Suite("KotlinNativeScanner")
struct KotlinNativeScannerTests {

    @Test func versionParsing() {
        #expect(KotlinNativeScanner.version(of: "kotlin-native-prebuilt-macos-aarch64-2.2.21-titan-208") == "2.2.21-titan-208")
        #expect(KotlinNativeScanner.version(of: "kotlin-native-prebuilt-macos-aarch64-2.3.21") == "2.3.21")
        #expect(KotlinNativeScanner.version(of: "kotlin-native-prebuilt-linux-x86_64-2.1.0") == "2.1.0")
        #expect(KotlinNativeScanner.version(of: "kotlin-native-prebuilt-macos-x86_64-2.0.20-RC2") == "2.0.20-RC2")
    }

    /// Unpacked copy under Gradle transforms; returns the transform folder (the removable unit).
    @discardableResult
    func transformCopy(_ home: TempHome, gradle: String, hash: String, version: String, days: Int) -> String {
        let t = ".gradle/caches/\(gradle)/transforms/\(hash)"
        home.dir("\(t)/transformed/extracted/kotlin-native-prebuilt-macos-aarch64-\(version)/bin", kb: 1)
        home.age(t, days: days, recursive: true)
        return t
    }

    @discardableResult
    func konan(_ home: TempHome, version: String, days: Int) -> String {
        let p = ".konan/kotlin-native-prebuilt-macos-aarch64-\(version)"
        home.dir(p, kb: 1, daysOld: days)
        return p
    }

    func disposition(_ out: ScanOutput, _ home: TempHome, _ rel: String) -> Disposition? {
        out.items.first { $0.path?.path == home.at(rel).path }?.disposition
    }

    @Test func keepsNewestDistinctVersionsAcrossKonanAndTransforms() async {
        let home = TempHome()
        let k1 = konan(home, version: "2.3.21", days: 1)
        let t1 = transformCopy(home, gradle: "9.5.0", hash: "aa", version: "2.3.21", days: 2)   // same version: kept
        let t2 = transformCopy(home, gradle: "9.5.0", hash: "bb", version: "2.3.20", days: 5)
        let k2 = konan(home, version: "2.3.20", days: 60)                                       // old copy of a kept version
        let k3 = konan(home, version: "2.2.21-titan-208", days: 10)
        let t3 = transformCopy(home, gradle: "8.14.3", hash: "cc", version: "2.2.21-titan-208", days: 20)
        let k4 = konan(home, version: "2.1.0", days: 100)

        let out = await KotlinNativeScanner().scan(home.context())
        #expect(out.notes == ["Keeping versions: 2.3.21, 2.3.20"])
        for rel in [k1, t1, t2, k2] { #expect(disposition(out, home, rel) == .keep, "\(rel)") }
        for rel in [k3, t3, k4] { #expect(disposition(out, home, rel) == .remove, "\(rel)") }
        #expect(out.items.count == 7)

        // Ordered newest first.
        #expect(out.items.map(\.path!.path) == [k1, t1, t2, k3, t3, k2, k4].map { home.at($0).path })

        let titan = out.items.first { $0.path?.path == home.at(k3).path }
        #expect(titan?.detail == "Kotlin/Native 2.2.21-titan-208")
        #expect(titan?.risk == .rebuildCost)
        #expect(titan?.title == "kotlin-native-prebuilt-macos-aarch64-2.2.21-titan-208")
        let titanCopy = out.items.first { $0.path?.path == home.at(t3).path }
        #expect(titanCopy?.detail == "Kotlin/Native 2.2.21-titan-208 · Gradle 8.14.3 transforms copy")
    }

    @Test func keepCountFollowsSettingsAndDates() async {
        let home = TempHome()
        // The newest by date wins, not the highest version number.
        let a = konan(home, version: "2.0.0", days: 1)
        let b = konan(home, version: "2.3.0", days: 30)
        var s = Settings(); s.keepKotlinNative = 1
        let out = await KotlinNativeScanner().scan(home.context(s))
        #expect(out.notes == ["Keeping versions: 2.0.0"])
        #expect(disposition(out, home, a) == .keep)
        #expect(disposition(out, home, b) == .remove)
    }

    @Test func ignoresUnrelatedFoldersAndEmptyHome() async {
        let home = TempHome()
        #expect(await KotlinNativeScanner().scan(home.context()).items.isEmpty)
        #expect(await KotlinNativeScanner().scan(home.context()).notes.isEmpty)
        home.dir(".konan/dependencies/llvm", kb: 1)
        home.dir(".konan/cache", kb: 1)
        let out = await KotlinNativeScanner().scan(home.context())
        #expect(out.items.isEmpty)
    }
}
