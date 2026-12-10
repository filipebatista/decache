import Foundation
import Testing
@testable import DecacheCore
import DecacheTestSupport

@Suite("GradleIDEScanner")
struct GradleIDEScannerTests {

    /// Create an unpacked IDE at caches/<gradle>/transforms/<hash>/transformed/<name>, last used `days` ago.
    @discardableResult
    func unpack(_ home: TempHome, gradle: String, hash: String, name: String, days: Int, marker: String = "lib") -> String {
        let transform = ".gradle/caches/\(gradle)/transforms/\(hash)"
        if marker == "product-info.json" {
            home.file("\(transform)/transformed/\(name)/product-info.json", contents: "{}")
        } else {
            home.dir("\(transform)/transformed/\(name)/\(marker)")
        }
        home.age(transform, days: days, recursive: true)
        return transform
    }

    func scan(_ home: TempHome, keep: Int = 2) async -> ScanOutput {
        var s = Settings(); s.keepIDEs = keep
        return await GradleIDEScanner().scan(home.context(s))
    }

    func item(_ out: ScanOutput, _ home: TempHome, _ rel: String) -> CleanupItem? {
        out.items.first { $0.path?.path == home.at(rel).path }
    }

    @Test func familyRecognition() {
        #expect(GradleIDEScanner.family(of: "android-studio-2025.1.1.1-mac_arm") == "Android Studio")
        #expect(GradleIDEScanner.family(of: "ideaIC-2025.2.6-aarch64") == "IntelliJ")
        #expect(GradleIDEScanner.family(of: "IU-243.1") == "IntelliJ")
        #expect(GradleIDEScanner.family(of: "RR-2025.1") == "RustRover")
        #expect(GradleIDEScanner.family(of: "pycharmPC-2025.1") == "PyCharm")
        #expect(GradleIDEScanner.family(of: "PY-2025.1") == "PyCharm")
        #expect(GradleIDEScanner.family(of: "goland-2025.1") == "GoLand")
        #expect(GradleIDEScanner.family(of: "WS-2025.1") == "WebStorm")
        #expect(GradleIDEScanner.family(of: "clion-2025.1") == "CLion")
        #expect(GradleIDEScanner.family(of: "kotlin-compiler-2.2.0") == nil)
        #expect(GradleIDEScanner.family(of: "pycharm") == nil)
    }

