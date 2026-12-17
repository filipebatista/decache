import Foundation
import Testing
@testable import DecacheCore
import DecacheTestSupport

@Suite("Access check for project folders")
struct AccessCheckTests {
    /// Makes `Projects` unreadable. Returns false when the test runs with rights that ignore permissions (root).
    private func lockProjects(_ home: TempHome) -> Bool {
        home.dir("Projects")
        try? FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: home.at("Projects").path)
        return FileSystem(home: home.url).isUnreadableDirectory(home.at("Projects"))
    }
    private func unlock(_ home: TempHome) {
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: home.at("Projects").path)
    }

    @Test func unreadableFolderIsNotTheSameAsEmpty() {
        let home = TempHome()
        home.dir("Empty")
        let fs = FileSystem(home: home.url)
        #expect(!fs.isUnreadableDirectory(home.at("Empty")))
        #expect(!fs.isUnreadableDirectory(home.at("Missing")))
        guard lockProjects(home) else { return }
        defer { unlock(home) }
        #expect(fs.isUnreadableDirectory(home.at("Projects")))
    }

    @Test func sectionBecomesUnavailableWhenEveryProjectFolderIsBlocked() {
        let home = TempHome()
        guard lockProjects(home) else { return }
        defer { unlock(home) }
        var settings = Settings()
        settings.projectRoots = ["~/Projects"]
        let ctx = home.context(settings)
        let out = Engine.checkAccess(ScanOutput(notes: ["No gradle-wrapper.properties found"]),
                                     section: .gradleVersions, context: ctx)
        #expect(out.unavailable == "No access to Projects")
        #expect(out.notes.first?.contains("Full Disk Access") == true)
    }

    @Test func someBlockedFoldersOnlyAddANote() {
        let home = TempHome()
        home.dir("Other")
        guard lockProjects(home) else { return }
        defer { unlock(home) }
        var settings = Settings()
        settings.projectRoots = ["~/Projects", "~/Other"]
        let ctx = home.context(settings)
        let out = Engine.checkAccess(ScanOutput(), section: .projectBuilds, context: ctx)
        #expect(out.unavailable == nil)
        #expect(out.notes.contains { $0.contains("Skipped Projects") })
    }

    @Test func sectionsThatIgnoreProjectFoldersAreUntouched() {
        let home = TempHome()
        guard lockProjects(home) else { return }
        defer { unlock(home) }
        var settings = Settings()
        settings.projectRoots = ["~/Projects"]
        let out = Engine.checkAccess(ScanOutput(notes: ["x"]), section: .xcode, context: home.context(settings))
        #expect(out.unavailable == nil && out.notes == ["x"])
    }

    @Test func readableFoldersChangeNothing() {
        let home = TempHome()
        home.dir("Projects")
        var settings = Settings()
        settings.projectRoots = ["~/Projects"]
        let out = Engine.checkAccess(ScanOutput(notes: ["a"]), section: .worktrees, context: home.context(settings))
        #expect(out.unavailable == nil && out.notes == ["a"])
    }
}
