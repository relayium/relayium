import XCTest
@testable import RelayiumAppKit

final class CollectionCheckTests: XCTestCase {
    func testMovedFolderMustMatchEveryFileWithoutFollowingLinks() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root.appendingPathComponent("folder"), withIntermediateDirectories: true)
        let leaf = root.appendingPathComponent("folder/a")
        let empty = root.appendingPathComponent("empty")
        let check = try CollectionCheck(files: [.init(name: "empty", size: 0),
            .init(name: "folder/a", size: 2), .init(name: "b", size: 1)])
        try check.consume([1])
        XCTAssertThrowsError(try check.matches(directory: root))
        try check.consume([2, 3])
        try Data([1, 2]).write(to: leaf)
        try Data([3]).write(to: root.appendingPathComponent("b"))
        XCTAssertFalse(try check.matches(directory: root))
        try Data().write(to: empty)
        XCTAssertTrue(try check.matches(directory: root))
        let alias = root.appendingPathExtension("link")
        defer { try? fm.removeItem(at: alias) }
        try fm.createSymbolicLink(at: alias, withDestinationURL: root)
        XCTAssertThrowsError(try check.matches(directory: alias))
        try Data([1, 4]).write(to: leaf)
        XCTAssertFalse(try check.matches(directory: root))
        XCTAssertEqual(try Data(contentsOf: leaf), Data([1, 4]))
        try fm.removeItem(at: leaf)
        try fm.createSymbolicLink(at: leaf, withDestinationURL: empty)
        XCTAssertFalse(try check.matches(directory: root))
    }
}
