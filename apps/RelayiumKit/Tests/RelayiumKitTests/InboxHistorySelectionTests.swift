#if os(macOS)
import XCTest
@testable import RelayiumAppKit

final class InboxHistorySelectionTests: XCTestCase {
    func testRangeIsBoundToOriginalPeerAndExcludesUnsettledSends() {
        let clock = Date(timeIntervalSince1970: 1_700_000_000)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let next = calendar.dateInterval(of: .day, for: clock)!.end
        func row(_ id: String, _ at: Date, files: Bool = false,
                 sent: InboxTimelineEntry.SentState? = nil) -> InboxTimelineEntry {
            InboxTimelineEntry(id: id, peerDeviceID: "a", direction: sent == nil ? .received : .sent,
                kind: files ? .files : .message, at: at, peerNameSnapshot: "same", byteCount: 1,
                jobID: sent == nil ? nil : id, sentState: sent)
        }
        let entries = [row("next", next), row("edge", next.addingTimeInterval(-1)),
                       row("file", clock, files: true), row("ok", clock, sent: .saved)]
            + InboxTimelineEntry.SentState.allCases.filter { $0 != .saved }.map { row($0.rawValue, clock, sent: $0) }
        func peer(_ name: String, extra: [InboxTimelineEntry] = []) -> InboxConversation {
            .init(peerDeviceID: name, peerNameSnapshot: "same", entries: entries + extra)
        }
        let before = InboxHistorySelection(peer("a"), through: clock, calendar: calendar)
        XCTAssertEqual(before.ids, ["file","edge","ok"])
        XCTAssertEqual(before.remaining(in: peer("a", extra: [row("late", clock)])), before.ids)
        XCTAssertTrue(before.remaining(in: peer("b")).isEmpty)
        XCTAssertTrue(before.remaining(in: nil).isEmpty)
        XCTAssertEqual(InboxHistorySelection(peer("a"), filter: .files).ids, ["file"])
        XCTAssertEqual(InboxHistorySelection(peer("a"), filter: .messages).ids, ["edge","ok","next"])
        XCTAssertEqual(InboxHistorySelection(peer("a"), selected: ["edge","never","created"]).ids, ["edge"])
    }
}
#endif
