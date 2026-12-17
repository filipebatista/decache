import Foundation
import Testing
@testable import DecacheCore

@Suite("Settings migration")
struct SettingsMigrationTests {
    func decode(_ json: String) throws -> Settings {
        try JSONDecoder().decode(Settings.self, from: Data(json.utf8))
    }

    func names(_ sections: Set<SectionID>) -> String {
        "[" + sections.map { "\"\($0.rawValue)\"" }.sorted().joined(separator: ",") + "]"
    }

    @Test func newSectionIsOnWhenEverythingOlderWasOn() throws {
        let legacy = Set(SectionID.allCases).subtracting(SectionID.addedLater)
        let s = try decode("{\"enabledSections\":\(names(legacy))}")
        #expect(s.enabledSections.contains(.androidSDK))
    }

    @Test func newSectionStaysOffWhenTheUserNarrowedTheList() throws {
        let legacy = Set(SectionID.allCases).subtracting(SectionID.addedLater).subtracting([.docker])
        let s = try decode("{\"enabledSections\":\(names(legacy))}")
        #expect(!s.enabledSections.contains(.androidSDK))
        #expect(!s.enabledSections.contains(.docker))
    }

    @Test func turningTheNewSectionOffSticksAfterASave() throws {
        var s = Settings()
        s.enabledSections.remove(.androidSDK)
        let data = try JSONEncoder().encode(s)
        let back = try JSONDecoder().decode(Settings.self, from: data)
        #expect(!back.enabledSections.contains(.androidSDK))
        #expect(back.enabledSections.contains(.docker))
    }

    @Test func emptyFileGivesDefaults() throws {
        let s = try decode("{}")
        #expect(s.enabledSections == Set(SectionID.allCases))
    }
}
