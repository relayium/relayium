import UIKit
import XCTest

/// Runtime evidence that the real iOS shell exposes and renders every primary
/// product destination. Model/source tests cannot catch a TabView destination
/// that builds into a blank page at runtime.
final class AppShellUITests: XCTestCase {
    private var app: XCUIApplication!

    /// Every assertion below names a rendered English string, and one of them
    /// names a byte size the formatter derives from the locale. Pin both rather
    /// than inherit whatever a runner's simulator was last left in — the same
    /// thing the macOS suite does.
    private let offlineLaunchArguments = [
        "--relayium-ui-testing", "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
    ]

    /// The one case whose first launch is a fresh stored download. Setup launches
    /// it that way directly, rather than launching the default shell only for
    /// the case to end it at once and launch again: the same arguments reach the
    /// same first launch, with one fewer app lifecycle in between.
    private static let freshDownloadLaunchArguments = [
        "--relayium-ui-testing-sign-in",
        "--relayium-ui-testing-valid-download-link",
        "--relayium-ui-testing-fresh-received-folder",
        "--relayium-ui-testing-open-stored-link",
    ]

    /// The cases whose first launch is a fixture, each with the arguments it
    /// launched with after `offlineLaunchArguments`, in their original order.
    /// Setup launches them that way directly instead of launching the default
    /// shell only for the case to end it at once. `#selector` stops a rename
    /// compiling past an entry.
    private static let firstLaunchFixtures: [Selector: [String]] = [
        #selector(AppShellUITests.testASignedInLaunchRendersItsAccountAndUngatesSend):
            ["--relayium-ui-testing-signed-in"],
        #selector(AppShellUITests.testSubscriptionsRenderAndPurchaseWithoutAWebCheckout):
            [
                "--relayium-ui-testing-signed-in",
                "--relayium-ui-testing-subscriptions",
            ],
        #selector(AppShellUITests.testStoppedNearbyReceivingAsksForActionWithoutPretendingToWork):
            ["--relayium-ui-testing-off-receiving"],
        #selector(AppShellUITests.testNearbyStagesNothingBeforeADeviceIsChosen):
            ["--relayium-ui-testing-pending-fixture"],
        #selector(AppShellUITests.testRevokeConfirmationNamesTheDeviceAndItsRealConsequence):
            ["--relayium-ui-testing-signed-in"],
        #selector(AppShellUITests.testDeleteConfirmationStatesWhatItErasesAndForWhom):
            ["--relayium-ui-testing-signed-in"],
        #selector(AppShellUITests.testSigningOutReturnsToTheSignedOutSurfaces):
            ["--relayium-ui-testing-signed-in"],
        #selector(AppShellUITests.testCreatingACodeStaysOnCrossNetworkAndShowsEveryHandoff):
            ["--relayium-ui-testing-signed-in", "--relayium-ui-testing-pairing-code"],
        #selector(AppShellUITests.testCancellingAGeneratedCodeReturnsDirectlyToTheStartControls):
            ["--relayium-ui-testing-signed-in", "--relayium-ui-testing-pairing-code"],
        #selector(AppShellUITests.testAFailedCodeMustBeDismissedBeforeStartingAgain):
            ["--relayium-ui-testing-signed-in", "--relayium-ui-testing-pairing-mint-failure"],
        #selector(AppShellUITests.testATerminalNearbySessionNamesItsPeerAndReturnsToTheRoster):
            ["--relayium-ui-testing-terminal-nearby"],
        #selector(AppShellUITests.testASignedInStoredSendNamesTheFileItWouldUpload):
            ["--relayium-ui-testing-signed-in", "--relayium-ui-testing-pending-fixture"],
        #selector(AppShellUITests.testEditingARefusedLinkClearsTheRefusalWithIt):
            ["--relayium-ui-testing-invalid-download-link",
                "--relayium-ui-testing-open-stored-link"],
        #selector(AppShellUITests.testACompletedStoredSendHandsOverItsLinkAndOffersAnother):
            ["--relayium-ui-testing-signed-in", "--relayium-ui-testing-preselect-fixture"],
        #selector(AppShellUITests.testCancellingAnUploadInFlightReturnsTheTask):
            ["--relayium-ui-testing-signed-in", "--relayium-ui-testing-preselect-fixture",
                "--relayium-ui-testing-stall-upload"],
        #selector(AppShellUITests.testSigningInThroughTheFormOpensTheAccount):
            ["--relayium-ui-testing-sign-in"],
        #selector(AppShellUITests.testAFailedUploadKeepsTheWorkAndOffersToCarryOn):
            ["--relayium-ui-testing-signed-in",
                "--relayium-ui-testing-preselect-fixture",
                "--relayium-ui-testing-fail-upload"],
        #selector(AppShellUITests.testOpeningAValidStoredLinkDecryptsAndNamesTheManifest):
            [
                "--relayium-ui-testing-sign-in",
                "--relayium-ui-testing-valid-download-link",
                "--relayium-ui-testing-open-stored-link",
            ],
        #selector(AppShellUITests.testEveryTaskReachesItsActionAtTheLargestTextSize):
            ["-UIPreferredContentSizeCategoryName",
                "UICTContentSizeCategoryAccessibilityXXL",
                // The stored-link screen is presented rather than browsed to, so
                // it is reached at launch and dismissed below before the
                // browseable destinations are visited.
                "--relayium-ui-testing-open-stored-link",
                // Diagnostics only: the hosted iOS 18.5 run tapped the Device
                // Inbox tab here and stayed on Nearby. Beside the
                // `--relayium-ui-testing` above, this makes `open` attach the
                // tab state and the app's own record of selection writes. The
                // tap, the waits and the assertions are the original ones, but
                // the extra queries shift timing, so a pass here does not show
                // the hosted failure is fixed.
                Shell.navigationTraceArgument],
        #selector(AppShellUITests.testShareOpensTheSystemShareSheet):
            ["--relayium-ui-testing-signed-in", "--relayium-ui-testing-pairing-code"],
    ]

    private struct UnrecognizedTestName: Error, CustomStringConvertible {
        let description: String
    }

    /// XCTest names a throwing case without the error parameter its Objective-C
    /// selector carries. These two are this class's only throwing cases, so each
    /// name maps to the selector the compiler derives for it; every other name
    /// resolves to the selector of its own spelling.
    private static let throwingTestSelectors: [String: Selector] = [
        "testEveryPrimaryTaskPassesTheSystemAccessibilityAudit":
            #selector(AppShellUITests.testEveryPrimaryTaskPassesTheSystemAccessibilityAudit),
        "testEveryPrimaryTaskPassesTheSystemAccessibilityAuditInDarkAppearance":
            #selector(AppShellUITests.testEveryPrimaryTaskPassesTheSystemAccessibilityAuditInDarkAppearance),
    ]

    /// The running case's selector, read from its whole XCTest name
    /// `-[Class selector]` with the class spelled bare or module-qualified — the
    /// two whole spellings `launchesFreshDownload` accepts, and nothing shorter.
    /// Any other shape throws before the first launch rather than falling back
    /// to the default one, under which an absence assertion could pass vacuously.
    private static func recognizedSelector(in name: String) throws -> Selector {
        for spelling in [String(describing: Self.self), NSStringFromClass(Self.self)] {
            let prefix = "-[\(spelling) "
            guard name.hasPrefix(prefix), name.hasSuffix("]") else { continue }
            let candidate = String(name.dropFirst(prefix.count).dropLast())
            guard candidate.hasPrefix("test"), !candidate.contains(" "), !candidate.contains("]"),
                  !candidate.contains(":") else { continue }
            let selector = Self.throwingTestSelectors[candidate] ?? NSSelectorFromString(candidate)
            guard Self.instancesRespond(to: selector) else { continue }
            return selector
        }
        throw UnrecognizedTestName(description: "unrecognized XCTest name: \(name)")
    }

