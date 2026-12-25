#if os(macOS)
import XCTest
@testable import RelayiumAppKit

final class InboxTimelineWindowTests: XCTestCase {
    private func entry(_ n: Int) -> InboxTimelineEntry {
        .received(taskID: String(n), peerDeviceID: "peer", peerNameSnapshot: "Peer",
                  kind: .message, at: Date(timeIntervalSince1970: Double(n)),
                  messageID: String(n), byteCount: 1)
    }

    func testConversationOpensAtLatestOrAroundTheHitAndGrowsInEitherDirection() throws {
        let entries = (0..<10_000).reversed().map(entry)
        let initial = InboxTimelineWindow.open(entries, focusID: nil)
        let displayed = initial.visible(in: entries).reversed()
        XCTAssertEqual(displayed.first?.id, "r:9970")
        XCTAssertEqual(displayed.last?.id, "r:9999")
        XCTAssertEqual(initial, InboxTimelineWindow.open(entries, focusID: "r:gone"))
        for id in ["r:0", "r:9", "r:10", "r:5000", "r:9970", "r:9999"] {
            let window = InboxTimelineWindow.open(entries, focusID: id)
            let slice = window.visible(in: entries)
            XCTAssertTrue(slice.contains { $0.id == id })
            XCTAssertLessThanOrEqual(slice.count, 60)
            let newer = window.newer(in: entries).visible(in: entries)
            XCTAssertEqual(newer.endIndex, slice.endIndex)
            XCTAssertEqual(newer.startIndex, max(0, slice.startIndex - 30))
            if let older = window.next(in: entries)?.visible(in: entries) {
                XCTAssertEqual(older.startIndex, slice.startIndex)
                XCTAssertEqual(older.endIndex, min(entries.count, slice.endIndex + 30))
            } else {
                XCTAssertEqual(slice.endIndex, entries.count)
            }
        }
    }

    func testReadingDistinguishesNewActivityFromStateChangesAndDeletion() {
        var navigation = InboxTimelineNavigation()
        let top = InboxTimelineWindow.Cursor(entry(20))
        navigation.updateNewest(top)
        XCTAssertEqual(navigation.position, .latest)
        navigation.position = .history
        var updated = entry(20)
        updated.readAt = Date()
        navigation.updateNewest(.init(updated))
        navigation.updateNewest(.init(entry(19)))
        XCTAssertEqual(navigation.position, .history)
        navigation.updateNewest(top)
        XCTAssertEqual(navigation.position, .newActivity)
        navigation.updateNewest(.init(entry(21)))
        XCTAssertEqual(navigation.position, .newActivity)
    }

    func testPrependingOlderRowsKeepsThePartiallyVisibleLineInPlace() {
        for rowHeight: CGFloat in [70, 224, 402] {
            let frame = CGRect(x: 0, y: -38, width: 400, height: rowHeight)
            let anchor = InboxTimelineAnchor(id: "r:29", frame: frame, height: 289)
            XCTAssertEqual(anchor.y * (289 - rowHeight), frame.minY, accuracy: 0.01)
            XCTAssertTrue(InboxTimelineAnchor(id: "r:29", frame: frame, height: rowHeight).y.isFinite)
        }
    }

    func testAllPagesInOrderIncludingPartialLastPage() {
        for count in [0, 1, 29, 30, 31, 60, 61, 1_000, 10_000] {
            let entries = (0..<count).reversed().map(entry)
            var window = InboxTimelineWindow(entries)
            var loaded = 0
            var ids = [String]()
            repeat {
                let page = window.visible(in: entries)
                XCTAssertEqual(page.count, min(180, count, loaded + 30))
                XCTAssertLessThanOrEqual(page.startIndex, loaded)
                ids.append(contentsOf: page[loaded...].map(\.id))
                loaded = page.endIndex
                guard let next = window.next(in: entries) else { break }
                XCTAssertGreaterThan(next.visible(in: entries).endIndex, loaded)
                window = next
            } while loaded < count
            XCTAssertNil(window.next(in: entries))
            XCTAssertEqual(ids, entries.map(\.id))
            while window.visible(in: entries).startIndex > 0 {
                let old = window.visible(in: entries)
                window = window.newer(in: entries)
                let page = window.visible(in: entries)
                XCTAssertLessThanOrEqual(page.count, 180)
                XCTAssertEqual(page.startIndex, max(0, old.startIndex - 30))
                XCTAssertTrue(page.contains(old.first!))
            }
        }
    }

