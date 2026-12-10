import Foundation
import Testing
@testable import DecacheCore
import DecacheTestSupport

@Suite("JetBrainsScanner")
struct JetBrainsScannerTests {

    @Test func keepsNewestPerProductWithMergedIntelliJAndNumericOrder() async {
        let home = TempHome()
        let caches = "Library/Caches/JetBrains"
        for name in ["IntelliJIdea2026.2", "IdeaIC2025.1", "IdeaIU2026.1",
                     "RustRover2026.9", "RustRover2026.10",
                     "AndroidStudio2025.1", "Toolbox", "Gradle", "IntelliJIdea2026"] {
            home.dir("\(caches)/\(name)", kb: 1)
        }
        home.dir("\(caches)/Toolbox/backup", kb: 1)
        home.dir("\(caches)/Toolbox/download", kb: 1)
        home.dir("Library/Logs/JetBrains/AndroidStudio2024.3")
        home.dir("Library/Logs/JetBrains/AndroidStudio2025.1")

        let out = await JetBrainsScanner().scan(home.context(runner: FakeProcessRunner()))
        let titles = Set(out.items.map(\.title))
        #expect(titles == ["IdeaIC2025.1", "IdeaIU2026.1", "RustRover2026.9", "AndroidStudio2024.3",
                           "Toolbox/backup", "Toolbox/download"])
        #expect(out.items.allSatisfy { $0.disposition == .remove && $0.risk == .none && $0.section == .jetbrains })
        let ic = out.items.first { $0.title == "IdeaIC2025.1" }!
        #expect(ic.detail == "older version — IntelliJIdea2026.2 is present")
        #expect(out.items.first { $0.title == "RustRover2026.9" }!.detail.contains("RustRover2026.10"))
        #expect(out.items.first { $0.title == "Toolbox/backup" }!.detail == "Toolbox rollback copies")
        #expect(out.items.first { $0.title == "Toolbox/download" }!.detail == "Toolbox installer downloads")
        #expect(ic.action == .deletePath(home.at("\(caches)/IdeaIC2025.1")))
    }

    @Test func emptyWhenNothingInstalled() async {
        let home = TempHome()
        let out = await JetBrainsScanner().scan(home.context(runner: FakeProcessRunner()))
        #expect(out.items.isEmpty)
    }

    @Test func versionParsing() {
        #expect(JetBrainsScanner.VersionedFolder("IdeaIU2026.1")?.product == "IntelliJIdea")
        #expect(JetBrainsScanner.VersionedFolder("Toolbox") == nil)
        #expect(JetBrainsScanner.VersionedFolder("Idea26.1") == nil)
        let a = JetBrainsScanner.VersionedFolder("PyCharm2026.10")!, b = JetBrainsScanner.VersionedFolder("PyCharm2026.9")!
        #expect(a.isNewer(than: b) && !b.isNewer(than: a))
    }
}
