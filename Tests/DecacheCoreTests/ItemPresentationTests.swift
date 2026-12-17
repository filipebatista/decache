import Foundation
import Testing
@testable import DecacheCore

@Suite("ItemPresentation")
struct ItemPresentationTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func ago(_ days: Int) -> Date { now.addingTimeInterval(-Double(days) * 86_400) }

    func item(risk: Risk = .none, lastUsed: Date? = nil, userState: Bool? = nil,
              disposition: Disposition = .remove, bytes: Int64 = 100,
              action: ItemAction? = .deletePath(URL(fileURLWithPath: "/tmp/x"))) -> CleanupItem {
        CleanupItem(section: .androidDevices, title: "x", detail: "d", bytes: bytes, disposition: disposition,
                    risk: risk, action: action, lastUsed: lastUsed, holdsUserState: userState)
    }

    @Test func userStateIsNeverBetterThanReview() {
        // An emulator idle for a year is still "review first".
        #expect(ItemPresentation.confidence(of: item(risk: .rebuildCost, lastUsed: ago(400), userState: true), now: now) == .review)
        #expect(ItemPresentation.confidence(of: item(risk: .dataLoss, lastUsed: ago(400)), now: now) == .review)
    }

    @Test func idleThresholdSeparatesSafeFromLikelySafe() {
        #expect(ItemPresentation.confidence(of: item(lastUsed: ago(30)), now: now) == .safe)
        #expect(ItemPresentation.confidence(of: item(lastUsed: ago(29)), now: now) == .likelySafe)
        #expect(ItemPresentation.confidence(of: item(lastUsed: ago(5)), now: now, safeIdleDays: 3) == .safe)
    }

    @Test func undatedCandidateIsSafeAndNonCandidatesHaveNoRating() {
        #expect(ItemPresentation.confidence(of: item(), now: now) == .safe)
        for d in [Disposition.keep, .blocked, .info] {
            #expect(ItemPresentation.confidence(of: item(disposition: d), now: now) == nil)
        }
    }

    @Test func permanenceFollowsActionAndDeletionMode() {
        var s = Settings()
        s.deletionMode = .trash
        let path = item()
        let cmd = item(action: .command(executable: "docker", arguments: ["system", "prune"]))
        #expect(!ItemPresentation.isPermanent(path, settings: s))
        #expect(ItemPresentation.isPermanent(cmd, settings: s))      // commands never use the Trash
        s.deletionOverrides[.androidDevices] = .delete
        #expect(ItemPresentation.isPermanent(path, settings: s))     // per-section override
        #expect(!ItemPresentation.isPermanent(item(action: nil), settings: s))
    }

    @Test func lastUsedText() {
        #expect(ItemPresentation.lastUsedText(ago(0), now: now) == "today")
        #expect(ItemPresentation.lastUsedText(ago(1), now: now) == "1 day ago")
        #expect(ItemPresentation.lastUsedText(ago(9), now: now) == "9 days ago")
        #expect(ItemPresentation.lastUsedText(ago(21), now: now) == "3 weeks ago")
        #expect(ItemPresentation.lastUsedText(ago(150), now: now) == "5 months ago")
        #expect(ItemPresentation.lastUsedText(ago(800), now: now) == "2 years ago")
    }

    @Test func plainLineAddsAgeOnlyWhenDetailDoesNotSayIt() {
        var a = item(lastUsed: ago(8)); a.detail = "Derived data"
        #expect(ItemPresentation.plainLine(for: a, now: now) == "Derived data · used 8 days ago")
        var b = item(lastUsed: ago(8)); b.detail = "last used 8 days ago · android-34"
        #expect(ItemPresentation.plainLine(for: b, now: now) == "last used 8 days ago · android-34")
        var c = item(); c.detail = "No emulator uses it"
        #expect(ItemPresentation.plainLine(for: c, now: now) == "No emulator uses it")
    }

    @Test func safeNowIsSmallerThanFound() {
        let items = [
            item(lastUsed: ago(90), bytes: 500),                         // safe
            item(lastUsed: ago(2), bytes: 300),                          // likely safe
            item(risk: .rebuildCost, userState: true, bytes: 9_000),     // review
            item(disposition: .keep, bytes: 7_000),                      // not a candidate
            item(lastUsed: ago(90), bytes: 40, action: nil),             // info-like, no action
        ]
        #expect(ItemPresentation.safeNowBytes(in: items, now: now) == 500)
        #expect(ItemPresentation.foundBytes(in: items) == 500 + 300 + 9_000 + 40)
    }
}