    func testInsertionKeepsOldestLoadedRowAndUpdatesUseCurrentSnapshot() throws {
        var entries = (0..<100).reversed().map(entry)
        let first = InboxTimelineWindow(entries)
        let second = try XCTUnwrap(first.next(in: entries))
        entries.insert(contentsOf: (100..<140).reversed().map(entry), at: 0)
        entries[42].readAt = Date()
        XCTAssertEqual(first.visible(in: entries).last?.id, "r:70")
        XCTAssertEqual(second.visible(in: entries).count, 100)
        XCTAssertEqual(second.visible(in: entries).first?.id, "r:139")
        XCTAssertNotNil(second.visible(in: entries)[42].readAt)

        // Deleting the cursor itself must neither reset the list nor resurrect it.
        entries.remove(at: 99)
        XCTAssertEqual(second.visible(in: entries).last?.id, "r:41")
        let next = try XCTUnwrap(second.next(in: entries))
        XCTAssertEqual(next.visible(in: entries).last?.id, "r:10")
        XCTAssertEqual(next.visible(in: []).count, 0)
    }

    func testEqualDatesUseTheStoreTieBreakAndSearchCanReachOlderRows() {
        let entries = (0..<101).reversed().map { n in
            InboxTimelineEntry.sent(jobID: String(100 + n), peerDeviceID: "peer",
                                    peerNameSnapshot: "Peer", kind: .message,
                                    at: Date(timeIntervalSince1970: 1), byteCount: 1)
        }
        XCTAssertEqual(InboxTimelineWindow(entries).visible(in: entries).last?.id, "s:171")
        let focused = InboxTimelineWindow(entries, focusID: "s:124")
        XCTAssertEqual(focused.visible(in: entries).count, 25)
        XCTAssertEqual(focused.visible(in: entries).first?.id, "s:124")
        XCTAssertNil(focused.next(in: entries))
        let missing = InboxTimelineWindow(entries, focusID: "s:gone")
        XCTAssertEqual(missing.visible(in: entries).count, 30)
    }

    func testDeepHitIsFirstAndRemainsReachableAfterPrependAndDeletion() throws {
        var entries = (0..<10_000).reversed().map(entry)
        for index in [0, 29, 30, 5000, 9989, 9990, 9991, 9999] {
            let window = InboxTimelineWindow(entries, focusID: entries[index].id)
            let page = window.visible(in: entries)
            XCTAssertEqual(page.startIndex, index)
            XCTAssertEqual(page.count, min(30, entries.count - index))
            XCTAssertEqual(window.newer(in: entries).visible(in: entries).startIndex, max(0, index - 30))
        }
        let deep = InboxTimelineWindow(entries, focusID: "r:10")
        entries.insert(entry(10_000), at: 0)
        entries.removeAll { $0.id == "r:11" }
        XCTAssertEqual(deep.visible(in: entries).first?.id, "r:10")
        XCTAssertNil(deep.next(in: entries))
        entries.removeLast(11)
        XCTAssertEqual(deep.visible(in: entries).count, 30)
        XCTAssertEqual(deep.visible(in: entries).last?.id, "r:12")
    }

    func testSearchCanPageInBothDirectionsWithoutSkippingRows() throws {
        let entries = (0..<103).reversed().map(entry)
        var window = InboxTimelineWindow(entries, focusID: "r:45")
        window = try XCTUnwrap(window.next(in: entries))
        XCTAssertNil(window.next(in: entries))
        for _ in 0..<2 { window = window.newer(in: entries) }
        XCTAssertEqual(Array(window.visible(in: entries)), entries)
    }
}
#endif