    /// Exactly that case's XCTest name, `-[Class selector]`, compared whole.
    /// XCTest has spelled the class bare (`AppShellUITests`, measured on Xcode
    /// 27) and module-qualified, so both whole spellings are accepted and
    /// nothing shorter. `#selector` stops a rename compiling past it; any other
    /// spelling leaves the case on the default launch, which its own first
    /// assertion then refuses rather than passing quietly.
    private var launchesFreshDownload: Bool {
        let selector = NSStringFromSelector(
            #selector(testACompletedDownloadHandsOverItsResultAndDoneKeepsTheFile))
        return [String(describing: Self.self), NSStringFromClass(Self.self)]
            .contains { name == "-[\($0) \(selector)]" }
    }

    override func setUpWithError() throws {
        continueAfterFailure = false
        let selector = try Self.recognizedSelector(in: name)   // before any launch
        app = XCUIApplication()
        app.launchArguments = launchesFreshDownload
            ? offlineLaunchArguments + Self.freshDownloadLaunchArguments
            : offlineLaunchArguments + (Self.firstLaunchFixtures[selector] ?? [])
        app.launch()
    }

    override func tearDownWithError() throws {
        app?.terminate()
    }

    /// Wait for `predicate` on `element` for at most `timeout` seconds, and not
    /// at all when nothing remains of a caller's deadline.
    private static func wait(for element: XCUIElement, _ predicate: String,
                             timeout: TimeInterval) -> Bool {
        guard timeout > 0 else { return false }
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: predicate), object: element)
        return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
    }

    /// Wait for `condition` for at most `timeout` seconds, and not at all when
    /// nothing remains of a caller's deadline.
    private static func wait(until condition: @escaping () -> Bool,
                             timeout: TimeInterval) -> Bool {
        guard timeout > 0 else { return false }
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in condition() }, object: nil)
        return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
    }

    private func scrollUntilHittable(_ element: XCUIElement, maxSwipes: Int = 6) {
        for _ in 0..<maxSwipes where !element.isHittable {
            app.swipeUp()
        }
        // **Then close the last gap in thirds, both ways.**
        //
        // A full-screen `swipeUp` moves a control from below the fold to above
        // it in one step, so a coarse loop can pass a control that is perfectly
        // reachable and then keep scrolling away from it — and on the smallest
        // iPhone the floating tab bar takes another slice off the bottom, so a
        // control resting under it is on screen and still not hittable. Both
        // got easier to hit on the Phase-C account screen, which is a card per
        // question and therefore taller than the flat column it replaced.
        // Nothing here weakens the claim: the control must still become
        // genuinely hittable, and the assertion below is unchanged.
        for _ in 0..<4 where !element.isHittable { drag(fraction: 0.22) }
        for _ in 0..<6 where !element.isHittable { drag(fraction: -0.22) }
        XCTAssertTrue(element.isHittable, "\(element) never became reachable")
    }

    /// Scroll by a fraction of the screen. Positive moves the content up — the
    /// direction a `swipeUp` goes — and negative moves it back down.
    private func drag(fraction: CGFloat) {
        let middle = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let target = app.coordinate(
            withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5 - fraction))
        middle.press(forDuration: 0.05, thenDragTo: target)
    }

    /// Relaunch with the stored-link screen already presented.
    ///
    /// **Why the stored-link tests below relaunch at all.** They used to open a
    /// `Receive` TAB, which was the first of five and the destination the app
    /// launched on. 0.3.0 removed it: opening a stored link is something the OS
    /// hands this app — a verified Universal Link, or a stored-file row inside
    /// Account — rather than somewhere a person sets out to go, so the screen is
    /// presented over whichever destination the user was on instead of occupying
    /// a primary tab. The signed-out behaviour these tests own has neither of
    /// those two routes available, so the launch names the destination and
    /// `IOSShellModel` applies its ordinary rule to it.
    ///
    /// The presentation itself is asserted rather than assumed, through the Done
    /// control that only the presented form of the screen carries — so a
    /// regression that drew this as a bare destination again fails here rather
    /// than passing quietly.
    private func relaunchOnStoredLink(_ extra: [String] = []) {
        app.terminate()
        app.launchArguments = offlineLaunchArguments
            + ["--relayium-ui-testing-open-stored-link"] + extra
        app.launch()
        waitForPresentedStoredReceive(app)
    }

    /// Every browseable destination draws its own screen.
    ///
    /// The list is `Shell.browseable`, which is the runtime mirror of
    /// `IOSSurface.browseable` — one list, so a destination cannot be added to
    /// the product and left out of the smoke, and the compact and regular shells
    /// cannot be checked against two different sets.
    func testEveryPrimaryTaskRendersItsOwnScreen() {
        for surface in Shell.browseable {
            open(surface, in: app)
            if surface.id == Shell.lanTransfer.id {
                XCTAssertTrue(app.staticTexts["Nearby receiving: paused"].exists,
                              "the offline acceptance state is not explained")
                XCTAssertTrue(app.buttons["Resume receiving"].exists,
                              "the paused state does not offer its matching recovery")
            }
        }
    }

    /// The sixth destination, which is not a row on either shell.
    ///
    /// `storedReceive` losing its tab must not mean losing its runtime
    /// evidence: it is still fully supported, still reachable from a verified
    /// Universal Link and from Account, and still the screen a downloaded file
    /// arrives through. This is the smoke's entry for it — presented rather than
    /// browsed to, with a browseable destination still underneath.
    func testTheStoredLinkScreenIsPresentedOverABrowseableDestination() {
        relaunchOnStoredLink()

        XCTAssertTrue(app.textFields["receive.link"].waitForExistence(timeout: 15),
                      "the presented stored-link screen offers no link field")
        app.buttons["stored-receive-done"].tap()

        // Dismissing lands on a real destination rather than on nothing: the
        // background is a browseable surface by construction, and this is the
        // runtime half of that claim.
        XCTAssertTrue(app.navigationBars[Shell.lanTransfer.title].waitForExistence(timeout: 15),
                      "dismissing the stored-link screen left no destination behind it")
    }

    func testAccountRemediesRouteToTheAccountTask() {
        open(Shell.storedSend, in: app)
        let sendRemedy = app.buttons["Go to Account"]
        XCTAssertTrue(sendRemedy.waitForExistence(timeout: 10),
                      "the signed-out Send task offers no account remedy")
        sendRemedy.tap()
        XCTAssertTrue(app.navigationBars["Account"].waitForExistence(timeout: 10))

        open(Shell.crossNetworkTransfer, in: app)
        let directRemedy = app.buttons["Open Account"]
        XCTAssertTrue(directRemedy.waitForExistence(timeout: 10),
                      "the signed-out Direct task offers no account remedy")
        directRemedy.tap()
        XCTAssertTrue(app.navigationBars["Account"].waitForExistence(timeout: 10))
    }

    /// **Cross-network asks no Files-or-Text question, and joining needs no
    /// account.**
    ///
    /// This used to drive the Files/Text segmented control. iOS 0.4.0 removed it:
    /// a code carries no type and the connection carries both lanes, so the
    /// screen is two tasks — create a code, or connect with one — and what the
    /// connection carries is chosen after it exists. The first assertion is the
    /// absence, because a picker coming back is how that regression would look.
    func testCrossNetworkIsConnectFirstAndJoiningNeedsNoAccount() {
        open(Shell.crossNetworkTransfer, in: app)
        XCTAssertTrue(app.navigationBars["Cross-network"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.segmentedControls.firstMatch.exists,
                       "Cross-network asks the user to choose Files or Text before connecting")
        XCTAssertTrue(app.staticTexts["Join a code"].waitForExistence(timeout: 10),
                      "Cross-network offers no way to connect with somebody else's code")

        let code = app.textFields["Code"]
        XCTAssertTrue(code.waitForExistence(timeout: 10),
                      "the anonymous joiner has no code field")
        code.tap()
        code.typeText("123456")
        XCTAssertEqual(code.value as? String, "123456")
        XCTAssertTrue(app.buttons["Connect"].isEnabled,
                      "a complete code cannot be connected with while signed out")
    }

    func testDirectLargeFileRouteReachesSend() {
        open(Shell.crossNetworkTransfer, in: app)
        let route = app.buttons["Open Send"]
        XCTAssertTrue(route.waitForExistence(timeout: 10),
                      "Direct does not offer its large-file route")
        scrollUntilHittable(route)
        route.tap()

        XCTAssertTrue(app.navigationBars["Create Download Link"].waitForExistence(timeout: 10),
                      "the large-file route selected Send without rendering it")
    }

    func testAccountSwitchesToACompleteInAppRegistrationForm() {
        open(Shell.account, in: app)
        let create = app.buttons["New to Relayium? Create an account"]
        XCTAssertTrue(create.waitForExistence(timeout: 10),
                      "the sign-in form offers no registration path")
        create.tap()

        XCTAssertTrue(app.staticTexts["Create your Relayium account"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.textFields["Name (optional)"].exists)
        XCTAssertTrue(app.textFields["Email"].exists)
        XCTAssertTrue(app.secureTextFields["Password"].exists)
        XCTAssertTrue(app.secureTextFields["Confirm password"].exists)
        XCTAssertTrue(app.buttons["Create account"].exists)
        XCTAssertFalse(app.buttons["Create account"].isEnabled,
                       "an empty registration form can be submitted")

        let back = app.buttons["Back to sign in"]
        XCTAssertTrue(back.exists, "registration offers no way back to sign in")
        back.tap()
        XCTAssertTrue(app.staticTexts["Welcome back"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.secureTextFields["Confirm password"].exists,
                       "returning to sign in left the registration fields behind")
    }

    func testMalformedReceiveLinkExplainsHowToRecover() {
        relaunchOnStoredLink()

        let link = app.textFields["receive.link"]
        XCTAssertTrue(link.waitForExistence(timeout: 10),
                      "Receive offers no link field")
        let open = app.buttons["Open"]
        XCTAssertTrue(open.exists, "Receive offers no way to inspect a link")
        XCTAssertFalse(open.isEnabled, "an empty receive link can be opened")

        link.tap()
        link.typeText("not a link")
        XCTAssertTrue(open.isEnabled, "a pasted link cannot be inspected")
        open.tap()

        let guidance = app.staticTexts[
            "That doesn't look like a Relayium link. It should look like https://relayium.com/d/…#k=…"
        ]
        XCTAssertTrue(guidance.waitForExistence(timeout: 10),
                      "an invalid link does not explain the required Relayium link shape")
        XCTAssertTrue(link.isEnabled, "an invalid link cannot be corrected in place")
        XCTAssertTrue(open.exists, "an invalid link leaves no way to try the correction")
    }

    /// A launch that already holds an account renders it, and the tasks that are
    /// account-gated stop offering their signed-out remedy.
    ///
    /// Every signed-in surface in the product was unreachable from acceptance
    /// until this: the suite could only ever be signed out, so Send a link,
    /// Account's device and stored-file sections and every completion that
    /// follows them had no runtime evidence at all. The account is answered by a
    /// deterministic in-process transport, so this reaches no server and no real
    /// credential exists anywhere in it.
    func testASignedInLaunchRendersItsAccountAndUngatesSend() {

        open(Shell.account, in: app)
        XCTAssertTrue(app.staticTexts["person@example.com"].waitForExistence(timeout: 20),
                      "a signed-in launch did not render the account it holds")
        XCTAssertTrue(app.buttons["collection-open"].waitForExistence(timeout: 10),
                      "file collection must be reachable without expanding the usage section")
        XCTAssertTrue(app.staticTexts["Signed-in devices"].exists,
                      "the signed-in account has no device section")

        XCTAssertTrue(app.staticTexts["Studio Mac"].waitForExistence(timeout: 10),
                      "the signed-in device list did not name this device")
        XCTAssertTrue(app.staticTexts["Kitchen laptop"].exists,
                      "the device list dropped a revocable row")
        XCTAssertTrue(app.staticTexts["This device"].exists,
                      "nothing distinguishes the device the user is holding")
        // "Revoke" is the same word on every row. What VoiceOver must hear is
        // WHICH credential the button would destroy.
        let revokes = app.buttons.matching(
            NSPredicate(format: "label CONTAINS %@", "Kitchen laptop"))
        XCTAssertGreaterThan(revokes.count, 0,
                             "a revoke action does not identify the row it destroys")

        // Both arms of a stored row, side by side. A `#k=` link is the plaintext
        // to anybody holding it, so which arm a row is in is a security fact,
        // not a convenience one.
        XCTAssertTrue(app.staticTexts["obj_uitest"].waitForExistence(timeout: 10),
                      "the stored object is not identified by the id the server knows")
        XCTAssertTrue(app.staticTexts["obj_nokey"].exists,
                      "the second stored object is missing from the list")

        // The key for this one IS on this device, so the hand-off exists.
        for handoff in ["Share the link for stored file", "Copy link", "Open"] {
            XCTAssertGreaterThan(app.buttons.matching(NSPredicate(
                format: "label BEGINSWITH %@ AND label CONTAINS %@",
                handoff, "obj_uitest")).count, 0,
                "a rebuildable row does not offer \(handoff)")
        }
        // The key for this one never arrived. XCUITest caps a string-identifier
        // query at 128 characters and the explanation is deliberately longer,
        // so match its opening.
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(
            format: "label BEGINSWITH %@",
            "The key for this file isn't on this device")).firstMatch.exists,
            "a row that cannot be rebuilt does not explain why")
        for handoff in ["Share the link for stored file", "Copy link", "Open"] {
            XCTAssertEqual(app.buttons.matching(NSPredicate(
                format: "label BEGINSWITH %@ AND label CONTAINS %@",
                handoff, "obj_nokey")).count, 0,
                "a row with no key still offers \(handoff)")
        }
        // Delete IS offered on both: removing ciphertext needs no key.
        XCTAssertEqual(app.buttons.matching(NSPredicate(
            format: "label BEGINSWITH %@", "Delete stored file")).count, 2,
            "a stored object that cannot be linked also cannot be removed")

        open(Shell.storedSend, in: app)
        XCTAssertFalse(app.buttons["Go to Account"].exists,
                       "a signed-in Send task still offers the signed-out remedy")
    }

    /// The iOS App Store surface reuses the production catalog, purchase and
    /// submission orchestration while replacing only StoreKit with a local
    /// deterministic adapter. No request or Apple account leaves the simulator.
    func testSubscriptionsRenderAndPurchaseWithoutAWebCheckout() {

        open(Shell.account, in: app)
        let monthly = app.buttons["subscription-buy-uitest.subscription.month"]
        for _ in 0..<8 where !monthly.exists { app.swipeUp() }
        XCTAssertTrue(monthly.waitForExistence(timeout: 20),
                      "the server catalog and StoreKit price never rendered")
        XCTAssertTrue(app.buttons["subscription-buy-uitest.subscription.year"].exists)
        XCTAssertTrue(monthly.isEnabled)
        XCTAssertTrue(app.buttons["subscription-restore"].exists,
                      "an existing Apple purchase cannot be restored")
        let privacy = app.descendants(matching: .any)["subscription-privacy"]
        for _ in 0..<6 where !privacy.exists { app.swipeUp() }
        XCTAssertTrue(privacy.waitForExistence(timeout: 10))
        XCTAssertTrue(app.descendants(matching: .any)["subscription-terms"].exists)
        XCTAssertFalse(app.buttons["Manage plan"].exists,
                       "the App Store build offers a competing web checkout")

        // Back to the purchase controls, without assuming which way they are.
        // The subscription surface is its own card since the Phase-C account
        // refresh, and on the smallest iPhone it is taller than one screen, so
        // a fixed number of swipes in one direction can overshoot to the top
        // and leave the control below the fold. Return toward the top first,
        // then scroll down until it is actually hittable.
        for _ in 0..<8 where !monthly.isHittable { app.swipeDown() }
        scrollUntilHittable(monthly)
        XCTAssertTrue(monthly.isHittable)
        monthly.tap()
        let notice = app.descendants(matching: .any)["subscription-notice"]
        XCTAssertTrue(notice.waitForExistence(timeout: 20),
                      "an accepted purchase produced no confirmation")
        XCTAssertFalse(app.descendants(matching: .any)["subscription-failure"].exists)
    }

    /// The off state a destination failure leaves behind — never resident,
    /// never paused — rendered by the running app.
    ///
    /// The card used to take its status from `receive.state` and everything
    /// else from `residency.isPaused`, so this state read as: off, but still
    /// listening, files will be saved here, and here is a Pause button for the
    /// listener that is already off. Look again, in the roster below, is the
    /// one recovery that matches it.
    func testStoppedNearbyReceivingAsksForActionWithoutPretendingToWork() {

        open(Shell.lanTransfer, in: app)

        XCTAssertTrue(app.staticTexts["Nearby receiving: off"].waitForExistence(timeout: 10),
                      "the stopped listener does not report itself as off")
        XCTAssertTrue(app.staticTexts[
            "This device is not listening for nearby devices. It can still send, and pairing codes still work."
        ].exists, "the off state claims this device is still listening")
        XCTAssertFalse(app.staticTexts[
            "Incoming files are saved in Relayium's own folder, which you can open in the Files app."
        ].exists, "an off listener still promises to deliver an incoming file")
        XCTAssertFalse(app.buttons["Pause receiving"].exists,
                       "an off listener offers the contradictory action to pause")
        XCTAssertFalse(app.buttons["Resume receiving"].exists,
                       "an off listener offers to undo a pause nobody took")

        let lookAgain = app.buttons["Look again"]
        XCTAssertTrue(lookAgain.waitForExistence(timeout: 10),
                      "the off state leaves no recovery at all")
        scrollUntilHittable(lookAgain)
        XCTAssertTrue(lookAgain.isEnabled)
    }

    /// The system document browser is presented as a remote view inside the
    /// app's own element tree, not as a separate `DocumentManagerUICore`
    /// process, so every step below addresses `app`.
    /// Land the system picker on Browse, whichever shape iOS presented it in.
    ///
    /// Compact widths present a browsing-mode chooser —
    /// `DOC.browsingModeTabBar` — and Browse must be selected before any
    /// location exists to tap. Full-width iPadOS 18 never draws that tab bar:
    /// the picker opens directly on the Browse view, with the
    /// `com_apple_DocumentManager_Service.DOCSidebarView` navigation bar
    /// already on screen. Both are real states of the same real system
    /// picker, so accept whichever arrives rather than require the compact
    /// chrome on a shape that never draws it. Nothing downstream weakens: the
    /// fixture still has to be found, tapped and confirmed through the real
    /// Open.
    private func openBrowseInSystemPicker(timeout: TimeInterval = 20) {
        let browsingTabs = app.tabBars["DOC.browsingModeTabBar"]
        let sidebar = app.navigationBars[
            "com_apple_DocumentManager_Service.DOCSidebarView"]
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if sidebar.exists { return }
            if browsingTabs.waitForExistence(timeout: 1) {
                return browsingTabs.buttons["Browse"].tap()
            }
        } while Date() < deadline
        XCTFail("""
            choosing files did not present the system document browser.
            \(app.debugDescription)
            """)
    }

    /// Select the staged document by looking at where the system browser
    /// actually is, every time it looks, rather than assuming where a tap left it.
    ///
    /// Files may reopen inside the app folder, at the app folder's parent, or at
    /// the Locations root, and a tap on the device can land in any of them: a
    /// hosted run (37104393492) tapped "On My iPhone" and the browser was already
    /// inside `Relayium` with the fixture on screen while this helper still waited
    /// for a `Relayium` row to tap. A local run (r2) then met a folder view that
    /// existed for a fraction of a second during the Browse transition, and
    /// asking whether its row was hittable failed the test.
    ///
    /// So each look is ONE read-only snapshot of the app, classified by the plain
    /// `PickerSelection` core: the fixture in the browser's `File View` cells
    /// first, then the app folder among them, then an on-device Location among
    /// the `Browse View` cells. Nothing is touched until the same candidate has
    /// been seen on two consecutive looks; only then is the live element asked
    /// whether it is hittable, and that same element is the one tapped. One
    /// deadline covers the whole selection and is never restarted. It bounds
    /// starting anything new, not a running query, which cannot be interrupted.
    private func selectStagedFixture(named stem: String) {
        var guarded: XCUIElement?
        let outcome = PickerSelection.run(
            within: 15,
            now: { ProcessInfo.processInfo.systemUptime },
            look: { progress in
                // The one place an error is handled: a look that could not be
                // taken is a look that found nothing, and is waited past.
                guard let snapshot = try? app.snapshot() else { return .unavailable }
                return PickerSelection.classify(PickerNode(snapshot), stem: stem, progress: progress)
            },
            guardHittable: { candidate in
                guarded = nil
                let matches = app.collectionViews.matching(identifier: candidate.container).cells
                    .matching(NSPredicate(format: "identifier == %@ AND label == %@",
                                          candidate.identifier, candidate.label))
                let count = matches.count
                guard count == 1 else { return count == 0 ? .missing : .ambiguous(count) }
                let element = matches.element(boundBy: 0)
                guard element.isHittable else { return .notHittable }
                guarded = element
                return .hittable
            },
            perform: { _ in guarded?.tap() },
            pause: { RunLoop.current.run(until: Date().addingTimeInterval(0.25)) })
        switch outcome.result {
        case .selected:
            return
        case .refused(let why):
            XCTFail("""
                the system document browser is ambiguous: \(why).
                looks: \(outcome.trace.joined(separator: "; "))
                \(app.debugDescription)
                """)
        case .timedOut(let done):
            XCTFail("""
                the staged fixture "\(stem)" was not selectable within 15 s \
                (on-device location tapped: \(done.deviceTapped), app folder tapped: \(done.folderTapped)).
                looks: \(outcome.trace.joined(separator: "; "))
                \(app.debugDescription)
                """)
        }
    }

    /// **Connect first (A25): Nearby stages nothing before a device is chosen.**
    ///
    /// iOS Nearby used to offer "Choose Files or Folders…" and a Files/Text
    /// picker above an empty roster, and a batch chosen there was sent the
    /// moment any link opened. Files for a link are now chosen inside the open
    /// workspace, so with no device chosen there is no chooser, no picker and
    /// no pending row — even when the launch has put a file where the picker
    /// would find it. Choosing a file through the real system browser is still
    /// driven, on the one surface that stages before sending:
    /// `testASignedInStoredSendNamesTheFileItWouldUpload`.
    func testNearbyStagesNothingBeforeADeviceIsChosen() {

        open(Shell.lanTransfer, in: app)
        // The screen rendered: its verification setting is always there.
        XCTAssertTrue(app.descendants(matching: .any)["verify-toggle"].firstMatch
            .waitForExistence(timeout: 15), "Nearby did not render")
        XCTAssertFalse(app.buttons["Choose Files or Folders…"].exists,
                       "Nearby offers a pre-connect chooser with no device chosen")
        XCTAssertFalse(app.segmentedControls.firstMatch.exists,
                       "Nearby asks files-or-text before there is anybody to ask about")
        XCTAssertFalse(app.descendants(matching: .any)["pendingFile.0"].firstMatch.exists,
                       "a pending Nearby send exists before any device was chosen")
    }

    func testRegistrationProblemKeepsTheDraftCorrectable() {
        open(Shell.account, in: app)
        app.buttons["New to Relayium? Create an account"].tap()
        XCTAssertTrue(app.staticTexts["Create your Relayium account"]
            .waitForExistence(timeout: 10))

        let email = app.textFields["account.email"]
        let password = app.secureTextFields["account.password"]
        let confirmation = app.secureTextFields["account.confirmPassword"]
        XCTAssertTrue(email.waitForExistence(timeout: 10))
        XCTAssertTrue(password.exists)
        XCTAssertTrue(confirmation.exists)

        email.tap()
        email.typeText("person@example.com")
        password.tap()
        password.typeText("short")
        confirmation.tap()
        confirmation.typeText("wrong battery")

        let submittedPassword = password.value as? String
        let submittedConfirmation = confirmation.value as? String
        let create = app.buttons["Create account"]
        XCTAssertTrue(create.isEnabled, "a complete form cannot explain its problem")
        scrollUntilHittable(create)
        create.tap()

        // The refusal is inserted above the submit button. On the smallest
        // simulator the button had to be scrolled down to become hittable, so
        // inserting the message can leave it just above the visible viewport.
        // `XCUIElement.exists` only describes the current accessibility tree;
        // bring the form's feedback region back into view before judging it.
        let problem = app.staticTexts["Use at least 8 characters for your password."]
        for _ in 0..<6 where !problem.exists { app.swipeDown() }
        XCTAssertTrue(problem.waitForExistence(timeout: 10),
                      "a short password is not explained beside the form")
        XCTAssertEqual(password.value as? String, submittedPassword,
                       "a local validation error erased the password")
        XCTAssertEqual(confirmation.value as? String, submittedConfirmation,
                       "a local validation error erased the confirmation")
        XCTAssertTrue(password.isEnabled)
        XCTAssertTrue(confirmation.isEnabled)
        XCTAssertTrue(create.exists, "a local refusal leaves no way to submit a correction")
    }

    /// Leave a destructive confirmation without taking it.
    ///
    /// SwiftUI presents `confirmationDialog` as a POPOVER here, and a popover
    /// deliberately carries no Cancel button: dismissing it by tapping outside
    /// IS the cancel, which is the platform's convention rather than a missing
    /// affordance. Prefer a real Cancel where one exists, then fall back to the
    /// dismiss region UIKit provides for exactly this.
    private func dismissConfirmation() {
        let cancel = app.buttons.matching(
            NSPredicate(format: "label == %@", "Cancel")).firstMatch
        if cancel.exists { return cancel.tap() }
        let outside = app.otherElements["PopoverDismissRegion"]
        XCTAssertTrue(outside.waitForExistence(timeout: 10),
                      "the destructive confirmation offers no way out")
        outside.tap()
    }

    /// A destructive confirmation must name what it destroys AND state the
    /// consequence that actually applies to that row.
    ///
    /// Revoking the credential in your hand signs this app out; revoking another
    /// one does not. A dialog that carried the wrong sentence would be a
    /// destructive button lying about itself, and nothing before this drove the
    /// two arms in the running app.
    func testRevokeConfirmationNamesTheDeviceAndItsRealConsequence() {
        open(Shell.account, in: app)

        let other = app.buttons.matching(
            NSPredicate(format: "label CONTAINS %@", "Kitchen laptop")).firstMatch
        XCTAssertTrue(other.waitForExistence(timeout: 20),
                      "no revoke action identifies the other device")
        scrollUntilHittable(other)
        other.tap()

        XCTAssertTrue(app.staticTexts.matching(NSPredicate(
            format: "label CONTAINS %@", "Kitchen laptop")).firstMatch
            .waitForExistence(timeout: 10),
            "the confirmation does not name the device it would revoke")
        XCTAssertTrue(app.staticTexts[
            "That device will be signed out and will have to sign in again."
        ].exists, "revoking another device claims the wrong consequence")
        XCTAssertFalse(app.staticTexts[
            "This is the device you're using. Revoking it signs this app out immediately."
        ].exists, "revoking another device threatens to sign this one out")

        dismissConfirmation()

        let current = app.buttons.matching(
            NSPredicate(format: "label CONTAINS %@", "Studio Mac")).firstMatch
        XCTAssertTrue(current.waitForExistence(timeout: 10),
                      "cancelling the confirmation lost the device list")
        scrollUntilHittable(current)
        current.tap()

        XCTAssertTrue(app.staticTexts[
            "This is the device you're using. Revoking it signs this app out immediately."
        ].waitForExistence(timeout: 10),
            "revoking this device hides that it signs the app out")
        dismissConfirmation()
        XCTAssertTrue(app.staticTexts["Kitchen laptop"].waitForExistence(timeout: 10),
                      "a cancelled revoke did not leave the list intact")
    }

    /// Deleting stored ciphertext is irreversible and takes the object away from
    /// everyone holding the link. The dialog must say both, and cancelling it
    /// must leave the object alone.
    func testDeleteConfirmationStatesWhatItErasesAndForWhom() {
        open(Shell.account, in: app)

        // By the delete action itself, not merely by the row's id: a rebuildable
        // row also carries Open, Copy link and Share, and any of them would
        // match an id-only query.
        let delete = app.buttons.matching(NSPredicate(
            format: "label BEGINSWITH %@ AND label CONTAINS %@",
            "Delete stored file", "obj_uitest")).firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: 20),
                      "no delete action identifies the stored object")
        scrollUntilHittable(delete)
        delete.tap()

        XCTAssertTrue(app.staticTexts["Delete this stored file?"]
            .waitForExistence(timeout: 10),
            "the delete confirmation does not say what it deletes")
        XCTAssertTrue(app.staticTexts[
            "The encrypted data is erased from the server. Anyone holding the link will get nothing. This cannot be undone."
        ].exists, "the delete confirmation hides that it is irreversible")

        dismissConfirmation()
        XCTAssertTrue(app.staticTexts["obj_uitest"].waitForExistence(timeout: 10),
                      "a cancelled delete did not leave the stored object alone")
    }

    /// Signing out returns the app to the state a first launch is in, and does
    /// not leave any of the account's own surfaces behind.
    ///
    /// This is the one way out of a signed-in session, and until the acceptance
    /// account existed there was no way to reach it at all.
    func testSigningOutReturnsToTheSignedOutSurfaces() {
        open(Shell.account, in: app)

        XCTAssertTrue(app.staticTexts["person@example.com"].waitForExistence(timeout: 20),
                      "the signed-in launch did not render the account it holds")
        let signOut = app.buttons["Sign out"]
        XCTAssertTrue(signOut.waitForExistence(timeout: 10),
                      "a signed-in account offers no way out")
        scrollUntilHittable(signOut)
        signOut.tap()

        XCTAssertTrue(app.staticTexts["Welcome back"].waitForExistence(timeout: 20),
                      "signing out did not return to the sign-in form")
        // Deliberately NOT asserting that the device rows and stored objects are
        // gone from here. They are — but so is the whole summary view, so such
        // an assertion passes whether or not the model was cleared: removing
        // `management.clear` from the sign-out coordinator left it green. An
        // assertion that cannot fail is worse than none, because it reads as
        // coverage. Whether the model drops the account is
        // `AccountSignOutCoordinatorTests`' subject, driven directly.
        XCTAssertFalse(app.staticTexts["person@example.com"].exists,
                       "signing out left the account address on screen")

        // The account-gated task must go back to offering its remedy, not to a
        // half-signed-in surface that would fail on first use.
        open(Shell.storedSend, in: app)
        XCTAssertTrue(app.buttons["Go to Account"].waitForExistence(timeout: 10),
                      "a signed-out Send task no longer offers its account remedy")
    }

    /// Creating a pairing code stays on Cross-network and shows every handoff.
    ///
    /// This is the flow the owner's 2026-08-07 review found broken: creating a
    /// code jumped to Nearby, and the generated code offered digits and a QR but
    /// no visible, copyable, shareable join link. It is ONE flow now rather than
    /// a Files one and a Text one, and the link it offers names a room and no
    /// lane — a `?mode=` there would tell a connect-first peer to make a choice
    /// it no longer has.
    func testCreatingACodeStaysOnCrossNetworkAndShowsEveryHandoff() {

        open(Shell.crossNetworkTransfer, in: app)
        let create = app.buttons["Create a code"]
        XCTAssertTrue(create.waitForExistence(timeout: 10),
                      "a signed-in Cross-network task cannot create a code")
        scrollUntilHittable(create)
        create.tap()

        // Digit by digit, so VoiceOver never reads the pairing code as one
        // large number the listener has to re-segment.
        XCTAssertTrue(app.staticTexts["4 8 3 9 2 0"].waitForExistence(timeout: 15),
                      "the generated pairing code is not visible")
        XCTAssertTrue(app.navigationBars["Cross-network"].exists)
        XCTAssertTrue(app.staticTexts["Give this code to the other device"].exists)

        XCTAssertTrue(app.staticTexts["Join link"].exists,
                      "the generated code has no visible browser handoff")
        XCTAssertTrue(app.staticTexts[
            "https://relayium.com/cross-network#c=483920"
        ].exists, "the visible handoff is not the mode-less link macOS emits")
        XCTAssertTrue(app.buttons["Copy"].exists, "the join link cannot be copied")
        XCTAssertTrue(app.buttons["Share"].exists,
                      "the join link cannot use the system share sheet")
        // The deadline is live. The fixture code dies in 2100, so what is pinned
        // is that a countdown is drawn at all rather than its value.
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(
            format: "label BEGINSWITH %@", "Expires in")).firstMatch.exists,
                      "the waiting code shows no countdown to its own expiry")
    }

    /// Cancelling a generated code is the whole exit, not the first half of
    /// Cancel → Session ended → Done. Nothing was connected, so manufacturing
    /// an empty terminal task would make the user dismiss something that never
    /// happened.
    func testCancellingAGeneratedCodeReturnsDirectlyToTheStartControls() {

        open(Shell.crossNetworkTransfer, in: app)
        let create = app.buttons["Create a code"]
        XCTAssertTrue(create.waitForExistence(timeout: 10))
        scrollUntilHittable(create)
        create.tap()
        XCTAssertTrue(app.staticTexts["4 8 3 9 2 0"].waitForExistence(timeout: 15))
        XCTAssertFalse(create.exists,
                       "a second code can be created over one that is still waiting")

        let cancel = app.buttons["Cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 10),
                      "the generated-code surface hides its escape action")
        scrollUntilHittable(cancel)
        cancel.tap()

        XCTAssertTrue(create.waitForExistence(timeout: 10),
                      "Cancel did not return directly to code creation")
        XCTAssertFalse(app.buttons["Done"].exists,
                       "Cancel manufactured an empty terminal task requiring Done")
        XCTAssertFalse(app.staticTexts["4 8 3 9 2 0"].exists,
                       "the cancelled pairing code remained on screen")
    }

    /// A failed mint keeps its reason on screen and holds the surface until the
    /// user has read it. Dismiss is the explicit boundary that gives Create
    /// back; a second start over an unread failure would replace the one
    /// sentence explaining why nothing happened.
    func testAFailedCodeMustBeDismissedBeforeStartingAgain() {

        open(Shell.crossNetworkTransfer, in: app)
        let create = app.buttons["Create a code"]
        XCTAssertTrue(create.waitForExistence(timeout: 10))
        scrollUntilHittable(create)
        create.tap()

        let dismiss = app.buttons["Dismiss"]
        XCTAssertTrue(dismiss.waitForExistence(timeout: 15),
                      "the failed code has no cleanup boundary")
        XCTAssertFalse(app.staticTexts["4 8 3 9 2 0"].exists,
                       "a failed mint drew a code")

        // **Both starts are refused, and both SAY so.** This is the one state
        // that draws the connect controls over a module that still holds work,
        // and until 0.4.0 they were fully pressable dead buttons: the actions
        // re-ask `acceptsNewSession`, which is false for an unread failure, so a
        // tap did nothing and explained nothing. macOS refuses the same state
        // visibly. Asserted BEFORE Dismiss, because Dismiss is what ends it.
        XCTAssertTrue(create.exists,
                      "the failure removed Create instead of refusing it visibly")
        XCTAssertFalse(create.isEnabled,
                       "Create was pressable over an unread mint failure and did nothing")

        // Join needs a complete code before its control is announced at all, so
        // the lock is asserted on the one that would otherwise be usable.
        let code = app.textFields["Code"]
        XCTAssertTrue(code.waitForExistence(timeout: 10))
        scrollUntilHittable(code)
        code.tap()
        code.typeText("123456")
        let connect = app.buttons["Connect"]
        XCTAssertTrue(connect.waitForExistence(timeout: 10),
                      "a complete code did not reveal its Connect control")
        XCTAssertFalse(connect.isEnabled,
                       "Connect was pressable over an unread mint failure and did nothing")

        scrollUntilHittable(dismiss)
        dismiss.tap()
        XCTAssertTrue(create.waitForExistence(timeout: 10),
                      "the start controls did not return after cleanup")
        XCTAssertFalse(dismiss.exists, "the dismissed failure stayed on screen")
    }

    /// A terminal Nearby task keeps both its peer context and a real cleanup
    /// boundary.
    ///
    /// Back to nearby devices is not navigation: it disconnects, drops a partial
    /// receive and discards the staged selection, so it must remain reachable
    /// from the retained terminal surface and must actually release it. macOS
    /// has covered this since batch 12; iOS had no runtime evidence.
    func testATerminalNearbySessionNamesItsPeerAndReturnsToTheRoster() {

        XCTAssertTrue(app.staticTexts["Session with Studio Mac · 19af02"]
            .waitForExistence(timeout: 20),
            "the terminal task lost who it was with")
        XCTAssertTrue(app.staticTexts[
            "This name is provided by the other device and is not verified identity."
        ].exists, "the peer name is presented as verified identity")

        let back = app.buttons["Back to nearby devices"]
        XCTAssertTrue(back.waitForExistence(timeout: 10),
                      "the retained Nearby owner made its own exit unreachable")
        scrollUntilHittable(back)
        back.tap()

        // The discovery section is back. Not "Look again": this launch pauses
        // receiving, so the paused state's own control is what iOS renders —
        // asserting the macOS surface here would encode the other platform's
        // acceptance state as a product requirement.
        XCTAssertTrue(app.buttons["Resume receiving"].waitForExistence(timeout: 10),
                      "Back to devices did not release the terminal task")
        XCTAssertTrue(app.staticTexts["Nearby receiving: paused"].exists,
                      "the released task did not restore the discovery surface")
        XCTAssertFalse(app.staticTexts["Session with Studio Mac · 19af02"].exists,
                       "the released task kept stale peer context on screen")
    }

    /// A signed-in stored send identifies what it is about to upload, before any
    /// expiry choice or Send action is made.
    ///
    /// Send is account-gated, so this cell was unreachable until the acceptance
    /// account existed: every earlier pending-file path used the anonymous
    /// Nearby surface instead. The selection runs through the real system
    /// document browser, so the picker, the security scope and the expansion are
    /// production code.
    func testASignedInStoredSendNamesTheFileItWouldUpload() {

        open(Shell.storedSend, in: app)
        XCTAssertFalse(app.buttons["Go to Account"].exists,
                       "a signed-in Send task still offers the signed-out remedy")

        let chooser = app.buttons["Choose Files or Folders…"]
        XCTAssertTrue(chooser.waitForExistence(timeout: 15),
                      "a signed-in Send task has no file-selection surface")
        scrollUntilHittable(chooser)
        chooser.tap()

        openBrowseInSystemPicker()
        selectStagedFixture(named: "Relayium product brief")
        let open = app.buttons["Open"]
        XCTAssertTrue(open.waitForExistence(timeout: 10),
                      "the system browser has no confirmation action")
        open.tap()

        let identity = app.descendants(matching: .any)["pendingFile.0"].firstMatch
        XCTAssertTrue(identity.waitForExistence(timeout: 15),
                      "the stored send did not expose what it would upload")
        XCTAssertTrue(identity.label.contains("Relayium product brief.txt"),
                      "the stored send shortened or omitted the file name")
        XCTAssertTrue(identity.label.contains("1.5 KB"),
                      "the stored send omitted the formatted file size")
        XCTAssertTrue(app.buttons["Clear"].exists,
                      "the identified stored send cannot be cleared")
    }

    /// Editing the field clears the refusal with it.
    ///
    /// The malformed-link path already proves the refusal explains itself and
    /// leaves the field editable. What it does not prove is that the refusal is
    /// not STICKY: guidance that outlives the input it described sits next to
    /// corrected text telling the user they are still wrong.
    ///
    /// **The refused string is setup here, not subject.** Typing it drove a
    /// run of synthetic keystrokes to establish a precondition, and hosted run
    /// 33020899047 lost input events along the way: the field read `not ink`,
    /// and the precondition assertion failed before this test reached the
    /// property it names. So the value arrives through the Debug-only launch
    /// fixture, this test verifies the REAL field carries it, produces the
    /// refusal with a real Open, and spends its one keystroke on the edit that
    /// is the subject.
    /// `testMalformedReceiveLinkExplainsHowToRecover` and
    /// `testTheKeyboardGoKeyResolvesTheLink` keep the real typing and the real
    /// submission, so nothing here removes that coverage.
    func testEditingARefusedLinkClearsTheRefusalWithIt() {

        waitForPresentedStoredReceive(app)

        let link = app.textFields["receive.link"]
        XCTAssertTrue(link.waitForExistence(timeout: 10))
        XCTAssertEqual(link.value as? String, "not a link",
                       "the deterministic refused-link fixture did not reach the real field")

        let open = app.buttons["Open"]
        XCTAssertTrue(open.isEnabled, "a filled-in link cannot be inspected")
        scrollUntilHittable(open)
        open.tap()

        let guidance = app.staticTexts[
            "That doesn't look like a Relayium link. It should look like https://relayium.com/d/…#k=…"
        ]
        XCTAssertTrue(guidance.waitForExistence(timeout: 10),
                      "an invalid link does not explain the required shape")

        // The one genuine keyboard edit, on the real field, after a real
        // refusal: this is the boundary the test exists to cross.
        //
        // An ORDINARY VISIBLE CHARACTER, not a control key. Hosted run
        // 33032681386 reached this line with the fixture in the real field and
        // the real refusal on screen, tapped it, logged `Type DEL` — and the
        // field still read `not a link` for the whole ten-second wait. A delete
        // needs something to its left to consume, and on a field nobody typed
        // into it delivered no edit at all. An insertion needs nothing: wherever
        // the tap left the caret, one visible character changes the value.
        scrollUntilHittable(link)
        link.tap()
        link.typeText("x")

        // One delivered edit is the product boundary under test. Clearing the
        // whole field with a burst of synthetic keystrokes made this acceptance
        // depend on every hosted keyboard event arriving. The model's
        // edit-clears-refusal invariant has deterministic package coverage, and
        // the neighbouring malformed-link UI test owns empty-button disabling.
        //
        // The wait is `value != "not a link"` rather than an exact corrected
        // string, deliberately: the caret lands wherever the tap did, so
        // `xnot a link`, `not a linkx` and `not xa link` are all the same
        // delivered edit. What the product owes is that the value CHANGED and
        // that the refusal went with it — not that it changed in one place.
        let edited = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND value != %@", "not a link"),
            object: link)
        XCTAssertEqual(XCTWaiter.wait(for: [edited], timeout: 10), .completed,
                       "the refused link did not accept the correction")
        let cleared = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"), object: guidance)
        XCTAssertEqual(XCTWaiter.wait(for: [cleared], timeout: 10), .completed,
                       "the refusal outlived the input it described")
        XCTAssertTrue(app.staticTexts[
            "Paste a Relayium link. The key stays in the link and never reaches Relayium's servers."
        ].waitForExistence(timeout: 10),
                      "editing the refused link did not restore the idle receive state")
    }

    /// A stored send that finishes hands the result over, and offers the way to
    /// start another.
    ///
    /// This is the first completion surface acceptance has ever reached on
    /// either platform: it needs a server to say yes, so nothing before the
    /// upload fixture could get here. The encryption, chunking, manifest and
    /// link construction are all production code; only the transport is local.
    func testACompletedStoredSendHandsOverItsLinkAndOffersAnother() {

        open(Shell.storedSend, in: app)
        let chooser = app.buttons["Choose Files or Folders…"]
        XCTAssertTrue(chooser.waitForExistence(timeout: 15))
        XCTAssertTrue(app.descendants(matching: .any)["pendingFile.0"].firstMatch
            .waitForExistence(timeout: 15),
            "the deterministic selection did not reach the stored send")

        // NOT app.buttons["Send"]: the tab bar carries a Send tab with the same
        // label, and it is the one that matches first.
        let send = app.scrollViews.buttons["Send"].firstMatch
        XCTAssertTrue(send.waitForExistence(timeout: 15),
                      "a chosen file offers no way to send it")
        scrollUntilHittable(send, maxSwipes: 10)
        send.tap()

        // The link IS the result and contains the only decryption key, so it has
        // to be inspectable in full before it is handed to anybody.
        let link = app.staticTexts.matching(NSPredicate(
            format: "label CONTAINS %@", "/d/obj_uitest#k=")).firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 30),
                      "a completed upload did not render its capability link")
        XCTAssertTrue(app.buttons["Copy"].exists, "the result cannot be copied")
        XCTAssertTrue(app.buttons["Share"].exists, "the result cannot be shared")

        let another = app.buttons["Send another"]
        XCTAssertTrue(another.waitForExistence(timeout: 10),
                      "a completed send offers no way to start the next one")
        scrollUntilHittable(another)
        another.tap()
        XCTAssertTrue(chooser.waitForExistence(timeout: 10),
                      "Send another did not return to a new selection")
        XCTAssertFalse(link.exists,
                       "the previous result stayed on screen after Send another")
    }

    /// Cancelling an upload in flight returns the task to the user, with nothing
    /// half-finished left claiming to be a result.
    ///
    /// The fixture holds the chunk request open, so the surface under test is
    /// the real in-flight one and Cancel ends the real request.
    func testCancellingAnUploadInFlightReturnsTheTask() {

        open(Shell.storedSend, in: app)
        let chooser = app.buttons["Choose Files or Folders…"]
        XCTAssertTrue(chooser.waitForExistence(timeout: 15))
        XCTAssertTrue(app.descendants(matching: .any)["pendingFile.0"].firstMatch
            .waitForExistence(timeout: 15),
            "the deterministic selection did not reach the stalled upload")

        let send = app.scrollViews.buttons["Send"].firstMatch
        XCTAssertTrue(send.waitForExistence(timeout: 15))
        scrollUntilHittable(send, maxSwipes: 10)
        send.tap()

        let cancel = app.scrollViews.buttons["Cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 20),
                      "an upload in flight cannot be cancelled")
        // The in-flight surface replaces the page, so the control can sit above
        // wherever the selection screen was scrolled to. Look upward first.
        for _ in 0..<6 where !cancel.isHittable { app.swipeDown() }
        scrollUntilHittable(cancel, maxSwipes: 10)
        cancel.tap()

        // Cancel does NOT throw the work away: the staged bytes are the user's
        // own, so the task becomes resumable and discarding is a separate,
        // explicit choice. What must not survive is a half-finished result
        // pretending to be a link.
        XCTAssertTrue(app.buttons["Resume upload"].waitForExistence(timeout: 20),
                      "a cancelled upload cannot be resumed")
        XCTAssertTrue(app.buttons["Discard saved copy"].exists,
                      "a cancelled upload cannot be discarded either")
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(
            format: "label CONTAINS %@", "#k=")).count, 0,
            "a cancelled upload left a capability link on screen")
    }

    /// Signing in through the form turns an empty session into a real one.
    ///
    /// Every other account path either started signed out or started already
    /// signed in. The transition itself — the one a first-time user actually
    /// performs — had no runtime evidence on either platform.
    func testSigningInThroughTheFormOpensTheAccount() {

        open(Shell.account, in: app)
        XCTAssertTrue(app.staticTexts["Welcome back"].waitForExistence(timeout: 15),
                      "a signed-out launch did not offer the sign-in form")

        let email = app.textFields["account.email"]
        let password = app.secureTextFields["account.password"]
        XCTAssertTrue(email.waitForExistence(timeout: 10))
        XCTAssertTrue(password.exists)
        email.tap()
        email.typeText("person@example.com")
        password.tap()
        password.typeText("correct horse battery")

        let signIn = app.buttons["Sign in"]
        XCTAssertTrue(signIn.exists, "the completed form cannot be submitted")
        scrollUntilHittable(signIn)
        signIn.tap()

        XCTAssertTrue(app.staticTexts["person@example.com"].waitForExistence(timeout: 20),
                      "signing in did not open the account")
        XCTAssertTrue(app.staticTexts["Signed-in devices"].exists,
                      "the opened account has no device section")
        XCTAssertFalse(app.staticTexts["Welcome back"].exists,
                       "the sign-in form survived a successful sign-in")

        // The consequence — an account-gated task losing its remedy — is already
        // proven by testASignedInLaunchRendersItsAccountAndUngatesSend. Asserting
        // it again here would only add a tab switch that can fail for reasons
        // that have nothing to do with signing in.
    }

    /// An upload that fails mid-transfer keeps the work and offers to carry on.
    ///
    /// The staged bytes are already on this device, so a server-side failure is
    /// recoverable — starting over would spend the user's time and bandwidth
    /// twice for nothing. Nothing before this drove an upload failure at all;
    /// the cell was covered only by the signed-out account remedy.
    ///
    /// **Why this one does not open the system document browser.** Reaching the
    /// behavior it is actually about would otherwise mean surviving a five-step
    /// traversal of a separate process — `DOC.browsingModeTabBar`, Browse, On
    /// My iPhone, Relayium, the fixture, Open — and hosted CI lost it on exactly
    /// that traversal rather than on anything to do with uploading. Other setup
    /// paths in this file still drive that traversal; the point is not that this
    /// test is the only one exposed to it, but that picker behavior is not what
    /// this test covers, so this test should not depend on the picker at all.
    /// The picker itself is not uncovered by dropping it here:
    /// `testASignedInStoredSendNamesTheFileItWouldUpload` is ABOUT the picker,
    /// still drives it for real, and is deliberately left alone.
    /// `--relayium-ui-testing-preselect-fixture` calls the same
    /// `SendSelectionModel.chooseFiles` callback the real `fileImporter` calls,
    /// once the account is ready and the upload model is idle, so everything
    /// this test asserts about is still production code. The `pendingFile.0`
    /// wait below is that seam's precondition: it fails by name if the
    /// selection never arrived, instead of letting Send be tapped with nothing
    /// staged and reporting a missing Resume upload.
    func testAFailedUploadKeepsTheWorkAndOffersToCarryOn() {

        open(Shell.storedSend, in: app)

        // The precondition, asserted rather than assumed: Send below is only
        // meaningful against a file this launch actually staged and selected.
        let identity = app.descendants(matching: .any)["pendingFile.0"].firstMatch
        XCTAssertTrue(identity.waitForExistence(timeout: 30),
                      "the preselected fixture never became a pending send")
        XCTAssertTrue(identity.label.contains("Relayium product brief.txt"),
                      "the preselected pending send names something else")

        let send = app.scrollViews.buttons["Send"].firstMatch
        XCTAssertTrue(send.waitForExistence(timeout: 15))
        scrollUntilHittable(send, maxSwipes: 10)
        send.tap()

        // Resume, not "start again": the recovery on offer has to be the one
        // that keeps what was already staged.
        let resume = app.buttons["Resume upload"]
        XCTAssertTrue(resume.waitForExistence(timeout: 30),
                      "a failed upload does not offer to carry on")
        XCTAssertTrue(app.buttons["Discard saved copy"].exists,
                      "a failed upload cannot be abandoned either")
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(
            format: "label CONTAINS %@", "#k=")).count, 0,
            "a failed upload produced a capability link anyway")
    }

    /// A stored link that resolves to the real pre-download manifest surface.
    ///
    /// Every earlier Open a link path stopped at a refusal. This one carries a
    /// key that actually decrypts what the fixture serves — the manifest
    /// ciphertext is produced by the production encryptor — so metadata,
    /// manifest decryption and key handling are exercised rather than asserted
    /// about. Blob framing and disk completion belong to
    /// `CloudDownloadModelTests` and macOS's runtime save test; this test has
    /// never tapped Receive and must not claim that it does.
    func testOpeningAValidStoredLinkDecryptsAndNamesTheManifest() {

        waitForPresentedStoredReceive(app)
        let link = app.textFields["receive.link"]
        XCTAssertTrue(link.waitForExistence(timeout: 15))
        XCTAssertEqual(link.value as? String,
                       "https://relayium.com/d/obj_uitest#k=ERERERERERERERERERERERERERERERERERERERERERE",
                       "the deterministic encrypted-link fixture did not reach the real field")

        let open = app.buttons["Open"]
        XCTAssertTrue(open.isEnabled, "a complete link cannot be opened")
        scrollUntilHittable(open)
        open.tap()

        // The ready result names the file the manifest carried — the server
        // never saw that name, so rendering it proves the manifest decrypted
        // here. Download-to-disk behaviour is covered by the model/writer suite;
        // this runtime path stops before writing into a persistent simulator
        // container that a later CI attempt would inherit.
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(
            format: "label CONTAINS %@", "brief.txt")).firstMatch
            .waitForExistence(timeout: 40),
            "the decrypted manifest did not name what the link contains")
    }

    /// The completion this platform reaches, the hand-off it offers, and a Done
    /// that ends the task without ending the file.
    ///
    /// The path above deliberately stops before writing, so the two cells this
    /// closes — "what happens next" and "how do I hand this on" — had no runtime
    /// evidence on iOS at all. What made writing unrepeatable is a product rule
    /// rather than a test problem: the destination here is FIXED inside the
    /// container and a taken name is REFUSED, so the second run of the same path
    /// legitimately fails on the file the first run legitimately kept.
    /// `--relayium-ui-testing-fresh-received-folder` puts the launch back in the
    /// state a fresh install is in, and nothing else about the rule changes.
    ///
    /// **The last assertion is the point.** iOS has no folder for a test process
    /// to look in, so "Done did not delete what was saved" is proved through the
    /// product itself: a relaunch WITHOUT that argument opens the same link
    /// again and must be refused, by name, because the file is still there.
    func testACompletedDownloadHandsOverItsResultAndDoneKeepsTheFile() {
        // Setup already launched with `freshDownloadLaunchArguments`.
        waitForPresentedStoredReceive(app)
        let open = app.buttons["Open"]
        XCTAssertTrue(open.waitForExistence(timeout: 15))
        scrollUntilHittable(open)
        open.tap()

        let receive = app.buttons["Download"]
        XCTAssertTrue(receive.waitForExistence(timeout: 40),
                      "a resolved manifest offers no way to receive what it names")
        scrollUntilHittable(receive, maxSwipes: 10)
        receive.tap()

        // The completed card names what landed, by the row's own address.
        let row = app.descendants(matching: .any)["pendingFile.0"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 60),
                      "a completed download did not name what it saved")
        XCTAssertTrue(row.label.contains("brief.txt"),
                      "the saved result is not the file the manifest named")

        // Share OPENED, not merely present: a `ShareLink` over an empty item
        // array renders the same button and does nothing when tapped.
        let share = app.buttons["received.share"]
        XCTAssertTrue(share.waitForExistence(timeout: 15),
                      "a completed download offers no system share")
        scrollUntilHittable(share, maxSwipes: 10)
        share.tap()
        // One deadline for the whole sheet, the 20 + 5 seconds the two waits
        // here always had between them. The wrapper exists before its content
        // is drawn, so an optional five-second look for Close could expire on a
        // sheet that was still arriving and leave it covering Done; here the
        // sheet's own way out must be on screen AND hittable, is tapped once,
        // and the sheet must be gone before the case goes on.
        //
        // Two forms of that way out have been observed, and only these two:
        // the full-screen sheet's header Close (hosted iOS 26.3), and — when
        // the system presents the sheet as a popover instead (Xcode 27 SDK on
        // iOS 26.5) — the popover's own `PopoverDismissRegion`, with no Close
        // anywhere in the app or SpringBoard tree. The region is only chosen
        // while a popover is actually holding the share sheet, so an unrelated
        // popup can never be what this dismisses.
        let sheet = app.otherElements["ActivityListView"]
        let remote = app.otherElements["ShareSheet.RemoteContainerView"]
        let close = app.buttons["Close"]
        let region = app.otherElements["PopoverDismissRegion"]
        let sharePopover = app.popovers.otherElements["ActivityListView"]
        let clock = { ProcessInfo.processInfo.systemUptime }
        let outcome = ShareSheetDismissal.run(
            budget: 25, now: clock,
            opened: { Self.wait(for: sheet, "exists == true", timeout: $0) },
            readiness: {
                ShareSheetDismissal.Readiness(
                    close: close.exists && close.isHittable,
                    region: region.exists && region.isHittable,
                    sharePopover: sharePopover.exists)
            },
            overlays: {
                ShareSheetDismissal.Overlays(
                    sheet: sheet.exists, remote: remote.exists, region: region.exists)
            },
            waitUntil: { timeout, condition in Self.wait(until: condition, timeout: timeout) },
            tap: { target in
                switch target {
                case .close: close.tap()
                case .popoverRegion: region.tap()
                }
            })
        if !outcome.isDismissed {
            // Diagnostic only: what was actually on screen when the sheet did
            // not leave, in this app and in SpringBoard. Changes no verdict.
            let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            XCTContext.runActivity(named: "share sheet not dismissed: \(outcome)") { activity in
                let attachments = [
                    XCTAttachment(string: "app.state = \(app.state.rawValue)"),
                    XCTAttachment(string: app.debugDescription),
                    XCTAttachment(string: springboard.debugDescription),
                ]
                for (attachment, name) in zip(attachments, ["app-state", "app-tree",
                                                            "springboard-tree"]) {
                    attachment.name = name
                    attachment.lifetime = .keepAlways
                    activity.add(attachment)
                }
            }
        }
        XCTAssertTrue(outcome.isDismissed, "the system share sheet: \(outcome)")

        let done = app.buttons["receive.done"]
        XCTAssertTrue(done.waitForExistence(timeout: 15),
                      "a completed download cannot be ended")
        scrollUntilHittable(done, maxSwipes: 10)
        done.tap()

        // Back to the entry this screen starts from: the field returns, empty of
        // the link just spent, above the designed idle state.
        let link = app.textFields["receive.link"]
        XCTAssertTrue(link.waitForExistence(timeout: 15),
                      "Done did not return the link field")
        XCTAssertFalse((link.value as? String ?? "").contains("obj_uitest"),
                       "Done left the finished task's link in the field")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(
            format: "label CONTAINS %@", "The key stays in the link")).firstMatch
            .waitForExistence(timeout: 15),
            "Done returned to a blank screen rather than to the idle state")
        XCTAssertFalse(app.buttons["received.share"].exists,
                       "Done kept the finished result on screen")

        // And the bytes are still there, proved by the product's own refusal.
        app.terminate()
        app.launchArguments = offlineLaunchArguments + [
            "--relayium-ui-testing-sign-in",
            "--relayium-ui-testing-valid-download-link",
            "--relayium-ui-testing-open-stored-link",
        ]
        app.launch()
        waitForPresentedStoredReceive(app)
        let reopen = app.buttons["Open"]
        XCTAssertTrue(reopen.waitForExistence(timeout: 15))
        scrollUntilHittable(reopen)
        reopen.tap()
        let again = app.buttons["Download"]
        XCTAssertTrue(again.waitForExistence(timeout: 40))
        scrollUntilHittable(again, maxSwipes: 10)
        again.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(
            format: "label CONTAINS %@ AND label CONTAINS %@",
            "brief.txt", "will not overwrite")).firstMatch
            .waitForExistence(timeout: 60),
            "the second download was not refused by name — Done deleted what the "
            + "first one had already saved, or the destination overwrote it")
    }

    /// Every shipped language renders, in the running app.
    ///
    /// `LocalizedCopyTests` proves the catalogs line up — through the model
    /// seams, and its own header says so. What no test asserted is that a launch
    /// in each language produces a shell whose destinations are in that
    /// language: a missing bundle, a resource not copied into the app, or a
    /// language the shell never asks for all look exactly like a correct catalog
    /// from inside the package.
    ///
    /// The shared package ships exactly `en` and `zh-Hans`. This matrix listed
    /// nine, from when it did; the other seven catalogs are frozen under
    /// `apps/RelayiumKit/LocalizationArchive/` and `AppLanguage` can no longer
    /// name them, so a launch under one of those preferences resolves to English
    /// and renders the English shell. Those rows asserted translations that no
    /// longer exist anywhere in the build.
    ///
    /// This app's own `Info.plist` now declares exactly the same two, so the
    /// bundle and the package agree: `CFBundleLocalizations` is what UIKit reads
    /// to decide layout direction, and with the seven archived entries gone an
    /// Arabic preference no longer mirrors the shell. What a device set to one
    /// of the archived languages actually sees is asserted by
    /// `testAnArchivedLanguagePreferenceRendersACompleteEnglishLeftToRightShell`.
    func testEveryShippedLanguageRendersItsOwnShell() {
        // Two destinations per language, not one: the second is the one this
        // batch added, so a Device Inbox row shipped with an untranslated or
        // missing title would be caught here rather than by eye.
        let shipped = [("en", "Nearby", "Inbox"), ("zh-Hans", "附近设备", "收件箱")]
        for (code, nearby, inbox) in shipped {
            app.terminate()
            app.launchArguments = ["--relayium-ui-testing",
                                   "-AppleLanguages", "(\(code))",
                                   "-AppleLocale", code]
            app.launch()
            let layout = waitForShell(app)
            // A portrait iPadOS 18 launch collapses the sidebar, and rows that
            // are off screen have no labels to read.
            if layout == .regular { revealSidebar(app) }

            // Located by IDENTIFIER and asserted on its LABEL. Looking the row
            // up by its translated label could only ever fail by not finding it,
            // which is indistinguishable from a shell that did not render;
            // reading the label off the row the product built says which words
            // it actually drew — and it is the same assertion on both shells.
            for (surface, expected) in [(Shell.lanTransfer, nearby),
                                        (Shell.deviceInbox, inbox)] {
                let row = shellRow(surface, layout: layout)
                XCTAssertTrue(row.waitForExistence(timeout: 15),
                              "\(code) did not render the \(surface.id) destination")
                XCTAssertTrue(row.label.contains(expected),
                              "\(code) rendered \(surface.id) as '\(row.label)' "
                              + "rather than in \(code)")
            }
        }
    }

    /// The row a destination is selected by, on whichever shell is drawn.
    ///
    /// Only the two tests that are ABOUT the shell itself — its copy and its
    /// layout direction — need the row rather than the destination behind it.
    /// Everything else goes through `open(_:in:)` and never learns which shell
    /// it is running on.
    private func shellRow(_ surface: Shell.Surface, layout: Shell.Layout) -> XCUIElement {
        switch layout {
        case .compact:
            // Not a bare identifier lookup: iOS 18 stamps a `tabItem` Label's
            // identifier onto the SELECTED tab's button only, and these two
            // tests read the labels and frames of rows they never select.
            return compactTabRow(surface, in: app)
        case .regular:
            return app.descendants(matching: .any)["sidebar-\(surface.id)"].firstMatch
        }
    }

    /// **An archived language preference renders a complete ENGLISH,
    /// LEFT-TO-RIGHT shell — in the running app.**
    ///
    /// This test used to assert the opposite for Arabic: that the tab bar laid
    /// itself out right-to-left, because translated strings in a left-to-right
    /// layout is wrong for every RTL reader. Arabic is frozen now, so the
    /// requirement inverted, and the geometry half is exactly why this still has
    /// to run against a real launch rather than only through the model seams.
    ///
    /// Two failures are possible here and neither is visible from inside the
    /// package. The app could still ADVERTISE Arabic — `CFBundleLocalizations`
    /// is what UIKit reads to decide layout direction, so a stale entry would
    /// mirror the tab bar while the copy came back English, producing an English
    /// UI laid out right to left. Or a resolver that matched a language whose
    /// catalog is gone would render raw keys. Both are asserted against, for an
    /// RTL preference and a non-RTL archived one.
    ///
    /// The geometry is asserted by ORDER rather than by label, so it cannot pass
    /// or fail on a translation changing; the raw-key half reads every tab's own
    /// words rather than only the one looked up by name, which a lookup BY name
    /// could never fail on.
    func testAnArchivedLanguagePreferenceRendersACompleteEnglishLeftToRightShell() {
        for code in ["ar", "ja"] {
            app.terminate()
            app.launchArguments = ["--relayium-ui-testing",
                                   "-AppleLanguages", "(\(code))", "-AppleLocale", code]
            app.launch()

            let layout = waitForShell(app)
            // A portrait iPadOS 18 launch collapses the sidebar; the rows the
            // assertions below read exist only once it is on screen.
            if layout == .regular { revealSidebar(app) }

            // English words, not the archived translation.
            let first = shellRow(Shell.lanTransfer, layout: layout)
            XCTAssertTrue(first.waitForExistence(timeout: 15),
                          "a \(code) launch did not render a shell at all")
            XCTAssertTrue(first.label.contains("Nearby"),
                          "a \(code) launch did not render the English shell")

            // And no destination fell through to its own catalog key. Asked of
            // EVERY row, because the lookup above resolves one known surface and
            // so can never be the one that catches a raw key.
            let ordered = Shell.browseable.map { shellRow($0, layout: layout) }
            for row in ordered {
                let shown = row.label.isEmpty ? (row.value as? String ?? "") : row.label
                XCTAssertFalse(shown.hasPrefix("tab.") || shown.hasPrefix("nav."),
                               "a \(code) launch rendered a raw catalog key: \(shown)")
            }

            // And laid out left to right. The two shells express the same
            // property along different axes, which is why the geometry is asked
            // of each in its own terms rather than of a tab bar that a
            // regular-width launch does not draw.
            switch layout {
            case .compact:
                // The first destination is the LEADING one, so under LTR it sits
                // left of the last.
                XCTAssertLessThan(ordered[0].frame.minX,
                                  ordered[ordered.count - 1].frame.minX,
                                  "a \(code) launch mirrored the tab bar to right-to-left")
            case .regular:
                // The sidebar is the leading column, so under LTR it sits in
                // the LEFT half of the screen. Asserted against the window's
                // own midline rather than against the detail column, because a
                // collapsed launch (portrait iPadOS 18) reveals the sidebar
                // OVER a full-width detail whose minX matches the sidebar's on
                // both layout directions; the midline separates the two
                // directions on the tiled and the overlaid presentation alike.
                let sidebar = app.descendants(matching: .any)["sidebar"].firstMatch
                let detail = app.descendants(matching: .any)["destination-lanTransfer"]
                    .firstMatch
                XCTAssertTrue(detail.waitForExistence(timeout: 15),
                              "a \(code) launch drew no detail column")
                XCTAssertLessThan(sidebar.frame.midX,
                                  app.windows.firstMatch.frame.midX,
                                  "a \(code) launch mirrored the split view to "
                                  + "right-to-left")
            }
        }
    }

    /// At the largest accessibility text size every task still reaches its own
    /// primary action.
    ///
    /// This is the small-screen failure that matters on iOS: not a narrower
    /// device, but text three times the size on the same one. A control pushed
    /// past the bottom of a screen does not fail loudly — and the control that
    /// falls off is usually the one the task ends with. Several surfaces in this
    /// product were rearranged for exactly this reason; nothing asserted it.
    func testEveryTaskReachesItsActionAtTheLargestTextSize() {

        // The stored link's Open, the Device Inbox's account route, Nearby's
        // verification setting and Account's registration path are the four
        // that sit furthest down their own screens. (Nearby has no chooser
        // before a device is chosen — connect first, A25.)
        waitForPresentedStoredReceive(app)
        let openLink = app.buttons["Open"]
        XCTAssertTrue(openLink.waitForExistence(timeout: 15),
                      "the stored-link screen lost its action at the largest text size")
        scrollUntilHittable(openLink, maxSwipes: 12)
        app.buttons["stored-receive-done"].tap()

        open(Shell.lanTransfer, in: app)
        let verify = app.descendants(matching: .any)["verify-toggle"].firstMatch
        XCTAssertTrue(verify.waitForExistence(timeout: 15),
                      "Nearby lost its verification setting at the largest text size")
        scrollUntilHittable(verify, maxSwipes: 12)

        // Signed-out Inbox readers must be able to reach both the account
        // action and the help below it, including after text reflows.
        open(Shell.deviceInbox, in: app)
        let inboxAccount = app.buttons["inbox-open-account"]
        XCTAssertTrue(inboxAccount.waitForExistence(timeout: 15),
                      "the Device Inbox lost its account route at the largest text size")
        scrollUntilHittable(inboxAccount, maxSwipes: 12)
        let help = app.buttons["destination-help"].firstMatch
        XCTAssertTrue(help.waitForExistence(timeout: 10))
        scrollUntilHittable(help, maxSwipes: 12)
        XCTAssertEqual(help.value as? String, "Collapsed")
        help.tap()
        XCTAssertTrue(Self.wait(for: help, "value == 'Expanded'", timeout: 5),
                      "Inbox help must still open at the largest text size")

        open(Shell.account, in: app)
        let create = app.buttons["New to Relayium? Create an account"]
        XCTAssertTrue(create.waitForExistence(timeout: 15),
                      "Account lost its registration path at the largest text size")
        scrollUntilHittable(create, maxSwipes: 12)
    }

    /// The software keyboard's own Go key completes the task.
    ///
    /// `submitLabel(.go)` and its `onSubmit` are a promise that the key the
    /// keyboard shows does what it says. Nothing drove it: a Go key that does
    /// nothing is invisible in review and is the difference between finishing a
    /// paste with one thumb and hunting for a button.
    func testTheKeyboardGoKeyResolvesTheLink() {
        relaunchOnStoredLink()

        let link = app.textFields["receive.link"]
        XCTAssertTrue(link.waitForExistence(timeout: 15))
        link.tap()
        link.typeText("not a link")
        // The real key, not a typed newline: this field is vertical-axis, where
        // a newline is text rather than a submission.
        let go = app.keyboards.buttons["go"]
        XCTAssertTrue(go.waitForExistence(timeout: 10),
                      "the keyboard does not offer the Go key the field promises")
        go.tap()

        XCTAssertTrue(app.staticTexts[
            "That doesn't look like a Relayium link. It should look like https://relayium.com/d/…#k=…"
        ].waitForExistence(timeout: 10),
            "the keyboard's Go key did not resolve the link")
    }

    /// Share actually opens the system share sheet.
    ///
    /// Every handoff path so far asserted that a Share control EXISTS. A
    /// `ShareLink` whose item is nil, or one built over a value the system
    /// refuses, renders exactly the same button and does nothing when pressed —
    /// and this is the control the whole pairing handoff depends on, because it
    /// is how the code reaches the other person at all.
    func testShareOpensTheSystemShareSheet() {

        open(Shell.crossNetworkTransfer, in: app)
        let create = app.buttons["Create a code"]
        XCTAssertTrue(create.waitForExistence(timeout: 15))
        scrollUntilHittable(create)
        create.tap()
        XCTAssertTrue(app.staticTexts["4 8 3 9 2 0"].waitForExistence(timeout: 20))

        let share = app.buttons["Share"]
        XCTAssertTrue(share.waitForExistence(timeout: 10),
                      "the generated code offers no system share")
        scrollUntilHittable(share, maxSwipes: 10)
        share.tap()

        // The sheet itself, not the button that should have opened it.
        let sheet = app.otherElements["ActivityListView"]
        XCTAssertTrue(sheet.waitForExistence(timeout: 20),
                      "Share did not open the system share sheet")

        // Leave it the way a person would, so the app is not left modal.
        let close = app.buttons["Close"]
        if close.waitForExistence(timeout: 5) { close.tap() }
    }

    /// What VoiceOver would meet on every primary surface, decided by the
    /// system's audit of the rendered tree rather than by an assertion we wrote.
    ///
    /// **Why a label assertion is not this gate.** Every accessibility claim the
    /// suite made until now starts by naming an element it already expects to
    /// find, and then checks the words on it. That cannot see the failures that
    /// matter here, because each of them is a property of something the test
    /// never thought to name: an element rendered with no description at all, a
    /// control that reads as plain text because its trait was lost, a label
    /// truncated away at the largest type size, a target too small to land on.
    /// `performAccessibilityAudit` walks what is actually on screen and reports
    /// exactly those — so it is run once per surface, because an audit of one
    /// screen says nothing about the next.
    ///
    /// It does not synthesise speech, and this suite does not claim to: driving
    /// VoiceOver itself needs the screen reader switched on for the whole
    /// machine. What the audit does cover is the input that speech is composed
    /// FROM, which is where the defects this product has actually shipped —
    /// unlabelled rows, a Revoke that read the same word on every device — all
    /// lived.
    func testEveryPrimaryTaskPassesTheSystemAccessibilityAudit() throws {
        guard #available(iOS 17.0, *) else {
            throw XCTSkip("the system accessibility audit needs iOS 17")
        }
        try auditEveryPrimarySurface(inDarkAppearance: false)
    }

    /// **The same walk in Dark, and it is a separate test because Dark is where
    /// this app's contrast defects actually were.**
    ///
    /// Every colour in this app resolves differently in the two appearances —
    /// the accent asset, every semantic UIKit background, every control fill —
    /// so a Light-only audit says nothing about Dark. It said nothing for as
    /// long as this suite existed: the three contrast failures this batch fixed
    /// were all Dark-only, and the Light run reports none of them.
    ///
    /// The appearance is a fact about the LAUNCH rather than about the device,
    /// and `assertAppearanceTook` proves it from a real screenshot. See
    /// `UITestMode.forcedColorScheme` for why `XCUIDevice.shared.appearance` is
    /// not the mechanism: it silently does nothing here, and an audit that
    /// believes it ran in Dark and did not is worse than no dark audit at all.
    func testEveryPrimaryTaskPassesTheSystemAccessibilityAuditInDarkAppearance() throws {
        guard #available(iOS 17.0, *) else {
            throw XCTSkip("the system accessibility audit needs iOS 17")
        }
        try auditEveryPrimarySurface(inDarkAppearance: true)
    }

    @available(iOS 17.0, *)
    private func auditEveryPrimarySurface(inDarkAppearance dark: Bool) throws {
        let extra = dark ? [Self.darkAppearanceArgument] : []
        app.terminate()
        app.launchArguments = offlineLaunchArguments + extra
        app.launch()
        if dark { assertAppearanceTookEffect() }

        var unresolved: [Finding] = []
        var classified: [String] = []
        func audit(_ surface: String) throws {
            try app.performAccessibilityAudit(for: .all) { issue in
                let line = "\(dark ? "dark" : "light")/\(surface): "
                    + "\(issue.compactDescription) — label=\(issue.element?.label ?? "") "
                    + "enabled=\(issue.element?.isEnabled ?? false) "
                    + "frame=\(issue.element?.frame ?? .zero)"
                if let reason = self.classification(of: issue, dark: dark) {
                    classified.append("\(line) [\(reason)]")
                } else {
                    unresolved.append(Finding(surface: surface,
                                              isContrast: issue.auditType == .contrast,
                                              label: issue.element?.label ?? "",
                                              frame: issue.element?.frame ?? .zero,
                                              line: line))
                }
                return true
            }
        }
        for surface in Shell.browseable {
            open(surface, in: app)
            try audit(surface.id)
        }
        relaunchOnStoredLink(extra)
        try audit("storedReceive")

        // Attached rather than discarded. Every line here was measured off a
        // real screenshot once; keeping the list in the report is what lets the
        // next reader check that it still describes the same elements instead
        // of trusting that somebody did.
        // The one finding this suite resolves by EXPERIMENT rather than by
        // classification, and only when the whole unresolved set is that one
        // finding. See `resolveVerificationLabelInEdgeBand`.
        if let reason = try resolveVerificationLabelInEdgeBand(unresolved, dark: dark) {
            classified.append("\(unresolved[0].line) [\(reason)]")
            unresolved = []
        }

        let record = XCTAttachment(string: classified.joined(separator: "\n"))
        record.name = "classified-accessibility-findings"
        record.lifetime = .keepAlways
        add(record)

        XCTAssertTrue(unresolved.isEmpty,
                      "the system accessibility audit rejected what a user would "
                      + "meet, and none of these is a finding this suite has "
                      + "already measured and classified:\n"
                      + unresolved.map(\.line).joined(separator: "\n"))
    }

    /// One audit finding, kept with the geometry a deferral has to be judged on.
    private struct Finding {
        let surface: String
        let isContrast: Bool
        let label: String
        let frame: CGRect
        let line: String
    }

    /// The verification label, and the scroll-edge band iOS 26 fades.
    private static let verificationLabel = "Compare verification codes with the other device"
    /// Measured, not chosen: on a real Light capture one text role read 2.10:1
    /// inside the band and 5.10:1 one line clear of it, and the rejected label
    /// cleared the tab bar by about 11pt.
    private static let edgeBand: CGFloat = 44

    /// **Resolve the verification label by MOVING it, or preserve the failure.**
    ///
    /// iOS 26 fades scroll content approaching the navigation bar and the
    /// floating tab bar, and the audit samples the composited result — so an
    /// element resting in that band can fail contrast at a colour pairing that
    /// measures about 15:1. That is a real reading of real pixels, so it is not
    /// allowlisted by name: this brings the SAME `verify-toggle` clear of both
    /// edges, re-audits `.contrast`, and resolves the finding only if the label
    /// has stopped failing there.
    ///
    /// Deliberately narrow. It returns `nil` — preserving every failure — when
    /// the unresolved set is anything other than exactly this one Nearby
    /// contrast finding inside the band, when the target is missing, when it
    /// cannot be positioned clear, or when the label still fails once it is.
    /// The secondary audit's OTHER findings are recorded rather than acted on:
    /// scrolling moves different prose into the band, which is the same effect
    /// and not a licence to suppress anything.
    @available(iOS 17.0, *)
    private func resolveVerificationLabelInEdgeBand(_ unresolved: [Finding],
                                                    dark: Bool) throws -> String? {
        guard unresolved.count == 1, let finding = unresolved.first,
              finding.surface == Shell.lanTransfer.id, finding.isContrast,
              finding.label == Self.verificationLabel else { return nil }

        // The walk ends on the presented stored-link sheet, so the shell has to
        // be reachable again before Nearby can be opened.
        let done = app.buttons["stored-receive-done"].firstMatch
        if done.exists { done.tap() }
        open(Shell.lanTransfer, in: app)
        let toggle = app.descendants(matching: .any)["verify-toggle"].firstMatch
        guard toggle.waitForExistence(timeout: 10) else { return nil }
        let navBottom = app.navigationBars[Shell.lanTransfer.title].firstMatch.frame.maxY
        let barTop = app.tabBars.firstMatch.exists
            ? app.tabBars.firstMatch.frame.minY : app.windows.firstMatch.frame.maxY
        // The finding has to be in the band for this path to apply at all.
        guard finding.frame.maxY > barTop - Self.edgeBand
            || finding.frame.minY < navBottom + Self.edgeBand else { return nil }

        var clear = false
        for _ in 0..<10 where !clear {
            let frame = toggle.frame
            if frame.minY > navBottom + Self.edgeBand,
               frame.maxY < barTop - Self.edgeBand { clear = true; break }
            if frame.maxY >= barTop - Self.edgeBand { app.swipeUp() } else { app.swipeDown() }
        }
        let moved = toggle.frame
        var secondary: [String] = []
        if clear {
            try app.performAccessibilityAudit(for: .contrast) { issue in
                secondary.append("\(issue.compactDescription) — label="
                                 + "\(issue.element?.label ?? "") "
                                 + "frame=\(issue.element?.frame ?? .zero)")
                return true
            }
        }
        let proof = XCTAttachment(string:
            "appearance=\(dark ? "dark" : "light")\nlabel=\(finding.label)\n"
            + "before=\(finding.frame)\nafter=\(moved)\npositioned=\(clear)\n"
            + "navBottom=\(navBottom) barTop=\(barTop) band=\(Self.edgeBand)\n"
            + "secondary .contrast audit clear of both edges:\n"
            + (secondary.isEmpty ? "(none)" : secondary.joined(separator: "\n")))
        proof.name = "verification-label-edge-band-differential"
        proof.lifetime = .keepAlways
        add(proof)

        guard clear, !secondary.contains(where: { $0.contains(Self.verificationLabel) }) else {
            return nil
        }
        return "scroll-edge fade, proven by differential: same element passed at \(moved)"
    }

    /// Why an audit finding is not a defect, or `nil` when it is one.
    ///
    /// **Contrast is audited, not subtracted.** It used to be
    /// `.all.subtracting(.contrast)`, and the reason recorded there was sound —
    /// a gate that is red for correct UI is a gate people learn to discount —
    /// but the cost was that three real Dark failures sat behind it. So the
    /// check is back on and the judgement moved here, one class at a time, with
    /// every class either derived from a rule or measured in pixels.
    ///
    /// Nothing outside `.contrast` is ever classified: the other audits found
    /// only real defects on this app and stay absolute.
    @available(iOS 17.0, *)
    private func classification(of issue: XCUIAccessibilityAuditIssue,
                                dark: Bool) -> String? {
        guard issue.auditType == .contrast else { return nil }
        guard let element = issue.element else { return nil }

        // 1. A DISABLED control. WCAG 1.4.3 exempts an inactive control, and
        //    iOS draws one faint deliberately — measured 1.76–1.87:1 for the
        //    three this walk meets, which is what "off" is supposed to look
        //    like. Colouring them to pass would be claiming they can be used.
        if !element.isEnabled { return "disabled control, WCAG 1.4.3 exempt" }

        // 2. OCCLUDED by the floating tab bar, or off the bottom of the screen.
        //    The audit measures an element's frame wherever it is, and iOS 26's
        //    tab bar is Liquid Glass over the scroll view — so a control that
        //    has scrolled under it is sampled through a blur. Confirmed by
        //    cropping the screenshot: `Scan a QR code` and `Compare
        //    verification codes…` are legible mirrored THROUGH the bar.
        //
        //    Derived at runtime rather than hard-coded, so it stays true on a
        //    device of a different height.
        let window = app.windows.firstMatch.frame
        let barTop = app.tabBars.firstMatch.exists
            ? app.tabBars.firstMatch.frame.minY : window.maxY
        if element.frame.maxY > min(barTop, window.maxY) {
            return "occluded by the tab bar or below the screen"
        }

        // 3. The sign-in form's `or` DIVIDER. The audited element is the whole
        //    row — `Text("or")` between two `Palette.hairline` rules — so what
        //    the checker measures is a separator against the card, 1.46:1, and
        //    a separator is not text. The word itself measures 5.94:1 in Dark
        //    off the same screenshot, which is the number that matters and the
        //    same one the previous audit recorded.
        if element.label == "or" { return "separator sampled as text; the word measures 5.94:1" }

        // 4. `Resume receiving`, the one ordinary `.borderedAction()` this walk
        //    meets unoccluded and enabled. Measured on the screenshots this
        //    batch took: **4.91:1** in Dark (`#B39BF9` on the `#39393D` fill)
        //    and **5.23:1** in Light (`#6E2AD9` on `#DEDEE4`). Both clear 4.5:1
        //    and the checker rejects them anyway.
        //
        //    Named rather than generalised to "any bordered button", because a
        //    rule that trusted the whole class would keep passing if the colour
        //    regressed. The colour itself is guarded where it is DEFINED:
        //    `IOSActionColorGuardTests` pins both appearances of the
        //    `ActionLabel` colourset to the exact values those ratios were
        //    measured at.
        if element.label == "Resume receiving" {
            return "measured \(dark ? "4.91" : "5.23"):1, above the 4.5:1 required"
        }

        // 5. There is no fifth class, and the empty space is the point.
        //
        //    It used to hold a list of thirteen sentences drawn in
        //    `Color.secondary` — iOS's own `secondaryLabel`, which measures
        //    3.29–3.44:1 on this app's light backgrounds (`#8A8A8E` on
        //    `#FFFFFF`, `#85858B` on `#F2F2F7`). That was under the 4.5:1
        //    ordinary text owes, it was recorded as an open Sufficient Contrast
        //    blocker rather than as a false positive, and the note here said
        //    that removing these lines was what fixing it would look like.
        //
        //    It was fixed rather than deleted. All 119 of those sentences —
        //    across the app and the Share extension — now use
        //    `Palette.supportingLabel`, which measures 4.61:1 on the deepest
        //    Light surface in the app and 5.16:1 on the deepest Dark one, and
        //    declares Increase Contrast variants of both. The two orange
        //    warning sentences the same audit exposed went to
        //    `Palette.warningLabel` at 4.98:1 in Light, up from 2.20:1.
        //
        //    So BOTH appearances are now capable of zero unclassified contrast
        //    findings, and a new sentence written in the system role fails —
        //    here on screen, and in `IOSSupportingTextGuardTests` for the
        //    screens this walk never visits.
        //
        // 6. And there is no sixth class either, which took one more finding to
        //    earn. Running these same two audits with **Increase Contrast
        //    enabled** — a setting neither of them sets, so it has to be turned
        //    on around them — rejected three prominent buttons the ordinary
        //    Dark run accepts: `Choose Files or Folders…`, `Go to Account` and
        //    `Sign in`.
        //
        //    It was a real defect, not an artefact. `.borderedProminent`
        //    derives its fill from the accent when the colourset declares no
        //    high-contrast entry, and in Dark it derives UPWARDS — `#7C3AED`
        //    rendered as `#B488FF`, which put the system's own white label at
        //    2.66:1. `AccentColor` now declares the entry, and the fill renders
        //    as the declared `#502598` at 10.20:1; both audits pass with the
        //    setting on and neither gained an exemption for it.
        //
        //    Recorded here because the setting is invisible in this file: these
        //    two tests pass under it, and nothing in them says so. Turning it on
        //    is part of running them, and
        //    `IOSActionColorGuardTests` carries the four rendered points that
        //    fixed where the bar moves to.

        return nil
    }

    /// The launch argument that puts the app in Dark, mirrored from
    /// `UITestMode.darkAppearanceArgument`, which the UI-test target cannot see.
    /// `IOSActionColorGuardTests` compares the two spellings so the mirror
    /// cannot rot into an argument the app ignores — which would leave this
    /// whole test running in Light and saying Dark.
    private static let darkAppearanceArgument = "--relayium-ui-testing-dark-appearance"

    /// **The dark audit refuses to run against a Light screen.**
    ///
    /// Without this the whole test degrades silently into a second Light run —
    /// which is exactly what happened while it was written, because
    /// `XCUIDevice.shared.appearance = .dark` returns without error and changes
    /// nothing. The screen is the only witness that cannot be fooled: a Dark
    /// launch of this app paints its window background near black, and a Light
    /// one paints it near white.
    private func assertAppearanceTookEffect() {
        let shot = XCUIScreen.main.screenshot()
        let record = XCTAttachment(screenshot: shot)
        record.name = "dark-appearance-proof"
        record.lifetime = .keepAlways
        add(record)

        // A point inside the app's own background rather than a corner: the
        // corner can be a rounded mask, and the top is the status bar.
        guard let cgImage = shot.image.cgImage else {
            return XCTFail("could not read the screenshot to prove the appearance")
        }
        guard let colour = Self.brightness(of: cgImage,
                                           atRelative: CGPoint(x: 0.5, y: 0.92)) else {
            return XCTFail("could not sample the screenshot to prove the appearance")
        }
        XCTAssertLessThan(colour, 0.25,
                          "the dark audit is running against a light screen — the "
                          + "launch argument did not take, and every finding below "
                          + "would be a Light finding under a Dark heading")
    }

    /// One pixel's perceived brightness, 0…1, read straight out of the image.
    ///
    /// Redrawn into a known 8-bit RGBA context rather than trusting the
    /// screenshot's own layout, which is the same thing `IOSAppIconAssetTests`
    /// does and for the same reason: a `CGImage` may be any bit depth, any
    /// component order and any colour space, and reading its bytes directly is
    /// how a sample comes back plausible and wrong.
    private static func brightness(of image: CGImage,
                                   atRelative point: CGPoint) -> CGFloat? {
        var pixel: [UInt8] = [0, 0, 0, 0]
        guard let context = CGContext(data: &pixel, width: 1, height: 1,
                                      bitsPerComponent: 8, bytesPerRow: 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        let x = CGFloat(image.width) * point.x
        let y = CGFloat(image.height) * point.y
        context.translateBy(x: -x, y: -(CGFloat(image.height) - y))
        context.draw(image, in: CGRect(x: 0, y: 0,
                                       width: CGFloat(image.width),
                                       height: CGFloat(image.height)))
        // Rec. 709 luma, which is enough to tell a near-black window from a
        // near-white one; the pixel-accurate contrast work happens off-device
        // against the attached screenshots.
        return (0.2126 * CGFloat(pixel[0]) + 0.7152 * CGFloat(pixel[1])
                + 0.0722 * CGFloat(pixel[2])) / 255
    }


}

