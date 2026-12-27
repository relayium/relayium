#if os(macOS)
import XCTest
@testable import RelayiumAppKit

final class InboxDeviceNotesTests: XCTestCase {
    func testLocalOnlyAndAccountScoped() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var a = InboxDeviceNotes(root: root, account: "alice")
        try a.set("  工作电脑  ", for: "same-suffix")
        XCTAssertEqual(a.note("same-suffix"), "工作电脑")
        XCTAssertNil(a.note("other-suffix"))
        XCTAssertNil(InboxDeviceNotes(root: root, account: "bob").note("same-suffix"))
        var copy = InboxDeviceNotes(root: root, account: "alice")
        XCTAssertEqual(copy.note("same-suffix"), "工作电脑")
        XCTAssertThrowsError(try copy.set("spoof\u{202e}xyz", for: "same-suffix"))
        XCTAssertThrowsError(try copy.set(String(repeating: "x", count: 41), for: "same-suffix"))
        XCTAssertEqual(copy.note("same-suffix"), "工作电脑")
        let folder = root.appendingPathComponent("DeviceInboxNotes")
        let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first)
        XCTAssertFalse(file.path.contains("alice"))
        XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("same-suffix"))
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o600)
        try copy.set("", for: "same-suffix")
        XCTAssertNil(InboxDeviceNotes(root: root, account: "alice").note("same-suffix"))
        try Data([1]).write(to: file)
        var damaged = InboxDeviceNotes(root: root, account: "alice")
        XCTAssertThrowsError(try damaged.set("work", for: "other"))
        XCTAssertEqual(try Data(contentsOf: file), Data([1]))
    }
}
#endif
