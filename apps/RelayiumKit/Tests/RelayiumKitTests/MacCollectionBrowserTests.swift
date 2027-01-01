#if os(macOS)
import XCTest
@testable import RelayiumAppKit
@testable import RelayiumKit

final class MacCollectionBrowserTests: XCTestCase {
    func testManagedCollectionHandOff() {
        XCTAssertEqual(AppEnvironment.collectionWebURL.absoluteString, "https://relayium.com/collect")
        for lang in AppLanguage.allCases {
            XCTAssertTrue(L10n.t(.collectHelp, language: lang).contains(lang == .zh ? "登录网页版" : "Sign in on the web"))
        }
    }

    func testSeparateInboundAndOutboundLinks() {
        XCTAssertEqual(MacSurface.collection.route.macSurface, .collection)
        XCTAssertNotEqual(MacSurface.storedSend.route, MacSurface.collection.route)
        XCTAssertNotEqual(MacSurface.storedSend.symbol, MacSurface.collection.symbol)
        for lang in AppLanguage.allCases {
            XCTAssertNotEqual(L10n.t(.collectTitle, language: lang), L10n.t(.navStoredSend, language: lang))
            XCTAssertTrue(L10n.t(.collectIntro, language: lang).contains(lang == .zh ? "对方在浏览器上传" : "Others upload"))
            XCTAssertTrue(L10n.t(.collectOutgoingInfo, language: lang).contains(lang == .zh ? "对方可以稍后下载" : "download them later"))
        }
    }

    func testSearchAndAddressAvailability() throws {
        let page = try JSONDecoder().decode(CollectionPage.self, from: Data(#"""
        {"owner":"a","next":"","profile":{"syncId":""},
         "links":[{"id":"link","title":"Project files","copied":false,"publicKey":"","state":"open","fixed":false,"expires":1000}],
         "entries":[{"fileId":"id","reference":"abc-123","link":"link","files":1,"plain":7,"wire":27,"sealed":"","status":"unread"}]}
        """#.utf8))
        XCTAssertEqual(page.filteredEntries(" PROJECT ").map(\.id), ["id"])
        XCTAssertEqual(page.filteredEntries("abc-123").map(\.id), ["id"])
        XCTAssertTrue(page.filteredEntries("missing").isEmpty)
        var address = try XCTUnwrap(page.links.first)
        XCTAssertEqual(CollectionPage.addressState(address, now: Date(timeIntervalSince1970: 999)), .collectActive)
        XCTAssertEqual(CollectionPage.addressState(address, now: Date(timeIntervalSince1970: 1000)), .collectExpired)
        address.fixed = true
        address.state = "paused"
        XCTAssertEqual(CollectionPage.addressState(address, now: Date()), .collectPaused)
        address.state = "closed"
        XCTAssertEqual(CollectionPage.addressState(address, now: Date()), .collectClosed)
    }
}
#endif