    @Test func keepsDistinctVersionsWithAllTheirCopies() async {
        let home = TempHome()
        // Newest version, unpacked under two Gradle caches → both copies kept.
        let new1 = unpack(home, gradle: "9.5.0", hash: "a1", name: "ideaIC-2025.2.6-aarch64", days: 1)
        let new2 = unpack(home, gradle: "8.14.3", hash: "a2", name: "ideaIC-2025.2.6-aarch64", days: 3)
        // Second version → kept.
        let mid = unpack(home, gradle: "9.5.0", hash: "b1", name: "ideaIC-2025.1.4-aarch64", days: 10)
        // Oldest version, also in two caches → both candidates (the old bug counted directories, not versions).
        let old1 = unpack(home, gradle: "9.5.0", hash: "c1", name: "ideaIC-2024.3.5-aarch64", days: 30)
        let old2 = unpack(home, gradle: "8.14.3", hash: "c2", name: "ideaIC-2024.3.5-aarch64", days: 40, marker: "product-info.json")

        let out = await scan(home)
        #expect(out.items.count == 5)
        for rel in [new1, new2, mid] { #expect(item(out, home, rel)?.disposition == .keep, "\(rel)") }
        for rel in [old1, old2] {
            let i = item(out, home, rel)
            #expect(i?.disposition == .remove, "\(rel)")
            #expect(i?.risk == .rebuildCost)
            #expect(i?.title == "ideaIC-2024.3.5-aarch64")
        }
        #expect(item(out, home, new1)?.detail == "kept · used 1 day ago (Gradle 9.5.0 cache)")
        #expect(item(out, home, old1)?.detail == "older IntelliJ version · last used 30 days ago (Gradle 9.5.0 cache)")
        #expect(item(out, home, old1)?.action == .deletePath(home.at(old1)))
    }

    @Test func familiesAreCountedSeparately() async {
        let home = TempHome()
        let idea = unpack(home, gradle: "9.5.0", hash: "i1", name: "ideaIC-2025.2.6", days: 50)
        let studio1 = unpack(home, gradle: "9.5.0", hash: "s1", name: "android-studio-2025.1.2", days: 1)
        let studio2 = unpack(home, gradle: "9.5.0", hash: "s2", name: "android-studio-2024.3.1", days: 2)
        let out = await scan(home, keep: 1)
        #expect(item(out, home, idea)?.disposition == .keep)     // only IntelliJ version, despite being oldest
        #expect(item(out, home, studio1)?.disposition == .keep)
        #expect(item(out, home, studio2)?.disposition == .remove)
        #expect(item(out, home, studio2)?.detail.hasPrefix("older Android Studio version") == true)
    }

    @Test func lastUsedIsNewestOfTransformAndIDEFolder() async {
        let home = TempHome()
        let a = unpack(home, gradle: "9.5.0", hash: "a", name: "ideaIC-2025.2.6", days: 20)
        let b = unpack(home, gradle: "9.5.0", hash: "b", name: "ideaIC-2025.1.1", days: 10)
        // The IDE folder of `a` was touched recently, its transform folder wasn't.
        home.age("\(a)/transformed/ideaIC-2025.2.6", days: 2)
        home.age(a, days: 20)
        let out = await scan(home, keep: 1)
        #expect(item(out, home, a)?.disposition == .keep)
        #expect(item(out, home, b)?.disposition == .remove)
    }

    @Test func ignoresFoldersThatAreNotIDEs() async {
        let home = TempHome()
        home.dir(".gradle/caches/9.5.0/transforms/x/transformed/ideaIC-2020.1/bin")   // no lib/Contents/product-info
        home.dir(".gradle/caches/9.5.0/transforms/y/transformed/some-library-1.0/lib") // not an IDE name
        let mac = unpack(home, gradle: "9.5.0", hash: "z", name: "IU-2025.2", days: 1, marker: "Contents")
        let out = await scan(home)
        #expect(out.items.count == 1)
        #expect(item(out, home, mac)?.disposition == .keep)
    }

    @Test func downloadedArchivesKeepNewestPerArtifact() async {
        let home = TempHome()
        let base = ".gradle/caches/modules-2/files-2.1"
        home.dir("\(base)/com.jetbrains.intellij.idea/ideaIC/2025.2.6", kb: 1, daysOld: 1)
        home.dir("\(base)/com.jetbrains.intellij.idea/ideaIC/2025.1.4", kb: 1, daysOld: 5)
        home.dir("\(base)/com.jetbrains.intellij.idea/ideaIC/2024.3.5", kb: 1, daysOld: 9)
        home.dir("\(base)/com.jetbrains.intellij.idea/ideaIU/2024.1", kb: 1, daysOld: 90)     // own artifact: kept
        home.dir("\(base)/com.google.android.studio/android-studio/2025.1", kb: 1, daysOld: 3)
        home.dir("\(base)/com.google.android.studio/android-studio/2024.1", kb: 1, daysOld: 4)
        home.dir("\(base)/org.jetbrains.kotlin/kotlin-stdlib/2.0.0", kb: 1, daysOld: 400)    // not an IDE group

        let out = await scan(home, keep: 1)
        let removed = out.items.filter { $0.disposition == .remove }.map(\.title).sorted()
        let kept = out.items.filter { $0.disposition == .keep }.map(\.title).sorted()
        #expect(removed == ["android-studio 2024.1", "ideaIC 2024.3.5", "ideaIC 2025.1.4"])
        #expect(kept == ["android-studio 2025.1", "ideaIC 2025.2.6", "ideaIU 2024.1"])
    }

    @Test func pluginVerifierKeepsNewest() async {
        let home = TempHome()
        home.dir(".pluginVerifier/ides/IC-2025.2", kb: 1, daysOld: 1)
        home.dir(".pluginVerifier/ides/IC-2025.1", kb: 1, daysOld: 2)
        home.dir(".pluginVerifier/ides/IC-2024.3", kb: 1, daysOld: 3)
        home.dir(".pluginVerifier/ides/IC-2024.2", kb: 1, daysOld: 4)
        let out = await scan(home)
        #expect(out.items.filter { $0.disposition == .keep }.map(\.title) == ["IC-2025.2", "IC-2025.1"])
        #expect(out.items.filter { $0.disposition == .remove }.map(\.title) == ["IC-2024.3", "IC-2024.2"])
        #expect(out.items.allSatisfy { $0.section == .gradleIDEs })
    }

    @Test func emptyHomeFindsNothing() async {
        #expect(await scan(TempHome()).items.isEmpty)
    }
}