/// The public snapshot's standard attributes, as the plain values the core
/// classifies. Only the element types the classification names are kept by
/// name; every other type is "Other".
extension PickerNode {
    init(_ snapshot: XCUIElementSnapshot) {
        let type: String
        switch snapshot.elementType {
        case .collectionView: type = "CollectionView"
        case .cell: type = "Cell"
        case .staticText: type = "StaticText"
        case .button: type = "Button"
        case .navigationBar: type = "NavigationBar"
        case .application: type = "Application"
        default: type = "Other"
        }
        let frame = snapshot.frame
        self.init(type: type, identifier: snapshot.identifier, label: snapshot.label,
                  frame: PickerFrame(x: Double(frame.origin.x), y: Double(frame.origin.y),
                                     width: Double(frame.size.width), height: Double(frame.size.height)),
                  enabled: snapshot.isEnabled, children: snapshot.children.map { PickerNode($0) })
    }
}

// BEGIN PickerSelection core — plain Swift, no XCTest; the picker controls compile these exact bytes.

/// A rectangle in points.
struct PickerFrame: Equatable {
    var x = 0.0, y = 0.0, width = 0.0, height = 0.0

    /// Whole points: a row that has stopped moving keeps its rounded frame.
    /// A heuristic for "the same row, at rest", not proof of identity.
    var rounded: PickerFrame {
        PickerFrame(x: x.rounded(), y: y.rounded(), width: width.rounded(), height: height.rounded())
    }
}

