#if DEBUG && os(macOS)
import XCTest
import UniformTypeIdentifiers
@testable import RelayiumAppKit

/// Exercise the same Foundation provider callbacks as the iOS PasteButton.
/// No interaction with a system or shared pasteboard.
@MainActor
final class ConversationPasteTests: XCTestCase {
    private func provider(_ name: String?, type: UTType = .png) -> NSItemProvider {
        let item = NSItemProvider()
        item.suggestedName = name
        item.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .all) { done in
            done(Data([3, 2, 1]), nil)
            return nil
        }
        return item
    }

    func testTransientProviderDataRemainsUntilCleared() async throws {
        var batch: ConversationPaste? = try await ConversationPaste([provider(nil), provider("Note.pdf", type: .pdf)])
        let files = try XCTUnwrap(batch?.urls)
        XCTAssertEqual(files.map(\.pathExtension), ["png", "pdf"])
        XCTAssertEqual(files.last?.lastPathComponent, "Note.pdf")
        for url in files {
            XCTAssertEqual(try Data(contentsOf: url), Data([3, 2, 1]))
            let values = try FileManager.default.attributesOfItem(atPath: url.path)
            XCTAssertEqual((values[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        }
        batch = nil
        XCTAssertTrue(files.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
    }

    func testRejectsAmbiguousOrUnsafePasteInsteadOfSendingAPartialBatch() async {
        for bad in [provider("../Bad.png"), provider("Same.png"), provider(nil, type: .plainText)] {
            do {
                _ = try await ConversationPaste([provider("Same.png"), bad])
                XCTFail("An invalid paste should discard the entire batch")
            } catch {}
        }
    }
}
#endif
