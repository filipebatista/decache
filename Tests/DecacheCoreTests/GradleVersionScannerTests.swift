import Foundation
import Testing
@testable import DecacheCore
import DecacheTestSupport

@Suite("GradleVersionScanner")
struct GradleVersionScannerTests {

    func wrapper(_ home: TempHome, _ project: String, _ dist: String) {
        home.file("\(project)/gradle/wrapper/gradle-wrapper.properties", contents: """
            distributionBase=GRADLE_USER_HOME
            distributionUrl=https\\://services.gradle.org/distributions/\(dist)
            zipStorePath=wrapper/dists
            """)
    }

    func disposition(_ out: ScanOutput, _ home: TempHome, _ rel: String) -> Disposition? {
        out.items.first { $0.path?.path == home.at(rel).path }?.disposition
    }

    @Test func parsesVersions() {
        #expect(GradleVersionScanner.versions(inWrapperProperties: "distributionUrl=https\\://x/gradle-8.14.3-bin.zip") == ["8.14.3"])
        #expect(GradleVersionScanner.versions(inWrapperProperties: "distributionUrl=https\\://x/gradle-9.5.0-all.zip") == ["9.5.0"])
        #expect(GradleVersionScanner.versions(inWrapperProperties: "distributionUrl=https\\://x/gradle-9.0.0-rc-1-bin.zip") == ["9.0.0-rc-1"])
        #expect(GradleVersionScanner.versions(inWrapperProperties: "distributionUrl=https\\://x/custom.zip").isEmpty)
        #expect(GradleVersionScanner.wrapperDistVersion("gradle-8.14.3-bin") == "8.14.3")
        #expect(GradleVersionScanner.wrapperDistVersion("gradle-9.0.0-rc-1-all") == "9.0.0-rc-1")
        #expect(GradleVersionScanner.wrapperDistVersion("other") == nil)
    }

    @Test func usedAndUnusedVersions() async {
        let home = TempHome()
        wrapper(home, "Projects/app", "gradle-9.5.0-bin.zip")
        wrapper(home, "StudioProjects/lib", "gradle-8.14.3-all.zip")
        wrapper(home, "Projects/beta", "gradle-9.0.0-rc-1-bin.zip")
        for v in ["9.5.0", "8.14.3", "9.3.1", "9.0.0-rc-1"] { home.dir(".gradle/caches/\(v)", kb: 1) }
        home.dir(".gradle/caches/modules-2", kb: 1)    // not a version folder
        home.dir(".gradle/caches/jars-9", kb: 1)       // not a version folder
        home.dir(".gradle/wrapper/dists/gradle-9.5.0-bin/abc", kb: 1)
        home.dir(".gradle/wrapper/dists/gradle-8.14.3-all/abc", kb: 1)
        home.dir(".gradle/wrapper/dists/gradle-8.10-all/abc", kb: 1)
        home.dir(".gradle/daemon/9.5.0", kb: 1)
        home.dir(".gradle/daemon/8.10", kb: 1)

        let out = await GradleVersionScanner().scan(home.context())
        #expect(out.notes == ["In use: 8.14.3, 9.0.0-rc-1, 9.5.0"])
        #expect(disposition(out, home, ".gradle/caches/9.5.0") == .keep)
        #expect(disposition(out, home, ".gradle/caches/8.14.3") == .keep)
        #expect(disposition(out, home, ".gradle/caches/9.0.0-rc-1") == .keep)
        #expect(disposition(out, home, ".gradle/caches/9.3.1") == .remove)
        #expect(disposition(out, home, ".gradle/caches/modules-2") == nil)
        #expect(disposition(out, home, ".gradle/caches/jars-9") == nil)
        #expect(disposition(out, home, ".gradle/wrapper/dists/gradle-9.5.0-bin") == .keep)
        #expect(disposition(out, home, ".gradle/wrapper/dists/gradle-8.14.3-all") == .keep)
        #expect(disposition(out, home, ".gradle/wrapper/dists/gradle-8.10-all") == .remove)
        #expect(disposition(out, home, ".gradle/daemon/9.5.0") == nil)   // used daemon logs aren't listed
        #expect(disposition(out, home, ".gradle/daemon/8.10") == .remove)

        let cache = out.items.first { $0.path?.lastPathComponent == "9.3.1" }
        #expect(cache?.detail == "unused Gradle 9.3.1")
        #expect(cache?.risk == .rebuildCost)
        let daemon = out.items.first { $0.path?.path == home.at(".gradle/daemon/8.10").path }
        #expect(daemon?.detail == "daemon logs, Gradle 8.10")
        #expect(daemon?.risk == Risk.none)
    }

    @Test func nothingRemovedWithoutWrapperFiles() async {
        let home = TempHome()
        home.dir("Projects/app/src", kb: 1)
        home.dir(".gradle/caches/9.3.1", kb: 1)
        home.dir(".gradle/wrapper/dists/gradle-9.3.1-bin", kb: 1)
        home.dir(".gradle/daemon/9.3.1", kb: 1)
        let out = await GradleVersionScanner().scan(home.context())
        #expect(out.items.isEmpty)
        #expect(out.notes == ["No gradle-wrapper.properties found in your project folders — skipped for safety"])
    }

    @Test func ignoresWrappersInPrunedFoldersAndTooDeep() async {
        let home = TempHome()
        wrapper(home, "Projects/app", "gradle-9.5.0-bin.zip")
        wrapper(home, "Projects/web/node_modules/pkg", "gradle-7.6-bin.zip")
        wrapper(home, "Projects/app/build/tmp", "gradle-7.5-bin.zip")
        wrapper(home, "Projects/app/.git/x", "gradle-7.4-bin.zip")
        // File at depth 7 below the root (a/b/c/d/gradle/wrapper/file) — beyond find -maxdepth 6.
        wrapper(home, "Projects/a/b/c/d", "gradle-7.3-bin.zip")
        // Depth 6 exactly (x/y/z/gradle/wrapper/file) is found.
        wrapper(home, "Projects/x/y/z", "gradle-7.2-bin.zip")
        for v in ["9.5.0", "7.6", "7.5", "7.4", "7.3", "7.2"] { home.dir(".gradle/caches/\(v)", kb: 1) }

        let out = await GradleVersionScanner().scan(home.context())
        #expect(out.notes == ["In use: 7.2, 9.5.0"])
        for v in ["7.6", "7.5", "7.4", "7.3"] { #expect(disposition(out, home, ".gradle/caches/\(v)") == .remove, "\(v)") }
        #expect(disposition(out, home, ".gradle/caches/7.2") == .keep)
    }
}