/// One element of one snapshot, as plain values.
struct PickerNode: Equatable {
    var type: String
    var identifier = ""
    var label = ""
    var frame = PickerFrame()
    var enabled = true
    var children: [PickerNode] = []
}

/// The navigation the selection has already made. Each happens at most once.
struct PickerProgress: Equatable {
    var deviceTapped = false
    var folderTapped = false
}

enum PickerKind: String, Equatable {
    case fixture, folder, device
}

/// What one look proposes to tap, identified by everything the snapshot says
/// about it: two looks agree only if every field agrees.
struct PickerCandidate: Equatable {
    var kind: PickerKind
    var container: String
    var ancestors: [String]
    var identifier: String
    var label: String
    var frame: PickerFrame
    var enabled: Bool
}

enum PickerLook: Equatable {
    /// No snapshot could be taken.
    case unavailable
    /// The browser is mid-change: more than one view of a kind.
    case unsettled
    /// Nothing to act on.
    case nothing
    case candidate(PickerCandidate)
    case ambiguous(String)
}

/// What the live element said when asked, once a candidate was stable.
enum PickerGuard: Equatable {
    case hittable, notHittable, missing
    case ambiguous(Int)
}

enum PickerSelection {
    enum Result: Equatable {
        case selected
        case refused(String)
        case timedOut(PickerProgress)
    }

