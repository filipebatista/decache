import Foundation
import Testing
@testable import DecacheCore
@testable import DecacheAppModel

@Suite("ReviewFilter")
struct ReviewFilterTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func ago(_ days: Int) -> Date { now.addingTimeInterval(-Double(days) * 86_400) }
    let url = URL(fileURLWithPath: "/tmp/x")

    func items() -> [CleanupItem] {
        [
            .removal(.gradleVersions, path: url, title: "old", detail: "unused", bytes: 10, lastUsed: ago(90)),
            .removal(.gradleVersions, path: url, title: "recent", detail: "cache", bytes: 20, lastUsed: ago(2)),
            .removal(.androidDevices, path: url, title: "emulator", detail: "idle", bytes: 30, risk: .rebuildCost,
                     lastUsed: ago(90), holdsUserState: true),
            .kept(.gradleVersions, path: nil, title: "in use", detail: "kept", bytes: 40),
        ]
    }

    @Test func eachFilterPicksItsRows() {
        let all = items()
        #expect(all.filter { ReviewFilter.all.includes($0, now: now) }.count == 4)
        #expect(all.filter { ReviewFilter.safe.includes($0, now: now) }.map(\.title) == ["old", "recent"])
        #expect(all.filter { ReviewFilter.review.includes($0, now: now) }.map(\.title) == ["emulator"])
    }

    @Test func counts() {
        let c = ReviewFilter.counts(in: items(), now: now)
        #expect(c[.all] == 4 && c[.safe] == 2 && c[.review] == 1)
    }

    @Test func infoRowsAreNotCounted() {
        let info = CleanupItem(section: .docker, title: "Images", detail: "1 GB total", bytes: 1, disposition: .info)
        let c = ReviewFilter.counts(in: items() + [info], now: now)
        #expect(c[.all] == 4 && c[.safe] == 2 && c[.review] == 1)
    }
}
