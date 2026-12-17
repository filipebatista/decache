import Foundation
import Testing
@testable import DecacheCore
import DecacheTestSupport

@Suite("AndroidSDKScanner")
struct AndroidSDKScannerTests {
    typealias Refs = AndroidSDKScanner.References

    func refs(_ text: String) -> Refs { AndroidSDKScanner.references(inGradleFile: text) }

    @Test func readsCompileSdkInTheCommonForms() {
        #expect(refs("android { compileSdk = 35 }").compileSDKs == [35])
        #expect(refs("android { compileSdk 34 }").compileSDKs == [34])
        #expect(refs("android { compileSdkVersion 33 }").compileSDKs == [33])
        #expect(refs("android { compileSdkVersion = 32 }").compileSDKs == [32])
        #expect(refs("android { compileSdkVersion(\"android-31\") }").compileSDKs == [31])
        #expect(refs("android { compileSdkVersion 'android-30' }").compileSDKs == [30])
        #expect(refs("[versions]\nandroid-compileSdk = \"35\"\n").compileSDKs == [35])
        #expect(refs("[versions]\ncompile-sdk = \"34\"\n").compileSDKs == [34])
        #expect(refs("android { compileSdk { version = release(36) } }").compileSDKs == [36])
        #expect(refs("ext { compileSdkVersion = 29 }").compileSDKs == [29])
    }

    @Test func ignoresReferencesItCannotResolve() {
        #expect(refs("compileSdk = libs.versions.compileSdk.get().toInt()").compileSDKs.isEmpty)
        #expect(refs("compileSdkVersion rootProject.ext.compileSdkVersion").compileSDKs.isEmpty)
        #expect(refs("minSdk = 24\ntargetSdk = 35").compileSDKs.isEmpty)
    }

    @Test func readsNdkAndBuildTools() {
        #expect(refs("ndkVersion = \"27.0.12077973\"").ndkVersions == ["27.0.12077973"])
        #expect(refs("ndkVersion \"25.1.8937393\"").ndkVersions == ["25.1.8937393"])
        #expect(refs("android.ndkVersion=26.1.10909125\n").ndkVersions == ["26.1.10909125"])
        #expect(refs("[versions]\nndk = \"28.0.12433566\"\n").ndkVersions == ["28.0.12433566"])
        #expect(refs("buildToolsVersion \"34.0.0\"").buildTools == ["34.0.0"])
        #expect(refs("buildToolsVersion = \"35.0.0\"").buildTools == ["35.0.0"])
    }

    @Test func recognisesAndroidFiles() {
        #expect(refs("plugins { id(\"com.android.application\") }").isAndroid)
        #expect(refs("kotlin { }\n").isAndroid == false)
    }

    @Test func platformNames() {
        #expect(AndroidSDKScanner.platformAPI("android-34") == 34)
        #expect(AndroidSDKScanner.platformAPI("android-34-ext10") == 34)
        #expect(AndroidSDKScanner.platformAPI("android-VanillaIceCream") == nil)
        #expect(AndroidSDKScanner.platformAPI("other") == nil)
    }

    func project(_ home: TempHome) {
        home.file("Projects/app/build.gradle.kts", contents: """
            plugins { id("com.android.application") }
            android { compileSdk = 34; ndkVersion = "27.0.12077973" }
            """)
        home.file("StudioProjects/lib/build.gradle", contents: """
            android { compileSdkVersion 35
              buildToolsVersion "34.0.0" }
            """)
    }

    func sdk(_ home: TempHome) {
        let base = "Library/Android/sdk"
        for api in ["android-33", "android-34", "android-35", "android-36", "android-VanillaIceCream"] {
            home.dir("\(base)/platforms/\(api)", kb: 1)
        }
        for v in ["33.0.1", "34.0.0", "35.0.0", "36.0.0"] { home.dir("\(base)/build-tools/\(v)", kb: 1) }
        for v in ["25.1.8937393", "26.1.10909125", "27.0.12077973", "28.0.1"] { home.dir("\(base)/ndk/\(v)", kb: 1) }
    }

    func disposition(_ out: ScanOutput, _ name: String) -> Disposition? {
        out.items.first { $0.path?.lastPathComponent == name }?.disposition
    }

    @Test func keepsWhatProjectsNameAndTheNewestOfEach() async {
        let home = TempHome()
        project(home)
        sdk(home)
        let out = await AndroidSDKScanner().scan(home.context())

        // Platforms: 34 and 35 are named, 36 is the newest installed, the preview is kept, 33 goes.
        #expect(disposition(out, "android-33") == .remove)
        #expect(disposition(out, "android-34") == .keep)
        #expect(disposition(out, "android-35") == .keep)
        #expect(disposition(out, "android-36") == .keep)
        #expect(disposition(out, "android-VanillaIceCream") == .keep)
        // Build-tools: 34.0.0 is named, 35 and 36 are the two newest, 33.0.1 goes.
        #expect(disposition(out, "33.0.1") == .remove)
        #expect(disposition(out, "34.0.0") == .keep)
        #expect(disposition(out, "35.0.0") == .keep)
        #expect(disposition(out, "36.0.0") == .keep)
        // NDK: 27 is named, 28 is the newest, the two older ones go.
        #expect(disposition(out, "25.1.8937393") == .remove)
        #expect(disposition(out, "26.1.10909125") == .remove)
        #expect(disposition(out, "27.0.12077973") == .keep)
        #expect(disposition(out, "28.0.1") == .keep)

        let removed = out.items.filter { $0.disposition == .remove }
        #expect(removed.count == 4)
        #expect(removed.allSatisfy { $0.risk == .rebuildCost && $0.consequence != nil && $0.rebuildCommand != nil })
        #expect(removed.first { $0.title == "Build-tools 33.0.1" }?.rebuildCommand == "sdkmanager \"build-tools;33.0.1\"")
        #expect(out.notes.first == "Your projects name: API 34, 35 · NDK 27.0.12077973 · build-tools 34.0.0")
    }

    @Test func skipsWhenNoAndroidProjectIsFound() async {
        let home = TempHome()
        home.file("Projects/web/build.gradle", contents: "plugins { id 'java' }")
        sdk(home)
        let out = await AndroidSDKScanner().scan(home.context())
        #expect(out.items.isEmpty)
        #expect(out.notes == ["No Android projects found in your project folders — skipped for safety"])
    }

    @Test func noSdkNoItems() async {
        let home = TempHome()
        project(home)
        let out = await AndroidSDKScanner().scan(home.context())
        #expect(out.items.isEmpty && out.notes == ["No Android SDK found"])
    }

    @Test func buildOutputAndHiddenToolFoldersAreNotSearched() async {
        let home = TempHome()
        home.file("Projects/app/build/generated/build.gradle", contents: "compileSdk = 33 // com.android")
        home.file("Projects/app/node_modules/x/build.gradle", contents: "compileSdk = 33 // com.android")
        sdk(home)
        let out = await AndroidSDKScanner().scan(home.context())
        // Nothing real names an API level, and no Android project exists outside the skipped folders.
        #expect(out.items.isEmpty)
    }
}