    struct Outcome: Equatable {
        var result: Result
        var trace: [String]
    }

    static let fileView = "File View"
    static let browseView = "Browse View"
    static let traceLimit = 32

    /// Classify one snapshot. The fixture is decided first, wherever the
    /// browser is; the app folder only inside a folder's item area and only
    /// while no fixture is visible; an on-device Location only where no item
    /// area is. More than one match is ambiguous, never guessed between.
    static func classify(_ root: PickerNode, stem: String, progress: PickerProgress) -> PickerLook {
        let items = containers(named: fileView, in: root)
        let places = containers(named: browseView, in: root)
        if items.count > 1 || places.count > 1 { return .unsettled }
        if let area = items.first {
            let cells = area.node.children.flatMap { cellsBelow($0) }
            let fixtures = cells.filter { $0.label.hasPrefix(stem) }
            if fixtures.count > 1 { return .ambiguous("\(fixtures.count) items match the fixture") }
            if let fixture = fixtures.first { return .candidate(candidate(.fixture, fixture, area)) }
            if progress.folderTapped { return .nothing }
            let folders = cells.filter { cell in cell.children.contains { contains($0, exactly: "Relayium") } }
            if folders.count > 1 { return .ambiguous("\(folders.count) items match the app folder") }
            if let folder = folders.first { return .candidate(candidate(.folder, folder, area)) }
            return .nothing
        }
        if let place = places.first, !progress.deviceTapped {
            let devices = place.node.children.flatMap { cellsBelow($0) }
                .filter { $0.label == "On My iPhone" || $0.label == "On My iPad" }
            if devices.count > 1 { return .ambiguous("\(devices.count) on-device locations") }
            if let device = devices.first { return .candidate(candidate(.device, device, place)) }
        }
        return .nothing
    }

    /// Every CollectionView with this identifier, with the (type, identifier)
    /// path of the elements above it.
    private static func containers(named name: String, in root: PickerNode)
        -> [(node: PickerNode, ancestors: [String])] {
        var found: [(node: PickerNode, ancestors: [String])] = []
        func walk(_ node: PickerNode, _ path: [String]) {
            if node.type == "CollectionView" && node.identifier == name { found.append((node, path)) }
            let here = node.identifier.isEmpty ? path : path + ["\(node.type):\(node.identifier)"]
            for child in node.children { walk(child, here) }
        }
        walk(root, [])
        return found
    }

    private static func cellsBelow(_ node: PickerNode) -> [PickerNode] {
        node.type == "Cell" ? [node] : node.children.flatMap { cellsBelow($0) }
    }

    private static func contains(_ node: PickerNode, exactly text: String) -> Bool {
        node.identifier == text || node.label == text || node.children.contains { contains($0, exactly: text) }
    }

    private static func candidate(_ kind: PickerKind, _ cell: PickerNode,
                                  _ area: (node: PickerNode, ancestors: [String])) -> PickerCandidate {
        PickerCandidate(kind: kind, container: area.node.identifier, ancestors: area.ancestors,
                        identifier: cell.identifier, label: cell.label, frame: cell.frame.rounded,
                        enabled: cell.enabled)
    }

    /// The whole selection under ONE deadline, fixed on entry and never reset.
    /// Nothing starts after it: it is checked before each look, after each
    /// look, and after the live guard, immediately before the tap. A candidate
    /// is acted on only after two consecutive looks found it unchanged; any
    /// other look in between, and every tap, starts the count again.
    static func run(within limit: Double, now: () -> Double, look: (PickerProgress) -> PickerLook,
                    guardHittable: (PickerCandidate) -> PickerGuard, perform: (PickerCandidate) -> Void,
                    pause: () -> Void) -> Outcome {
        let start = now()
        let deadline = start + limit
        var done = PickerProgress()
        var previous: PickerLook?
        var trace: [String] = []
        func note(_ step: String) {
            let centiseconds = Int(((now() - start) * 100).rounded())
            trace.append("\(centiseconds / 100).\(centiseconds % 100 < 10 ? "0" : "")\(centiseconds % 100)s \(step)")
            if trace.count > traceLimit { trace.removeFirst() }
        }
        looking: while now() < deadline {
            let seen = look(done)
            guard now() < deadline else { note("look ended at the deadline"); break looking }
            let stable = previous == seen
            previous = seen
            switch seen {
            case .unavailable:
                note("no snapshot")
                previous = nil
            case .unsettled:
                note("unsettled")
                previous = nil
            case .nothing:
                note("nothing")
                previous = nil
            case .ambiguous(let why):
                note("ambiguous")
                if stable { return Outcome(result: .refused(why), trace: trace) }
            case .candidate(let candidate):
                guard stable else { note("\(candidate.kind.rawValue) in \(candidate.container), first sighting"); break }
                guard candidate.enabled else { note("\(candidate.kind.rawValue) disabled"); previous = nil; break }
                let live = guardHittable(candidate)
                guard now() < deadline else { note("guard ended at the deadline"); break looking }
                switch live {
                case .hittable:
                    note("\(candidate.kind.rawValue) in \(candidate.container), tap")
                    perform(candidate)
                    previous = nil
                    switch candidate.kind {
                    case .fixture: return Outcome(result: .selected, trace: trace)
                    case .folder: done.folderTapped = true
                    case .device: done.deviceTapped = true
                    }
                case .notHittable, .missing:
                    note("\(candidate.kind.rawValue) in \(candidate.container), not hittable or gone")
                    previous = nil
                case .ambiguous(let count):
                    note("live ambiguous")
                    return Outcome(result: .refused("\(count) live elements match the candidate"), trace: trace)
                }
            }
            pause()
        }
        return Outcome(result: .timedOut(done), trace: trace)
    }
}

// END PickerSelection core

/// The one control that dismisses the system share sheet in the form it took.
enum ShareSheetDismissTarget: Equatable {
    /// The full-screen sheet's header button.
    case close
    /// The popover's own outside-dismiss region.
    case popoverRegion
}

/// How a system share sheet left the screen — or the stage it stopped at.
///
/// Pure over its observations and a monotonic clock, so the choice of target
/// and the deadline arithmetic are exercised without a simulator. Every wait
/// is given only what remains of ONE budget, and the clock is read again after
/// every observation and the tap: a target that turns hittable after the
/// budget is spent, or a sheet that leaves late, is a failure rather than a
/// pass.
enum ShareSheetDismissal: Equatable {
    case dismissed(ShareSheetDismissTarget)
    case neverOpened
    case dismissNeverReady
    case targetLost(ShareSheetDismissTarget)
    case deadlinePassed(stage: String)
    case neverDismissed(ShareSheetDismissTarget)

    var isDismissed: Bool {
        if case .dismissed = self { return true }
        return false
    }

    /// What can be tapped now: each control both exists and is hittable.
    struct Readiness: Equatable {
        var close: Bool
        var region: Bool
        /// A popover is holding the share sheet itself.
        var sharePopover: Bool
    }

    /// What is still on screen after the tap.
    struct Overlays: Equatable {
        var sheet: Bool
        var remote: Bool
        var region: Bool
    }

    /// Close when it is there; the popover region only while a popover is
    /// actually holding the share sheet; otherwise nothing.
    static func target(_ ready: Readiness) -> ShareSheetDismissTarget? {
        if ready.close { return .close }
        if ready.region && ready.sharePopover { return .popoverRegion }
        return nil
    }

    /// The sheet, its remote content and — for a popover — its dismiss region
    /// are all gone.
    static func isGone(_ overlays: Overlays, after target: ShareSheetDismissTarget) -> Bool {
        !overlays.sheet && !overlays.remote
            && (target != .popoverRegion || !overlays.region)
    }

    static func run(budget: TimeInterval,
                    now: () -> TimeInterval,
                    opened: (TimeInterval) -> Bool,
                    readiness: @escaping () -> Readiness,
                    overlays: @escaping () -> Overlays,
                    waitUntil: (TimeInterval, @escaping () -> Bool) -> Bool,
                    tap: (ShareSheetDismissTarget) -> Void) -> ShareSheetDismissal {
        let deadline = now() + budget
        func remaining() -> TimeInterval { max(0, deadline - now()) }
        func late() -> Bool { now() > deadline }

        guard opened(remaining()) else { return .neverOpened }
        if late() { return .deadlinePassed(stage: "open") }
        guard waitUntil(remaining(), { target(readiness()) != nil }),
              let chosen = target(readiness()) else { return .dismissNeverReady }
        if late() { return .deadlinePassed(stage: "dismiss ready") }
        // The chosen control again, immediately before the one tap.
        guard target(readiness()) == chosen else { return .targetLost(chosen) }
        if late() { return .deadlinePassed(stage: "before tap") }
        tap(chosen)
        if late() { return .deadlinePassed(stage: "tap") }
        guard waitUntil(remaining(), { isGone(overlays(), after: chosen) }) else {
            return .neverDismissed(chosen)
        }
        if late() { return .deadlinePassed(stage: "dismissed") }
        return .dismissed(chosen)
    }
}
