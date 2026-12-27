import XCTest
@testable import RelayiumAppKit

/// What the Device Inbox surfaces are NOT allowed to contain.
///
/// Modelled on `MacSurfaceGuardTests` and for the same reason: these are
/// ABSENCES, and an absence has no runtime to observe. Four of them decide
/// whether the round's central claims are true at all.
///
///  1. **The receiver is app-scoped.** The product claim is that a Mac with its
///     window closed still receives. A controller owned by a view or by the
///     Settings scene stops the moment that scene goes away — which is precisely
///     the case the capability exists for.
///  2. **The session observer subscribes before any scene.** A sign-out or an
///     account switch must cancel the loop even while no window exists, and a
///     view-scoped observer is absent for exactly that interval.
///  3. **No surface renders a received file name or path.** The menu bar is drawn
///     over whatever the user is presenting; a notification preview is drawn on
///     the lock screen.
///  4. **No renderer may fall through to ready.** `InboxRuntimeState` is closed
///     and every renderer switches over all of it, because the fall-through state
///     would be a promise to a stranger that their file will land here.
final class InboxSurfaceGuardTests: XCTestCase {

    // With the unused service removed, a disconnected deletion spy proves
    // nothing. Pin the architectural boundary instead; the coordinator/model
    // behavior tests still exercise task cancellation and local retention.
    func testDeviceSendCannotUseTheAccountStoredFileDeleteService() throws {
        for file in ["InboxSendCoordinator.swift", "InboxSendModel.swift"] {
            let source = try code(packageRoot.appendingPathComponent("DeviceInbox/" + file))
            for forbidden in ["AccountManagementService", "AccountClient(", "deleteStoredFile("] {
                XCTAssertFalse(source.contains(forbidden), "\(file) reintroduced \(forbidden)")
            }
        }
    }

    /// `apps/`, discovered rather than counted, and checked for existing.
    private var appsRoot: URL {
        get throws { try RepoRoot.apps() }
    }

    private var macRoot: URL { get throws { try RepoRoot.directory("apps/mac/Relayium") } }
    private var packageRoot: URL {
        get throws { try RepoRoot.directory("apps/RelayiumKit/Sources/RelayiumAppKit") }
    }

    /// A source with whole-line comments dropped — the same loader the other
    /// guards use, and for the same reason: these files explain what they
    /// deliberately do NOT do, so scanning raw text would fail on the very
    /// comments documenting the absence being checked.
    private func code(_ url: URL) throws -> String {
        try String(contentsOf: url, encoding: .utf8)
            .components(separatedBy: "\n")
            .filter { line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                return !trimmed.hasPrefix("//") && !trimmed.hasPrefix("*")
                    && !trimmed.hasPrefix("/*")
            }
            .joined(separator: "\n")
    }

    private func macSource(_ name: String) throws -> String {
        try code(try macRoot.appendingPathComponent(name))
    }

    private func packageSource(_ name: String) throws -> String {
        try code(try packageRoot.appendingPathComponent(name))
    }

    private func macSources() throws -> [(name: String, text: String)] {
        let names = try FileManager.default.subpathsOfDirectory(atPath: try macRoot.path)
            .filter { $0.hasSuffix(".swift") }.sorted()
        let macRootPath = try macRoot.path
        XCTAssertGreaterThanOrEqual(names.count, 30,
                                    "found \(names.count) sources at \(macRootPath)")
        return try names.map { ($0, try code(try macRoot.appendingPathComponent($0))) }
    }

    func testMacShortcutsOnlyProposeTransfersAndReviewChecksCurrentAccountAndFiles() throws {
        let actions = try macSource("DeviceInbox/InboxActions.swift")
        let review = try macSource("DeviceInbox/InboxReview.swift")
        let editor = try macSource("DeviceInbox/InboxPasteEditor.swift")
        let page = try macSource("DeviceInbox/DeviceConversationPage.swift")
        let menu = try macSource("MenuBarView.swift")
        let shared = try macSource("UploadPane.swift")
        for route in [actions, menu, shared] {
            XCTAssertTrue(route.contains("actions.present(.send("))
            XCTAssertFalse(route.contains("deliveries.send(") || route.contains("deliveries.sendText("))
        }
        XCTAssertTrue(actions.contains("admitFileDrop(items,"))
        XCTAssertTrue(actions.contains("revision == deliveries.focusRevision"))
        XCTAssertTrue(actions.contains("library === deliveries.library"))
        XCTAssertTrue(actions.contains(".quickLookPreview($actions.previewURL)"))
        XCTAssertFalse(actions.contains("NSWorkspace.shared.open("))
        for gate in ["request.library", "deliveries.selectedTargetID == target.id",
                     "snapshot?.stillMatches(batch)", "AccountGate.from(", "sourceDraftId: nil",
                     "deliveries.focusRevision == request.revision", "inbox.localFiles(live,"] {
            XCTAssertTrue(review.contains(gate), gate)
        }
        XCTAssertTrue(editor.contains("override func paste("))
        XCTAssertTrue(editor.contains("super.paste(sender)"))
        XCTAssertFalse(editor.contains("Timer.") || editor.contains("changeCount"))
        XCTAssertTrue(page.contains("observedEntryIDs: observed"))
        XCTAssertTrue(page.contains("observed == visibleIDs"))
        XCTAssertTrue(page.contains("phase == .active"))
    }

    private func occurrences(of needle: String, in text: String) -> Int {
        text.components(separatedBy: needle).count - 1
    }

    // MARK: - the receiver outlives every window

    func testTheReceiverIsAppScopedAndItsSessionObserverStartsBeforeAnyScene() throws {
        let app = try macSource("RelayiumApp.swift")
        XCTAssertTrue(app.contains("@StateObject private var inbox: InboxController"),
                      "the receiver belongs to the App, not to a window or a view")
        XCTAssertTrue(app.contains("private let inboxSession: InboxSessionBridge"),
                      "nothing retains the session observer, so it would be deallocated")
        guard let initRange = app.range(of: "init() {"),
              let body = app.range(of: "var body: some Scene"),
              let observe = app.range(of: "bridge.observe(account.$state") else {
            return XCTFail("RelayiumApp no longer has the shape this checks")
        }
        XCTAssertTrue(initRange.upperBound < observe.lowerBound
                      && observe.upperBound < body.lowerBound,
                      "the session subscription must be made in init, before any scene is built")
        XCTAssertEqual(occurrences(of: "InboxSessionBridge(", in: app), 1,
                       "a second bridge would be a second, competing session mapping")
        XCTAssertEqual(occurrences(of: "InboxController(runtime:", in: app), 0,
                       "the scene assembles the controller itself instead of using the factory")
        // Both surfaces render the SAME object. Two controllers would be two
        // schedulers claiming against one account. Two rather than three since
        // the settings tab left: the main window, which holds the Device Inbox
        // destination, and the menu bar, which is the only surface visible while
        // the window is closed.
        XCTAssertEqual(occurrences(of: ".environmentObject(inbox)", in: app), 2,
                       "the main window and the menu bar must share one controller")
        // The same for the login-item preference. It reaches the main window for
        // the Device Inbox destination's residency control and the settings
        // scene for the Open at Login switch. Two preferences would be two
        // answers to a question `SMAppService` has only one of.
        XCTAssertEqual(occurrences(of: ".environmentObject(loginItem)", in: app), 2,
                       "the two login-item hosts must share one preference")
    }

    func testNoViewBuildsASecondControllerOrASecondObserver() throws {
        for (name, text) in try macSources() where name != "RelayiumApp.swift" {
            XCTAssertFalse(text.contains("InboxSessionBridge("),
                           "\(name) starts a second session observer")
            XCTAssertFalse(text.contains("AppEnvironment.makeInboxController("),
                           "\(name) builds a second receiver")
            // The send half is app-scoped for the same reasons and gets the same
            // rule: a second sender would be a second durable-plan owner over one
            // staging root, and a second session observation would leave one of
            // them describing an account that has left.
            XCTAssertFalse(text.contains("AppEnvironment.makeInboxSendModel("),
                           "\(name) builds a second Device Inbox sender")
        }
    }

    /// **The Device Inbox sends as well as receives, and the sender is the same
    /// one iOS drives.**
    ///
    /// macOS shipped this capability with only its receiving half. Every gate was
    /// green about a feature that was, in practice, one-directional: nothing in
    /// the macOS product could START a device delivery, so a Mac could receive
    /// from a browser and could not send to another Mac at all. These assertions
    /// are what stop that asymmetry returning by omission — a receiver with no
    /// sender looks complete from every angle except the user's.
    func testTheDeviceInboxCanSendFromThisMacAndNotOnlyReceiveIntoIt() throws {
        let app = try macSource("RelayiumApp.swift")
        XCTAssertTrue(app.contains("AppEnvironment.makeInboxSendModel("),
                      "macOS composes no Device Inbox sender, so it can only receive")
        // App-scoped and observing the session before any view exists: a
        // delivery outlives the screen that started it, and an account leaving
        // has to cancel work no view is watching.
        XCTAssertTrue(app.contains("@StateObject private var inboxSend: InboxSendModel"),
                      "the sender is view-scoped, so a delivery dies with its screen")
        XCTAssertTrue(app.contains("delivering.observe(account.$state)"),
                      "a sign-out cannot cancel an account-owned delivery")
        // **No draft store.** That store is the authority to delete another
        // process's only copy of a file, and a macOS device send is chosen with
        // this app's own picker — so no delivery here can have come from one.
        XCTAssertTrue(app.contains("drafts: nil, root: UITestMode.pendingUploadRoot()"),
                      "the macOS sender can retire a shared draft it never received")
        XCTAssertFalse(try macSource("DeviceInbox/DeviceConversationPage.swift")
            .contains("sourceDraftId: selection"),
                       "a macOS device send claims a draft it did not come from")
        XCTAssertTrue(try macSource("DeviceInbox/DeviceConversationPage.swift")
            .contains("sourceDraftId: nil"),
                      "a macOS device send must report the draft it came from: none")
        // Rendered by the Device Inbox surface, in the one branch where the
        // account is usable — `.statusOnly` exists because the identifier was
        // refused, and staging a plan under it would fail.
        let surface = try macSource("DeviceInbox/DeviceInboxSurface.swift")
        XCTAssertEqual(occurrences(of: "DeviceSendSection(", in: surface), 1,
                       "the device list is rendered zero or twice")
        XCTAssertEqual(occurrences(of: "DeviceConversationPage(", in: surface), 1,
                       "the device's own page is rendered zero or twice")
        let surfaceBranch = try XCTUnwrap(
            surface.components(separatedBy: "case .surface:").dropFirst().first)
        let branch = try XCTUnwrap(surfaceBranch.components(separatedBy: "case .statusOnly:").first)
        XCTAssertTrue(branch.contains("DeviceSendSection("),
                      "the send half is rendered outside the usable-account branch")
        XCTAssertTrue(branch.contains("DeviceConversationPage("),
                      "the composer is rendered outside the usable-account branch")
        // Every decision belongs to the model, so `swift test` can drive it.
        // A view that re-derived any of these is a view no test reaches.
        let list = try macSource("DeviceInbox/DeviceSendSection.swift")
        let detail = try macSource("DeviceInbox/DeviceConversationPage.swift")
        let action = try macSource("DeviceInbox/DeliveryActionButton.swift")
        for owned in ["deliveries.candidates", "deliveries.selectTarget(",
                      "deliveries.refreshTargets(", "InboxSendActions.offered(for: item)"] {
            XCTAssertTrue(list.contains(owned),
                          "the device list re-derives what InboxSendModel owns: \(owned)")
        }
        for owned in ["deliveries.send(", "deliveries.sendText(",
                      "deliveries.composition(for: peerID)", "InboxSendActions.cancel(for: item)",
                      "InboxSendActions.offered(for: item)",
                      "InboxSendActions.current(in: deliveries.items,"] {
            XCTAssertTrue(detail.contains(owned),
                          "the device page re-derives what InboxSendModel owns: \(owned)")
        }
        // And the history half belongs to the controller for the same reason:
        // a page that sorted, grouped or filtered the timeline itself would be
        // a second ordering rule no `swift test` reaches.
        for owned in ["inbox.conversations.first", "inbox.deleteTimelineEntry(",
                      "requestDeletion(conversation)", "inbox.markConversationRead(",
                      "InboxTimelinePresentation.direction("] {
            XCTAssertTrue(detail.contains(owned),
                          "the device page re-derives what InboxController owns: \(owned)")
        }
        XCTAssertFalse(detail.contains(".sorted"),
                       "the device page re-sorts the timeline the store already ordered")
        for owned in ["deliveries.act(", "InboxSendActions.warnsDeliveryMayStillArrive("] {
            XCTAssertTrue(action.contains(owned),
                          "the delivery control re-derives what InboxSendModel owns: \(owned)")
        }
        // The credential is read at the moment of use and stored nowhere. One
        // read per function that spends it, and no send surface holds one.
        XCTAssertEqual(occurrences(of: "session.bearerToken", in: list), 1,
                       "the device list names the credential outside its one refresh site")
        XCTAssertEqual(occurrences(of: "session.bearerToken", in: detail), 2,
                       "the device page names the credential outside its refresh and "
                       + "its one spend site")
        XCTAssertEqual(occurrences(of: "session.bearerToken", in: action), 1,
                       "the delivery control names the credential outside its one spend site")
        for source in [list, detail, action] {
            XCTAssertFalse(source.contains("@State private var token"),
                           "a Device Inbox send surface stores a credential")
            // And they obey the receive surface's own bans: no received
            // identity, no launching, no unpacking.
            for banned in ["receipt.urls", "url.path", "lastPathComponent", "receipt.taskID",
                           "NSWorkspace.shared.open(", "Process(",
                           "activateFileViewerSelecting"] {
                XCTAssertFalse(source.contains(banned),
                               "a Device Inbox send surface can reach \(banned)")
            }
        }
    }

    // MARK: - one device at a time

    /// **The content controls belong to one device's screen, and the landing
    /// page has none of them.**
    ///
    /// The owner's report was that the send controls were dumped into the main
    /// page, and they were: a file picker, a device list and a Send button
    /// rendered as siblings of the folder grant and the receive policy, so the
    /// screen offered *Choose Files or Folders…* a short scroll above *Choose
    /// Folder* with nothing saying that the first was about sending and the
    /// second about receiving. A user could stage files with no device chosen
    /// and no statement anywhere that one was required.
    ///
    /// These assertions are the shape of the repair, and each is an ABSENCE that
    /// no runtime observes: a picker back on the landing page, a composer that
    /// reads a device id it kept for itself, or a send screen that cannot be
    /// left would all look correct in a screenshot.
    func testEverySendControlBelongsToTheChosenDevicesOwnScreen() throws {
        let surfaceSource = try macSource("DeviceInbox/DeviceInboxSurface.swift")
        let list = try macSource("DeviceInbox/DeviceSendSection.swift")
        let detail = try macSource("DeviceInbox/DeviceConversationPage.swift")

        // Nothing that composes a delivery is on the page that lists devices.
        for control in ["TextEditor(", "chooseFilesOrFolders(", "chooseFolders(",
                        "SelectionStore()", "deliveries.send(", "deliveries.sendText(",
                        "\"inbox-send-start\"", "\"inbox-send-message\""] {
            XCTAssertFalse(list.contains(control),
                           "the device list renders \(control), which belongs to one device")
        }
        // A row opens a device rather than sending to it. The verb matters: a
        // row whose button said Send would promise that pressing it sends
        // something, and nothing has been chosen yet at that point.
        XCTAssertTrue(list.contains("L10n.t(.sendContentAction)"),
                      "the device row does not offer the Send Content action")
        XCTAssertTrue(list.contains("deliveries.selectTarget(candidate.id)"),
                      "the device row opens something other than the model's selection")

        // The three actions the owner asked for, each stating its own kind, and
        // no fourth path to a delivery. Both file pickers exist and they are
        // configured differently — a control offering both cannot mean *a
        // folder*, which is the whole reason there are two.
        for control in ["filesSection\n                Divider()\n                messageSection(target)",
                        ".buttonStyle(ConversationPickerStyle())", "maxWidth: .infinity, minHeight: 46",
                        "composition.validateFilesForSending()", "composition.committedFiles(revision: revision)",
                        "composition.committedText(edit: edit)",
                        "chooseFilesOrFolders(into: selection)", "chooseFolders(into: selection)",
                        "deliveries.sendText(draft, token: token)",
                        "\"inbox-send-choose-files\"", "\"inbox-send-choose-folder\"",
                        "\"inbox-send-message\"", "\"inbox-send-start\""] {
            XCTAssertTrue(detail.contains(control),
                          "the send screen is missing \(control)")
        }
        // **No mode picker anywhere in it.** `MacSurfaceGuardTests` bans the
        // segmented one app-wide; this says the same thing about this screen in
        // the terms of its own defect — a control whose only effect is to hide
        // the other half of what you came here to do.
        XCTAssertFalse(detail.contains("pickerStyle("),
                       "the device page asks which kind before letting the user act")
        let folderPicker = try macSource("FileDropZone.swift")
        XCTAssertTrue(folderPicker.contains("panel.canChooseFiles = false"),
                      "the folder picker would accept a file and call it a folder")
        XCTAssertTrue(folderPicker.contains("func chooseFolders(into store: SelectionStore)"),
                      "there is no folder-only picker for the send screen to call")
        // **M-1: and a Finder drag, which is a third way to say the same
        // thing.** It reaches the SAME `selection` both pickers write to, so it
        // inherits the expansion, the `MAX_FILES` bound, the symlink refusal and
        // the de-duplication rather than getting a second answer to any of them.
        XCTAssertTrue(detail.contains(".acceptsFileDrop(into: selection,"),
                      "the device page does not accept a Finder drag")
        XCTAssertEqual(occurrences(of: ".acceptsFileDrop(", in: detail), 1,
                       "two drop targets on one page is two selections")
        XCTAssertFalse(detail.contains(".onDrop("),
                       "the device page grew its own drop handling beside the adapter")
        // **A drag stages; it never sends and it never picks the device.** The
        // one send on this page is still behind `inbox-send-start`, and it is
        // still the only place `deliveries.send` is called.
        XCTAssertEqual(occurrences(of: "deliveries.send(files:", in: detail), 1,
                       "the device page sends a file batch from more than one place")
        XCTAssertTrue(detail.contains("Button(L10n.t(.inboxSendFilesNow)) { sendFiles() }"),
                      "a dragged batch has no explicit Send")
        XCTAssertFalse(detail.contains("selectTarget(") ,
                       "the device page chooses its own target rather than reading the model's")
        // **The stale target is the busy gate.** `target` is nil the moment the
        // model's selection stops naming this page's peer — revoked, receiving
        // switched off, removed from the account — and it is re-read on the far
        // side of the item load, because a revocation can land while the drag's
        // providers are still resolving.
        XCTAssertTrue(detail.contains("isBusy: { target == nil }"),
                      "a drag can stage for a device that is no longer a legal target")
        // The affordance is a sentence rather than a dashed box, because this is
        // a grouped Form and a rectangle inside a row reads as a control. It
        // states both halves: drag, then press Send.
        XCTAssertTrue(detail.contains("Text(L10n.t(.dropSendHint))")
                      && detail.contains("\"inbox-send-drop-hint\""),
                      "nothing on the device page says a drag is accepted")
        XCTAssertFalse(detail.contains("FileDropZone("),
                       "a dashed drop rectangle was put inside a grouped form row")
        // A refusal is NAMED, and named apart from the expansion's own error:
        // "nothing was staged" and "what you staged cannot be sent" have
        // different remedies.
        XCTAssertTrue(detail.contains("\"inbox-send-drop-error\"")
                      && detail.contains("\"inbox-send-selection-error\""),
                      "a refused drag and a refused expansion share one message")
        // And both pickers survive: a drag is not keyboard-reachable, so
        // replacing the buttons with it would take the capability away.
        for picker in ["chooseFilesOrFolders(into: selection)", "chooseFolders(into: selection)"] {
            XCTAssertTrue(detail.contains(picker), "the device page lost \(picker)")
        }
        // The message is sent EXACTLY as typed. A trim, a normalization or a
        // re-encode here would send bytes the user did not write and a length
        // the counter beside the field did not report.
        for mangling in ["draft.trimmingCharacters", "draft.replacingOccurrences",
                         "draft.precomposedString"] {
            XCTAssertFalse(detail.contains(mangling),
                           "the composer alters the message before sending it")
        }
        // Bounded in BYTES, through the shared type, so one emoji cannot pass a
        // check the seal then refuses.
        XCTAssertTrue(detail.contains("InboxTextDraft(draft)"),
                      "the composer measures the message some other way than the protocol does")
        XCTAssertFalse(detail.contains("draft.count"),
                       "the composer bounds the message in characters rather than bytes")
        // Text is gated on the capability and NOTHING else. The receive folder
        // in particular: a message is never written there.
        XCTAssertTrue(detail.contains("!draftSize.isSendable || !target.canReceiveText"),
                      "the message button is enabled or disabled on some other condition")
        XCTAssertTrue(detail.contains("InboxSendPresentation.textRefusal(for: target)"),
                      "a device that cannot present text is refused without saying why")
        for folderState in ["inbox.folder", "folderMissing", "receiveDirReady"] {
            XCTAssertFalse(detail.contains(folderState),
                           "the send screen consults the RECEIVE folder (\(folderState))")
        }
        // File and folder sending stay available on a device with no text
        // capability. The file Send requires a nonempty, reviewed batch
        // and never depends on the message's capability,
        // its bounds or the receiver's folder.
        XCTAssertTrue(detail.contains(".disabled(selection.files.isEmpty || composition.needsReselection)"),
                      "the file Send must require a nonempty, reviewed batch")

        // The way out exists, and leaving clears the MODEL's selection rather
        // than a flag of the page's own. The page asks its host to leave; the
        // host is the one place that owns both halves of "which device am I on".
        XCTAssertTrue(detail.contains("onBack()"), "the device page cannot be left")
        XCTAssertTrue(detail.contains("\"inbox-send-back\""),
                      "the way back carries no accessibility identifier")
        XCTAssertTrue(surfaceSource.contains("deliveries.focusPeer(nil)"),
                      "leaving a device page leaves the model still pointed at it")
        // **The composer is bound to the peer this page is about.** Without this
        // the page could render a history for one device over a composer aimed
        // at another — the exact drift two separate screens used to allow.
        XCTAssertTrue(detail.contains("candidate.id == peerID"),
                      "the composer is not bound to this page's own peer")
        // And a peer that cannot be sent to gets a sentence, never a dead control.
        XCTAssertTrue(detail.contains(".inboxComposeUnavailable"),
                      "a legacy or removed peer is offered a composer that cannot work")
        XCTAssertFalse(detail.contains(".disabled(target == nil"),
                       "a peer that cannot be sent to is offered a disabled composer")
        for state in try macSources() {
            XCTAssertFalse(state.text.contains("@State private var selectedDevice"),
                           "\(state.name) keeps its own copy of the chosen device")
            XCTAssertFalse(state.text.contains("@State private var openDevice"),
                           "\(state.name) keeps its own copy of the chosen device")
        }
        // A cancel is offered while a send is running, it is the model's answer
        // to which one, and it is drawn as the screen's primary control.
        XCTAssertTrue(detail.contains("isProminent: true"),
                      "the cancel on a running send is one bordered button among four")
        XCTAssertTrue(detail.contains(".filter { $0 != cancel }"),
                      "the cancel is offered twice on the same send")
    }

    // MARK: - one surface, two entries

    /// **One host renders the shared surface, and it is the destination.**
    ///
    /// The Device Inbox was, for a whole delivery, reachable only through ⌘, —
    /// every gate green about a capability that was in practice absent, because
    /// nothing in the main window named it. The repair was a first-class
    /// destination beside the settings tab, with `DeviceInboxSurface` shared so
    /// the two could not drift.
    ///
    /// The settings tab has now gone, and the drift risk goes with it: one
    /// capability with two complete screens reached by two different verbs is
    /// what the owner asked to be rid of. What must NOT change is the surface —
    /// the destination stays thin, deciding only where its account actions go,
    /// and every consequential control stays in the one file it renders.
    func testTheDeviceInboxDestinationIsTheOneHostOfTheSharedSurface() throws {
        let host = "Destinations/DeviceInboxDestination.swift"
        let source = try macSource(host)
        XCTAssertTrue(source.contains("DeviceInboxSurface"),
                      "\(host) does not render the shared Device Inbox surface")
        // Every consequential control, by name. A host that grew one of these is
        // a host that has started reimplementing the surface.
        for control in ["NSOpenPanel", "inbox.setPolicy", "inbox.chooseFolder",
                        "inbox.removeFolder", "inbox.reveal", "inbox.pause",
                        "inbox.respond", "InboxStatusPresentation",
                        "inbox.openNotificationSettings"] {
            XCTAssertFalse(source.contains(control),
                           "\(host) renders \(control) itself instead of sharing it")
        }
        // And exactly one host. A second would be a second place to keep in step
        // — which is how this capability ended up with a settings screen nobody
        // could find and a destination nobody had built.
        let hosts = try macSources().filter { $0.text.contains("DeviceInboxSurface {") }
            .map(\.name).sorted()
        XCTAssertEqual(hosts, ["Destinations/DeviceInboxDestination.swift"],
                       "the shared Device Inbox surface has grown another host")
    }

    /// Signed out, the surface offers ACTIONS rather than two sentences.
    ///
    /// The requirement it enforces is the one the row's visibility exists for: a
    /// destination that is listed before you have an account has to be able to
    /// get you one, in the app. The reuse of `CapabilityGateView` is the load-
    /// bearing half — it answers all five reasons an account is unavailable with
    /// the one action that resolves each, where a hand-rolled pair of buttons
    /// would tell a user whose address is merely unverified to sign in again.
    func testTheSignedOutSurfaceCarriesExecutableAccountActions() throws {
        let surface = try macSource("DeviceInbox/DeviceInboxSurface.swift")
        XCTAssertTrue(surface.contains("CapabilityGateView(gate: gate,"),
                      "the signed-out Device Inbox states a problem and offers no way out")
        XCTAssertTrue(surface.contains("onAccount: onAccount"),
                      "the gate's actions are not wired to the host's account route")
        XCTAssertTrue(surface.contains("let onAccount: (AuthMode) -> Void"),
                      "the surface decides where the account actions go, so the two hosts "
                      + "cannot answer that differently for the same button")
        XCTAssertFalse(surface.contains("NSWorkspace"),
                       "the signed-out Device Inbox opens a website for account work")
        // The host routes to the native form, on the half the button promised.
        // A `select(.account)` alone lands "Create an account" on a sign-in form.
        //
        // It needs no `openWindow`: this host only exists inside the main
        // window, so the Account destination it selects is one row away. The
        // settings tab that DID need to open a window is gone.
        let destination = try macSource("Destinations/DeviceInboxDestination.swift")
        XCTAssertTrue(destination.contains("navigation.selectAccount(intent: intent)"),
                      "the destination's account actions do not carry the requested half")
        XCTAssertFalse(destination.contains("openWindow(id: \"main\")"),
                       "a destination inside the main window asks for it to be opened")
    }

    /// **A dead control is not offered.**
    ///
    /// `retryNow`, `resume` and `pause` all return immediately when the
    /// controller holds no generation, which is a state a `ready` session can
    /// genuinely be in — an account id this build refuses fails closed with the
    /// session beside it perfectly healthy. This app has already shipped one
    /// recovery button whose action was a `break`; the answer is to render it
    /// only where it can work.
    func testTheStatusOnlyBranchOffersNoControlTheControllerWouldRefuse() throws {
        let surface = try macSource("DeviceInbox/DeviceInboxSurface.swift")
        XCTAssertTrue(surface.contains("private func statusSection(offersControls: Bool)"),
                      "the status section can no longer withhold its controls")
        XCTAssertTrue(surface.contains("statusSection(offersControls: false)"),
                      "the branch with no generation renders the full control set")
        for guarded in ["if offersControls,\n               let recovery",
                        "if offersControls, canPause",
                        "if offersControls { InboxCheckControl(inbox: inbox) }"] {
            XCTAssertTrue(surface.contains(guarded),
                          "a control that needs a generation is rendered unguarded")
        }
        XCTAssertTrue(surface.contains("if inbox.canCheckNow {"),
                      "the shared check control bypasses the controller's generation gate")
        XCTAssertTrue(surface.contains(".accessibilityIdentifier(\"inbox-open-account\")"),
                      "an account the receiver refused is a dead end with no route out")
    }

    // MARK: - the two consents stay separate

    /// Choosing a folder must not enable receiving, and the policy control must
    /// go through the setter that refuses a non-`off` answer without a folder.
    func testTheFolderAndThePolicyAreTwoControlsThroughTwoSetters() throws {
        let pane = try macSource("DeviceInbox/DeviceInboxSurface.swift")
        XCTAssertTrue(pane.contains("inbox.chooseFolder(url)"))
        XCTAssertTrue(pane.contains("set: { inbox.setPolicy($0) }"),
                      "the picker bypasses the setter that refuses a policy without a folder")
        XCTAssertFalse(pane.contains("setAutomaticReceive"),
                       "the pane writes the receive consent behind the controller's back")
        XCTAssertFalse(pane.contains("setReceivePolicy"),
                       "the pane writes the policy straight to the store")
        // Choosing a folder in the same action as enabling would be the single
        // control PRD §8 forbids.
        guard let choose = pane.range(of: "private func chooseFolder() {") else {
            return XCTFail("the pane no longer owns one folder-picking action")
        }
        let action = pane[choose.upperBound...].components(separatedBy: "\n    }").first ?? ""
        XCTAssertFalse(action.contains("setPolicy"),
                       "picking a folder also turns receiving on")
    }

    // MARK: - nothing falls through to ready

    /// Every renderer of the state switches over the closed enum with no
    /// `default:`. A `default:` here would render some future state as whatever
    /// arm it landed in — and the arm that matters is `ready`.
    func testNoStateRendererCanFallThrough() throws {
        for name in ["DeviceInbox/DeviceInboxSurface.swift", "MenuBarView.swift"] {
            let source = try macSource(name)
            for marker in ["switch inbox.state {"] where source.contains(marker) {
                let switches = source.components(separatedBy: marker).dropFirst()
                for block in switches {
                    let body = String(block.prefix(1_200))
                    XCTAssertFalse(body.contains("default:"),
                                   "\(name) renders the inbox state with a fall-through")
                }
            }
        }
        let copy = try packageSource("Localization/InboxCopy.swift")
        XCTAssertTrue(copy.contains("switch state {"))
        guard let statusSwitch = copy.range(of: "switch state {") else {
            return XCTFail("the status presentation no longer switches over the state")
        }
        let body = String(copy[statusSwitch.lowerBound...].prefix(2_000))
        XCTAssertFalse(body.contains("default:"),
                       "the shared status copy has a fall-through arm")
    }

    /// Both surfaces render the SAME presentation. Two switch statements over one
    /// state enum is two places for a case to go missing, and the menu bar is the
    /// one that is visible when nothing else is.
    func testTheMenuBarAndSettingsRenderOneSharedPresentation() throws {
        for name in ["DeviceInbox/DeviceInboxSurface.swift", "MenuBarView.swift"] {
            XCTAssertTrue(try macSource(name).contains("InboxStatusPresentation.text(for: inbox.state)"),
                          "\(name) writes its own status copy")
        }
    }

    // MARK: - the menu bar's route into the product

    /// **The menu-bar item opens the Device Inbox, not the settings window.**
    ///
    /// Two defects retired at once, and the second is why this is a guard rather
    /// than a preference. The item used to promise Settings because Settings was
    /// the only full surface the feature had; and the way it got there was an
    /// undocumented selector dispatched through the responder chain, which on
    /// macOS 26.6 nothing in this app answers — with every window closed it
    /// produced no window at all while the menu closed looking like it had acted.
    ///
    /// `openWindow(id:)` addresses the unique `Window` scene directly, needs no
    /// responder chain and is available on the 13.0 deployment target, so the
    /// availability split and the private selector are both gone. The selection
    /// must be written BEFORE the window is asked for, or the window renders
    /// wherever the user last was and then moves under them.
    func testTheMenuBarOpensTheDeviceInboxDestinationRatherThanSettings() throws {
        let menu = try macSource("MenuBarView.swift")
        XCTAssertTrue(menu.contains("Button(L10n.t(.inboxOpenDeviceInbox))"),
                      "the menu bar's Device Inbox item is gone or renamed")
        XCTAssertTrue(menu.contains("navigation.select(.deviceInbox)"),
                      "the menu-bar item opens a window without choosing the destination")
        guard let select = menu.range(of: "navigation.select(.deviceInbox)"),
              let open = menu.range(of: "openWindow(id: \"main\")") else {
            return XCTFail("the menu bar no longer has the shape this checks")
        }
        XCTAssertTrue(select.upperBound < open.lowerBound,
                      "the window is opened before the destination is selected")
        // The two ways this used to reach ⌘,. Both are now dead ends for this
        // item — the private one never worked on a current macOS, and the
        // supported one raised the deployment floor for no product gain.
        for retired in ["showPreferencesWindow", "showSettingsWindow",
                        "openSettings", "OpenInboxSettingsButton"] {
            XCTAssertFalse(menu.contains(retired),
                           "the menu bar still routes the Device Inbox through \(retired)")
        }
        // Nothing anywhere reaches for the private selector again.
        for (name, text) in try macSources() {
            XCTAssertFalse(text.contains("showPreferencesWindow")
                           || text.contains("showSettingsWindow"),
                           "\(name) dispatches an undocumented settings selector")
        }
        // And ⌘, no longer carries the surface at all. The destination replaced
        // it rather than joining it: two complete screens for one capability,
        // reached by two different verbs, is what the owner asked to be rid of.
        // What the menu bar still owes is the route INTO the destination, which
        // is asserted above.
        XCTAssertFalse(try macSource("Settings/SettingsView.swift")
            .contains("DeviceInboxSettingsView()"),
                      "the settings tab is back beside the destination")
    }

    // MARK: - what is never rendered

    /// No Device Inbox surface may render a received file name, a destination
    /// path, or an identifier. `InboxReceipt` carries the URLs because Reveal
    /// cannot work without them; nothing may draw them.
    func testNoInboxSurfaceRendersANameAPathOrAnIdentifier() throws {
        let surfaces = ["DeviceInbox/DeviceInboxSurface.swift", "MenuBarView.swift",
                        "InboxNotifier.swift",
                        // The host too. It is thin today, and this is the ban a
                        // host would be most tempted to break first — a "you
                        // received X" heading above the shared form.
                        "Destinations/DeviceInboxDestination.swift"]
        for name in surfaces {
            let source = try macSource(name)
            var banned = ["receipt.urls", "url.path", "lastPathComponent", "receipt.taskID",
                          "asking.first", "bearerToken"]
            // The shared surface is the one file that may NAME the credential,
            // and only in the one expression every account-backed surface in this
            // app uses to ask "may this run" — `AccountGate.from` takes the token
            // because "ready with no bearer" is a real state it has to tell apart.
            // It is not stored, not published and not rendered, and the exemption
            // is bounded to a single occurrence below so a second mention of it in
            // this file fails here.
            if name == "DeviceInbox/DeviceInboxSurface.swift" {
                banned.removeAll { $0 == "bearerToken" }
                XCTAssertEqual(occurrences(of: "bearerToken", in: source), 1,
                               "the shared Device Inbox surface names the credential more "
                               + "than once; the exemption covers the gate expression only")
                XCTAssertTrue(source.contains(
                    "AccountGate.from(session.state, bearer: session.bearerToken)"),
                              "the credential is named outside the gate expression")
                XCTAssertFalse(source.contains("Text(session"),
                               "the surface renders a value straight off the session")
            }
            for banned in banned {
                XCTAssertFalse(source.contains(banned), "\(name) can render \(banned)")
            }
        }
    }

    /// Reveal is one call site, it is fed by the controller, and the controller
    /// is what refuses anything that is not a known completed receipt.
    func testFinderRevealHasExactlyOneCallSiteAndItGoesThroughTheController() throws {
        let all = try macSources()
        XCTAssertFalse(all.contains { $0.text.contains("activateFileViewerSelecting") })
        let sites = all.filter { $0.text.contains("workspace.open(folders,") }.map(\.name)
        XCTAssertEqual(sites, ["ReceivedResultView.swift"])
        let seam = try macSource("ReceivedResultView.swift")
        for check in ["values.isDirectory == true", "values.isPackage == false",
                      "values.isSymbolicLink == false", "com.apple.finder",
                      "FinderFolders.reveal(payload.revealURLs)"] {
            XCTAssertTrue(seam.contains(check), check)
        }
        let app = try macSource("RelayiumApp.swift")
        XCTAssertTrue(app.contains("FinderFolders.reveal(urls)"))
        XCTAssertTrue(app.contains("FinderFolders.open(folders)"))
        XCTAssertTrue(try macSource("MenuBarView.swift").contains("inbox.reveal(latest)"))
        let controller = try packageSource("DeviceInbox/InboxController.swift")
        XCTAssertTrue(controller.contains("guard let known = results.first(where:"),
                      "Reveal no longer checks the path against this generation's own results")

        // **The Recently received list has ONE Finder action and it is the
        // section's, not a row's.**
        //
        // Every row used to carry an identical *Show in Finder* that opened the
        // same folder, beside rows that named nothing — a column of identical
        // controls answering a question the rows should have answered
        // themselves. The rows name their files now and hold no control at all.
        let surface = try macSource("DeviceInbox/DeviceInboxSurface.swift")
        XCTAssertFalse(surface.contains("inbox.reveal(receipt)"),
                       "the results list grew a per-row Finder button again")
        XCTAssertFalse(surface.contains("\"inbox-reveal\""),
                       "a per-row Finder control is back in the results list")
        XCTAssertEqual(occurrences(of: "inbox.revealReceiveFolder()", in: surface), 1,
                       "the Recently received section has zero or several Finder actions")
        XCTAssertEqual(occurrences(of: "\"inbox-reveal-folder\"", in: surface), 1,
                       "the section-level Finder action is unnamed or named twice")
        // It reveals the FOLDER, through the same audited seam, and the folder
        // is the user's own grant rather than anything derived from a delivery —
        // which is why it needs no results-list membership check and must not
        // grow one that would reach a received path.
        XCTAssertTrue(controller.contains("public func revealReceiveFolder()")
                      && controller.contains("guard let url = folder.url else { return }")
                      && controller.contains("runtime.reveal([url])"),
                      "the section Finder action does not go through the controller's seam")
    }

    /// **A receipt row names what actually arrived.**
    ///
    /// It rendered a count — three deliveries produced three rows reading
    /// "1 file saved", which is a list carrying no information about itself and
    /// left Finder as the only way to learn what had been received. The count
    /// rule is the NOTIFICATION's, where macOS draws the text on a locked screen
    /// unasked, and that one is unchanged and separately asserted below.
    func testAReceiptRowNamesItsFilesAndTheNotificationStillDoesNot() throws {
        let copy = try packageSource("Localization/InboxCopy.swift")
        XCTAssertTrue(copy.contains("let all = receipt.urls.map(\\.lastPathComponent)"),
                      "the receipt summary stopped naming the files that arrived")
        // The overflow is COUNTED rather than dropped: a row that silently
        // truncated would under-report what landed on the disk.
        XCTAssertTrue(copy.contains("L10n.t(.inboxMoreFiles,"),
                      "a long delivery's unnamed files are dropped rather than counted")
        // And the banner is still a count with no name anywhere near it. This is
        // the assertion that stops the two drifting into one another.
        let notifier = try macSource("InboxNotifier.swift")
        for banned in ["lastPathComponent", "receipt.urls", "InboxReceiptPresentation.summary"] {
            XCTAssertFalse(notifier.contains(banned),
                           "the Device Inbox notification can name a received file via \(banned)")
        }
    }

    /// **The message banner is a kind, never a message.**
    ///
    /// `savedMessage` reached the notifier with no payload to render, which is
    /// the property that makes this safe — but "no payload" only holds while the
    /// notifier stays unable to fetch one. It has the receipt's own vocabulary
    /// banned above; a message is held somewhere else entirely, in
    /// `InboxMessageStore`, and reaching it would take nothing more than an
    /// `@EnvironmentObject` and one property access.
    ///
    /// So: the case is named explicitly, the switch cannot fall through into it,
    /// and the file names no route to the store at all. All three are ABSENCES
    /// with no runtime to observe — a banner that had grown a preview would look
    /// entirely correct in every screenshot except a locked one.
    func testTheMessageBannerNamesItsCaseAndCanReachNoMessageText() throws {
        let notifier = try macSource("InboxNotifier.swift")
        XCTAssertTrue(notifier.contains("case .savedMessage:"),
                      "the notifier folds a message into another case's arm, so the two "
                      + "cannot be told apart or given separate notification identities")
        // A `default:` would silently absorb whatever case is added next — and
        // the case most likely to be added next is one that carries content.
        guard let start = notifier.range(of: "switch notification {") else {
            return XCTFail("the notifier no longer switches over the notification")
        }
        let block = String(notifier[start.lowerBound...].prefix(1_200))
        XCTAssertFalse(block.contains("default:"),
                       "the notifier switches over the notification with a fall-through")
        // Every name that leads to a stored message, the store that holds them,
        // and the presentation layer that renders one. None of them belongs in a
        // file whose output macOS draws on a locked screen.
        for banned in ["InboxMessageStore", "InboxMessage", "InboxMessagePresentation",
                       "message.text", "inbox.messages", ".messages"] {
            XCTAssertFalse(notifier.contains(banned),
                           "the Device Inbox notification can reach a received message "
                           + "via \(banned)")
        }
    }

    /// **The banner copy has no substitution site, so there is nothing to fill.**
    ///
    /// The runtime half is in `InboxNotificationTests`, which checks the shipped
    /// catalog entries for a `%@`. This is the other side of the same claim and
    /// the one a catalog check cannot make: even with a template that has no
    /// slot, `"\(something)"` in a renderer would put a value on the banner
    /// without any catalog changing. `InboxNotificationPresentation` returns
    /// lookups and delegations only, and this is what keeps it that way.
    func testTheNotificationCopyInterpolatesNothingIntoABanner() throws {
        let copy = try packageSource("Localization/InboxCopy.swift")
        guard let start = copy.range(of: "public enum InboxNotificationPresentation {") else {
            return XCTFail("the notification presentation is gone or renamed")
        }
        let presentation = String(copy[start.upperBound...])
        // Both halves handle the message, by name, in a closed switch.
        XCTAssertEqual(occurrences(of: "case .savedMessage:", in: presentation), 2,
                       "the title and the body do not each name the message case")
        XCTAssertFalse(presentation.contains("default:"),
                       "the banner copy has a fall-through arm")
        // The one construct through which a runtime value could reach a returned
        // string. Its absence is the whole assertion.
        XCTAssertFalse(presentation.contains("\\("),
                       "the banner copy interpolates a value into a notification string")
        // And it reaches for no message and builds no summary of one.
        // `InboxMessagePresentation` is the renderer for the pane somebody opened
        // their own Mac to read; `prefix`/`truncat` are how a preview gets built
        // out of a body that a future refactor handed in. The file's plural
        // renderer is deliberately NOT banned here — the `saved` arm's file count
        // is the one number this type may say.
        for banned in ["InboxMessagePresentation", "InboxMessage", "prefix(", "truncat"] {
            XCTAssertFalse(presentation.contains(banned),
                           "the banner copy can build a message preview via \(banned)")
        }
        // The message body is its OWN string rather than the title reused, and it
        // is the argument-free key. A body that fell back to `inboxSavedMessage`
        // would restore the sentence-twice banner this replaced.
        XCTAssertTrue(presentation.contains("L10n.t(.inboxNotifyBodyMessage, language: language)"),
                      "the message banner's body is not the dedicated route sentence")
    }

    // MARK: - the message surface, and the claim that rests on it

    /// **A received message is rendered as a message, with an action that puts
    /// exactly it on the clipboard.**
    ///
    /// This is the surface `inbox.text.v1` is a claim about, and the reason it
    /// is a guard rather than a preference is what the pane looked like without
    /// it. A message was decoded, committed whole to a protected store and
    /// deliberately kept out of the receive folder — every model-layer test
    /// green — and the user had no way to read one. The status line said
    /// *Message received*, the Recently received row said *Message received*,
    /// the banner said *Message received*, and the message sat on the disk with
    /// nothing in the product that would open it.
    ///
    /// So the assertions are about the three things a reader needs and a
    /// refactor could quietly drop: the body is rendered, the time is rendered,
    /// and Copy writes the body itself rather than a summary of it.
    func testTheDeviceInboxRendersReceivedMessagesWithAWorkingCopyAction() throws {
        let surface = try macSource("DeviceInbox/DeviceInboxSurface.swift")
        let page = try macSource("DeviceInbox/DeviceConversationPage.swift")
        XCTAssertTrue(page.contains("private var timelineSection: some View"),
                      "the Device Inbox has no per-device history")
        // In the usable-account branch, inside the authenticated sender
        // conversations. Outside it, history would render for an account the
        // receiver refused — one that cannot have received anything.
        let afterSurface = try XCTUnwrap(
            surface.components(separatedBy: "case .surface:").dropFirst().first)
        let branch = try XCTUnwrap(afterSurface.components(separatedBy: "case .statusOnly:").first)
        XCTAssertTrue(branch.contains("conversationsSection"),
                      "the conversation history is rendered outside the usable-account branch")

        // Long bodies render a compact prefix and can show the original text.
        XCTAssertTrue(page.contains("InboxMessagePresentation.collapsedPreview(message.text)")
                      && page.contains("if let preview, !expanded")
                      && page.contains("Text(verbatim: preview)")
                      && page.contains("Text(InboxMessagePresentation.linkedText(message.text))")
                      && page.contains(".textSelection(.enabled)"),
                      "the message rows no longer render their preview and original body")
        XCTAssertTrue(page.contains("InboxTimelinePresentation.at(entry)"),
                      "a conversation row no longer says when it happened")
        XCTAssertTrue(page.contains("inbox.message(for: entry)")
                      && page.contains("inbox.sentMessage(for: entry)"),
                      "conversation history no longer resolves a protected message reference")
        // **The two namespaces are read by direction and never interchangeably.**
        // Central mints task ids and this Mac mints job ids; a row that resolved
        // its body through the other reader could show the user a message they
        // were SENT in the place of one they wrote, whenever the two collided.
        XCTAssertTrue(page.contains("entry.direction == .received ? inbox.message(for: entry)"),
                      "a row resolves its body through whichever store answers first")

        // Copy: an explicit control, named for assistive technology, writing the
        // EXACT characters that were received.
        XCTAssertTrue(page.contains("copyReceivedMessage(message.text)"),
                      "the Copy action does not copy the message itself")
        XCTAssertTrue(surface.contains("NSPasteboard.general.clearContents()")
                      && surface.contains("NSPasteboard.general.setString(text, forType: .string)"),
                      "the Copy action does not reach the pasteboard")
        XCTAssertEqual(try macSources().filter {
            $0.name.hasPrefix("DeviceInbox/")
                && $0.text.contains("NSPasteboard.general.setString(")
        }.map(\.name), ["DeviceInbox/DeviceInboxSurface.swift"],
                       "a second Device Inbox clipboard helper can disagree about what "
                       + "Copy writes")
        XCTAssertTrue(page.contains(
            ".accessibilityLabel(InboxMessagePresentation.copyActionLabel("),
                      "a column of identical Copy buttons with no accessible names")

        // The row id is COMPARED, to keep the Copied confirmation on the row it
        // belongs to. It is never drawn — the surface-wide ban on rendering an
        // identifier holds here too.
        for rendered in ["Text(message.id", "Text(verbatim: message.id", "Text(entry.id",
                         "Text(peerID", "Text(entry.jobID", "Text(entry.taskID"] {
            XCTAssertFalse(page.contains(rendered),
                           "a conversation row renders an identifier: \(rendered)")
        }
    }

    /// **One page per device: the history and the composer, with no jump between
    /// them.**
    ///
    /// There were two screens. The conversation's *Send content* button navigated
    /// to the other one, which REPLACED it — the history disappeared at the exact
    /// moment the user asked to add to it — and two screens about one device is
    /// two places for "which device am I on" to be answered differently.
    func testOneDevicePageCarriesBothTheHistoryAndTheComposer() throws {
        let page = try macSource("DeviceInbox/DeviceConversationPage.swift")
        let surface = try macSource("DeviceInbox/DeviceInboxSurface.swift")

        // Both halves, in one view's body.
        let body = try XCTUnwrap(page.components(separatedBy: "var body: some View {")
            .dropFirst().first)
        for half in ["composeSection", "timelineSection"] {
            XCTAssertTrue(body.contains(half), "the device page does not render \(half)")
        }
        // And the send screen it replaced is gone, along with the jump to it.
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: try macRoot.appendingPathComponent("DeviceInbox/DeviceSendDetail.swift").path),
                       "the separate send screen is still shippable")
        for gone in ["DeviceSendDetail(", "inboxSendContent", "inbox-conversation-send"] {
            XCTAssertFalse(surface.contains(gone),
                           "the conversation still jumps to a separate send page: \(gone)")
        }
        for (name, source) in try macSources() {
            XCTAssertFalse(source.contains("DeviceSendDetail"),
                           "\(name) still reaches the removed send screen")
        }
    }

    /// **Local deletion: confirmed, visible, and never a recall.**
    ///
    /// Each of these is an ABSENCE or a wording no screenshot review would catch,
    /// and each one is a way this feature could quietly become something else —
    /// a delete that fired straight off a menu, a command reachable only by
    /// right-click, or a confirmation that let the user believe the other device
    /// had been reached.
    func testLocalDeletionIsConfirmedVisibleAndNeverReachesTheDelivery() throws {
        let page = try macSource("DeviceInbox/DeviceConversationPage.swift")

        let surface = try macSource("DeviceInbox/DeviceInboxSurface.swift")
        let combined = page + surface
        // Every deletion goes through a confirmation. A `Button` wired straight
        // to the controller would be an irreversible action with no dialog.
        for direct in ["Button(L10n.t(.inboxEntryDelete), role: .destructive) {\n            inbox.",
                       "} { inbox.deleteTimelineEntry", "} { inbox.deleteConversation"] {
            XCTAssertFalse(combined.contains(direct),
                           "a deletion fires without a confirmation: \(direct)")
        }
        XCTAssertEqual(occurrences(of: ".confirmationDialog(", in: combined), 3,
                       "single, selected and conversation deletions each need confirmation")
        XCTAssertEqual(occurrences(of: "inbox.removeLocalHistory(frozen", in: page), 1)
        XCTAssertTrue(page.contains("presenting: deleteSelection"))
        let management = try macSource("DeviceInbox/InboxBrowser.swift")
        XCTAssertTrue(management.contains("presenting: confirmation"))
        XCTAssertEqual(occurrences(of: "inbox.removeLocalHistory(frozen", in: management), 1)
        XCTAssertEqual(occurrences(of: "inbox.deleteTimelineEntry(", in: combined), 1)
        XCTAssertEqual(occurrences(of: "inbox.deleteConversation(", in: combined), 1)
        XCTAssertTrue(page.contains("role: .destructive"),
                      "the confirmation's action is not marked destructive")

        // **A visible command, not only a context menu.** A right-click is not
        // discoverable and is not reachable from the keyboard.
        XCTAssertTrue(page.contains("Menu {") && page.contains("deleteButton(entry)"),
                      "the row has no visible command menu")
        XCTAssertTrue(page.contains(".contextMenu {\n            InboxRowActions(entry: entry, message: message)\n            deleteButton(entry)\n        }"),
                      "the context-menu shortcut is missing")
        XCTAssertTrue(page.contains("InboxTimelinePresentation.menuLabel("),
                      "a column of identical menus with no accessible names")

        // **The peer is passed at every call site**, so a stale or mis-plumbed
        // snapshot cannot tombstone another conversation's rows for good.
        XCTAssertTrue(page.contains("inbox.deleteTimelineEntry(entry.id, peerDeviceID: peerID)"))
        XCTAssertTrue(surface.contains("inbox.deleteConversation(peerDeviceID: request.peerID,"))
        XCTAssertTrue(surface.contains("observedEntryIDs: request.observed)"))
        XCTAssertTrue(surface.contains("peerID: conversation.peerDeviceID"))
        XCTAssertTrue(surface.contains("request.account == inbox.activeAccountID"))
        XCTAssertTrue(surface.contains("request.revision == deliveries.focusRevision"))
        XCTAssertTrue(surface.contains("conversationDeleteBody(peerName: request.name)"))
        XCTAssertTrue(surface.contains("presenting: pendingDeletion) { request in"))
        XCTAssertTrue(surface.contains("requestDeletion(conversation)"))
        XCTAssertTrue(surface.contains(".contextMenu {"))
        XCTAssertTrue(surface.contains("inbox-peer-delete"))
        XCTAssertTrue(page.contains("requestDeletion(conversation)"))
        XCTAssertTrue(page.contains("inbox-conversation-delete"))
        // The snapshot is taken when the button is pressed, not read again on
        // confirm — a delivery committed while the dialog is up was never on
        // screen and must survive.
        XCTAssertTrue(surface.contains("observed: conversation.entryIDs"),
                      "the conversation delete does not confirm against an observed snapshot")
        // The send model's card filter is not reactive to the controller, so a
        // deletion has to re-publish it — otherwise a deleted send keeps a card
        // in the section above, and a STOPPED one has no state change coming
        // that would ever clear it.
        XCTAssertEqual(occurrences(of: "deliveries.refreshOutstanding()", in: combined), 2,
                       "a deletion leaves the send model still describing the job")

        // **It is not a recall, and it does not grow a second way to stop one.**
        // `DeliveryActionButton` is the only macOS site that activates a delivery
        // action — it is where "which cancel applies", "does this spend the
        // bearer" and "does this have to warn that the delivery may still
        // arrive" are decided once. A copy inside a deletion dialog would be the
        // one that forgot the warning.
        XCTAssertFalse(page.contains("deliveries.act("),
                       "the device page activates a delivery action outside the one control")
        XCTAssertEqual(try macSources().filter { $0.text.contains("deliveries.act(") }
            .map(\.name), ["DeviceInbox/DeliveryActionButton.swift"],
                       "a second macOS site activates a delivery action")
        // The transfer is still stoppable from this page: the prominent control
        // of the running-send section is on it, and the confirmation says so.
        XCTAssertTrue(page.contains("InboxSendActions.cancel(for: item)")
                      && page.contains("isProminent: true"),
                      "the page has no prominent control for stopping a running send")
        XCTAssertTrue(L10n.t(.inboxEntryDeleteRunningBody, language: .en)
            .contains("stop control"),
                      "the in-flight confirmation does not say where the real stop control is")

        // The copy the user reads says THIS MAC in the verb itself, and says what
        // survives. Asserted on the catalog, so a rename cannot silently empty it.
        for key in [L10nKey.inboxEntryDelete, .inboxConversationDelete] {
            XCTAssertTrue(L10n.t(key, language: .en).contains("This Mac"),
                          "\(key.rawValue) does not name this Mac in the action itself")
        }
        for key in [L10nKey.inboxEntryDeleteBody, .inboxConversationDeleteBody] {
            let body = L10n.t(key, language: .en)
            XCTAssertTrue(body.contains("keeps its copy"),
                          "\(key.rawValue) does not say the other device is unaffected")
            XCTAssertTrue(body.contains("receive folder"),
                          "\(key.rawValue) does not say saved files stay")
        }
        XCTAssertTrue(L10n.t(.inboxEntryDeleteRunningBody, language: .en)
            .contains("does not stop the transfer"),
                      "the in-flight confirmation does not say the transfer continues")
    }

    /// **Direction and delivery state are words, not colour or alignment.**
    ///
    /// A chat layout says "mine" with a tint and an edge; neither survives
    /// VoiceOver, a monochrome screenshot or a high-contrast setting. And only
    /// `tracking(.saved)` may say an outgoing item arrived.
    func testTheTimelineStatesDirectionAndDeliveryInTextRatherThanInColour() throws {
        let page = try macSource("DeviceInbox/DeviceConversationPage.swift")
        XCTAssertTrue(page.contains("InboxTimelinePresentation.direction(of: entry"),
                      "the row's direction is not stated in words")
        XCTAssertTrue(page.contains("InboxTimelinePresentation.accessibilityLabel("),
                      "the row has no spoken description")
        XCTAssertTrue(page.contains(".accessibilityHidden(true)"),
                      "the decorative direction symbol is announced as content")
        for colourOnly in ["alignment: entry.direction", ".foregroundStyle(entry.direction",
                           "entry.direction == .sent ? .trailing"] {
            XCTAssertFalse(page.contains(colourOnly),
                           "direction is conveyed by layout or colour alone: \(colourOnly)")
        }
        // The one arrival predicate, in the one place that may write it.
        let model = try packageSource("DeviceInbox/InboxSendModel.swift")
        XCTAssertTrue(model.contains("if activity.isSavedOnTarget { return .saved }"),
                      "the durable arrival state is derived from something other than "
                      + "tracking(.saved)")
        // Every OTHER way the durable `saved` could be produced. The one that
        // remains is `tracking(.saved)`'s own arm, which the guard above has
        // already returned for and which says so on its own line — a `switch`
        // over a closed enum has to spell that case out to compile.
        let other = model.components(separatedBy: "\n")
            .filter { $0.contains("return .saved") }
            .filter { !$0.contains("activity.isSavedOnTarget") }
        XCTAssertEqual(other.count, 1, "a second path writes the durable arrival state")
        XCTAssertTrue(try XCTUnwrap(other.first).contains("unreachable"),
                      "an arrival is claimed from something other than tracking(.saved)")
        for state in InboxTimelineEntry.SentState.allCases {
            let text = L10n.t(InboxTimelinePresentation.key(for: state), language: .en)
            XCTAssertFalse(text.isEmpty)
            if state != .saved {
                XCTAssertFalse(text.lowercased().contains("saved on the other device"),
                               "\(state) claims an arrival")
            }
        }
    }

    func testConversationNavigationIsAccountScopedAndHistoryFailuresStayVisible() throws {
        let surface = try macSource("DeviceInbox/DeviceInboxSurface.swift")
        XCTAssertTrue(surface.contains(".onChange(of: inbox.activeAccountID)"))
        XCTAssertTrue(surface.contains("copiedMessageID = nil"))
        XCTAssertTrue(surface.contains("conversation.entries.filter { $0.isUnread }"),
                      "the home summary counts all history instead of unread history")
        let devices = try macSource("DeviceInbox/DeviceSendSection.swift")
        XCTAssertTrue(surface.contains("conversationSummary: conversationSummary"))
        XCTAssertTrue(devices.contains("Text(conversationSummary(conversation))"),
                      "a linked device lost its unread message and file summary")
        let page = try macSource("DeviceInbox/DeviceConversationPage.swift")
        XCTAssertTrue(page.contains("} else if entry.kind == .files"),
                      "a missing message reference can fall through as an empty file row")
        XCTAssertTrue(page.contains(".inboxConversationMessageMissing"),
                      "a missing protected received message is silent")
        XCTAssertTrue(page.contains(".inboxSentMessageMissing"),
                      "a sent row whose body this Mac no longer holds renders as an empty row")
        // The history-unreadable banner is on the page the history is on, so a
        // refusal is not reported only on the screen the user just left.
        XCTAssertTrue(page.contains("inbox.conversationStoreIssue")
                      && surface.contains("inbox.conversationStoreIssue"),
                      "a conversation store failure is invisible on one of the two screens")
        XCTAssertTrue(surface.contains("private var openPeer: (id: String, name: String)?"),
                      "the open device is resolved from something other than live state")
    }

    /// **One durable authority for the open device, read on every render rather
    /// than mirrored on an edge.**
    ///
    /// The defect this pins was reported by the owner as *Send content does
    /// nothing*, and it needed no transfer, no pairing and no failure of any
    /// kind to reproduce — only leaving the Device Inbox and coming back.
    ///
    /// There were two answers to "which device's page is up".
    /// `InboxSendModel.selectedTargetID` was app-scoped and survived anything
    /// short of relaunching; `DeviceInboxSurface.selectedConversationID` was
    /// `@State` on a view the detail column rebuilds from nothing every time the
    /// user switches destination or reopens the window from the menu bar. So the
    /// mirror came back `nil` while the model still named device A — and the
    /// page opened ONLY from `.onChange(of: deliveries.selectedTargetID)`.
    /// Pressing *Send content* on A wrote A over A. An equal write is not a
    /// change, `onChange` never fired, the mirror stayed `nil`, and the button
    /// was dead for the rest of the launch. Cancelling and retrying the pairing
    /// the user happened to be doing could not help: nothing about it was ever
    /// involved.
    ///
    /// A test that opened a page could not see this. What it needed was for the
    /// SECOND answer not to exist, which is what these assertions are: no local
    /// copy, no edge, and the page derived from the model on every render.
    func testTheOpenDevicePageHasOneAuthorityAndNoLocalMirror() throws {
        let surface = try macSource("DeviceInbox/DeviceInboxSurface.swift")

        // Derived. `openPeer` reads the model itself, so opening a peer that is
        // ALREADY the focused one still renders its page.
        XCTAssertTrue(surface.contains("guard let id = deliveries.focusedPeerID else"),
                      "the open device is resolved from something other than the model")
        XCTAssertTrue(surface.contains("deliveries.focusPeer(peerID)"),
                      "opening a device does not write the model's one answer")

        // **No second answer, and no edge to synchronize it on.** Both halves
        // matter: a mirror alone is stale state, an `onChange` alone is a
        // handler that cannot fire on an equal write, and it took both to
        // produce a button that did nothing.
        XCTAssertFalse(surface.contains("selectedConversationID"),
                       "the surface kept a second answer to which device is open")
        XCTAssertFalse(surface.contains("onChange(of: deliveries.selectedTargetID)"),
                       "the open page is synchronized on a transition again")
        for state in surface.components(separatedBy: "\n")
            .filter({ $0.contains("@State") }) {
            XCTAssertFalse(state.contains("Conversation") || state.contains("peer")
                           || state.contains("Peer") || state.contains("target")
                           || state.contains("Target"),
                           "a peer/target answer came back into view state: \(state)")
        }

        // The model side of the same rule: one STORED value, and the send
        // target derived from it rather than stored beside it.
        let model = try packageSource("DeviceInbox/InboxSendModel.swift")
        XCTAssertTrue(model.contains("@Published public private(set) var focusedPeerID: String?"),
                      "the one durable answer is not published by the model")
        XCTAssertFalse(model.contains("@Published public private(set) var selectedTargetID"),
                       "the send target is stored again beside the focused peer")
        XCTAssertTrue(model.contains("public var selectedTargetID: String? { selectedCandidate?.id }"),
                      "the send target is not derived from the one stored answer")
        // Sendability is re-asked on the read rather than remembered, which is
        // what makes revocation take the composer away with nothing to clear.
        XCTAssertTrue(model.contains("candidates.first { $0.id == focusedPeerID && $0.isSendable }"),
                      "a revoked or switched-off device can still answer as the target")
        // Opening is idempotent by construction: the only guard on `focusPeer`
        // is that it clears the previous refusal.
        XCTAssertFalse(model.contains("guard id != focusedPeerID"),
                       "opening the device that is already open was made a no-op again")

        // **Cross-network transfer does not appear in Device Inbox navigation
        // at all.** The owner met this defect straight after a pairing, and the
        // one thing that must not come out of that is a Device Inbox that
        // consults a transfer session before it will open a page.
        for name in ["DeviceInbox/DeviceInboxSurface.swift",
                     "DeviceInbox/DeviceSendSection.swift",
                     "DeviceInbox/DeviceConversationPage.swift"] {
            let text = try macSource(name)
            for forbidden in ["TransferPresence", "LinkWorkspaceModel", "TransferModules",
                              "crossNetworkTransfer"] {
                XCTAssertFalse(text.contains(forbidden),
                               "\(name) reads \(forbidden); a transfer can gate the inbox")
            }
        }
    }

    /// **A page reused for another device carries nothing across, and a page
    /// redrawn for the SAME device keeps everything.**
    ///
    /// The send model owns each peer's drafts. The page owns the row a Copy
    /// last confirmed and two delete confirmations. Its host used to
    /// render it inside `if let peer = openPeer` with no identity of its own, so
    /// a swap from one device to another was the same view with a new `peerID`
    /// — every one of those values still on it, now under somebody else's name.
    ///
    /// The mechanism is identity rather than a clear-list, because a clear-list
    /// covers what somebody remembered to add to it and the next `@State` on
    /// that page would be carried silently. The page's own substitution guard
    /// stays as the answer to a host that forgets; both are asserted here so
    /// neither can be removed quietly.
    func testTheDevicePageIsIsolatedPerDeviceByIdentity() throws {
        let surface = try macSource("DeviceInbox/DeviceInboxSurface.swift")
        let page = try macSource("DeviceInbox/DeviceConversationPage.swift")

        XCTAssertTrue(surface.contains(".id(peer.id)"),
                      "the device page is reused across devices with its state intact")
        // Keyed on the DEVICE, never on something that also moves for the same
        // device — a redraw that changed identity would erase a message the user
        // is in the middle of writing.
        for unstable in [".id(UUID(", ".id(peer.name)"] {
            XCTAssertFalse(surface.contains(unstable),
                           "the device page's identity moves for reasons other than the device")
        }
        // The host's fallback, kept: see the property's own documentation.
        XCTAssertTrue(page.contains("stagedFor.serving(FileDropContext(device))"),
                      "the page lost its own substitution guard")
        XCTAssertTrue(page.contains(".onChange(of: peerID)"),
                      "the page no longer notices a host that reuses it")
    }

    /// **`inbox.text.v1` is announced by the target that ships the screen, and
    /// by nothing else.**
    ///
    /// The token means "this receiver presents a text delivery AS text", which
    /// makes it a claim about a surface. It lived for one commit in
    /// `InboxProtocol.capabilities`, where every build that links the library
    /// inherited it: the iOS app, which has no Device Inbox message UI at all,
    /// and `AppInboxReceiverHost`, which is headless. Both were telling central
    /// they presented messages.
    ///
    /// So the announcement is an argument, passed at exactly one site per
    /// target, and this is what stops a second one appearing in a build with no
    /// such screen.
    ///
    /// **iOS 0.3.0 changes which side of this iOS is on, and the guard changes
    /// with it rather than being deleted.** That app now ships
    /// `DeviceConversationView`, whose timeline renders a received message as
    /// text, so announcing the token is honest there — and the check that used
    /// to be "iOS must never name it" is now the same check every other
    /// claimant gets: exactly one site, and that site is the app scene that
    /// composes the receiver. The library still announces nothing on anyone's
    /// behalf, which is the invariant that was actually load-bearing.
    func testOnlyTheBuildThatRendersMessagesAnnouncesTheTextCapability() throws {
        let app = try macSource("RelayiumApp.swift")
        XCTAssertTrue(app.contains(
            "capabilities: InboxProtocol.announcedCapabilities(presentingText: true)"),
                      "the macOS app renders a messages section and does not announce it")

        // One claimant in this target, and it is the app scene that composes the
        // receiver — not a view, not a fixture.
        let claimants = try macSources().filter { $0.text.contains("presentingText: true") }
            .map(\.name).sorted()
        XCTAssertEqual(claimants, ["RelayiumApp.swift"],
                       "a second macOS site announces a text surface")

        // The library announces nothing extra on anyone's behalf.
        for name in ["DeviceInbox/InboxController.swift", "DeviceInbox/InboxEnrolment.swift",
                     "DeviceInbox/InboxReceiveEngine.swift", "AppEnvironment.swift"] {
            XCTAssertFalse(try packageSource(name).contains("presentingText: true"),
                           "\(name) claims a text surface for every build that links it")
        }

        // The headless acceptance receiver runs the real controller against a
        // real server with no UI of any kind. It is the sharpest case for why a
        // platform test would be wrong here: it is macOS, and it presents
        // nothing.
        let hosts = try code(try appsRoot.appendingPathComponent(
            "RelayiumKit/Sources/RelayiumPeerKit/AppInboxHosts.swift"))
        XCTAssertFalse(hosts.contains("presentingText: true"),
                       "the headless receiver host claims a message surface it does not have")

        // And iOS, which used to be the build the shared claim was false for and
        // is now a claimant in its own right — under exactly the same rule.
        let iosRoot = try appsRoot.appendingPathComponent("ios")
        let iosNames = try FileManager.default.subpathsOfDirectory(atPath: iosRoot.path)
            .filter { $0.hasSuffix(".swift") }
        XCTAssertGreaterThanOrEqual(iosNames.count, 10,
                                    "found \(iosNames.count) iOS sources at \(iosRoot.path)")
        let iosClaimants = try iosNames.filter {
            try code(iosRoot.appendingPathComponent($0)).contains("presentingText: true")
        }.map { ($0 as NSString).lastPathComponent }.sorted()
        XCTAssertEqual(iosClaimants, ["RelayiumApp.swift"],
                       "the text claim must be made once, by the app scene that composes "
                       + "the receiver — not by a view and not by a fixture")

        // **And the screen that makes the claim true is actually there.** This
        // is the half that a deletion of the old ban would have lost: without
        // it, the announcement could stay behind after the timeline was removed,
        // and central would go on offering this device as one that presents
        // messages. The surface reads the protected body through the store its
        // direction owns, which is what "presents it as text" means here.
        let page = try code(iosRoot.appendingPathComponent(
            "Relayium/DeviceConversationView.swift"))
        XCTAssertTrue(page.contains("inbox.message(for: entry)"),
                      "iOS announces a text surface but reads no received message body")
        XCTAssertTrue(page.contains("Text(expanded ? message.text : preview ?? message.text)"),
                      "iOS announces a text surface that never renders the message")
    }

    /// Nothing in the Device Inbox deletes a received message on a schedule.
    ///
    /// The store had a one-year cutoff and a `prune(now:)` that the receive loop
    /// called on every idle pass. A journal entry may expire — it is bookkeeping
    /// about a delivery — but a message IS the delivery, held in no other copy
    /// on this Mac, and a timer nobody chose deleting it is data loss dressed as
    /// housekeeping. Both are gone; this is what stops one coming back as a
    /// convenience beside the journal's.
    ///
    /// The runtime half is `InboxReceiveEngineTests`, which drives the pass that
    /// used to prune and finds a ten-year-old message still there.
    func testNoReceivedMessageIsDeletedOnASchedule() throws {
        let store = try packageSource("DeviceInbox/InboxMessageStore.swift")
        XCTAssertFalse(store.contains("func prune("),
                       "the message store grew a time-based deletion again")
        XCTAssertFalse(store.contains("static let retention"),
                       "the message store grew a retention cutoff again")
        // The explicit, one-id deletion stays. It is the shape that cannot
        // become a policy: there is nothing to hand a cutoff or a predicate to.
        XCTAssertTrue(store.contains("public func remove(_ id: String) throws"),
                      "the only user-driven deletion is gone")

        let engine = try packageSource("DeviceInbox/InboxReceiveEngine.swift")
        XCTAssertFalse(engine.contains("messages.prune"),
                       "the receive loop prunes the user's messages again")
        // The journal's own pruning is unchanged, and its presence here is what
        // makes the absence above a decision rather than an oversight.
        XCTAssertTrue(engine.contains("journals.prune(now: now())"),
                      "the journal's pruning was removed with the message store's")
    }

    /// Every Device Inbox engine this target builds is given a message store.
    ///
    /// A missing `messages:` is a compile error, and this target's compiler is
    /// `xcodebuild` — which the package's own `swift test` never runs. That gap
    /// has already shipped one app target that could not build, so the argument
    /// is checked as text here, where the fast suite can see it.
    func testEveryMacEngineIsBuiltWithAMessageStore() throws {
        var built = 0
        for (name, text) in try macSources() {
            for construction in text.components(separatedBy: "InboxReceiveEngine(").dropFirst() {
                built += 1
                let arguments = String(construction.prefix(400))
                XCTAssertTrue(arguments.contains("messages:"),
                              "\(name) builds a receive engine with no message store, "
                              + "which does not compile")
            }
        }
        XCTAssertGreaterThan(built, 0, "no macOS source builds a receive engine any more")
    }

    /// PRD §9: receiving ends at a quarantined file on disk. It never hands that
    /// file to an application, a process launcher or an archive extractor.
    func testTheInboxNeverOpensExecutesOrExtractsReceivedContent() throws {
        let inboxRoot = try packageRoot.appendingPathComponent("DeviceInbox")
        let names = try FileManager.default.subpathsOfDirectory(atPath: inboxRoot.path)
            .filter { $0.hasSuffix(".swift") }
        let sources = try names.map { try code(inboxRoot.appendingPathComponent($0)) }
            + [macSource("DeviceInbox/DeviceInboxSurface.swift"),
               macSource("InboxNotifier.swift")]
        for source in sources {
            for banned in ["NSWorkspace.shared.open(", "Process(", "/usr/bin/open",
                           "Archive(", "unzip", "extractItem("] {
                XCTAssertFalse(source.contains(banned),
                               "Device Inbox can launch or unpack received content via \(banned)")
            }
        }
    }

    // MARK: - the notification-settings route

    /// **The seam that opens System Settings can never be handed a path.**
    ///
    /// The ban above stops the Device Inbox surfaces from launching anything at
    /// all, and this is what keeps the one deliberate exception from becoming a
    /// hole in it. The seam is declared to take NO argument, so there is no
    /// parameter through which a received file name, a destination path or a task
    /// id could travel to `NSWorkspace` — the property holds by the type, not by
    /// the care of whoever writes the next call site.
    func testTheNotificationSettingsSeamTakesNothingAndOpensOnlyALiteral() throws {
        let controller = try packageSource("DeviceInbox/InboxController.swift")
        XCTAssertTrue(controller.contains("public var openNotificationSettings: @Sendable () -> Bool"),
                      "the System Settings seam no longer refuses to take an argument")

        // The one implementation, in the scene that already owns the other
        // platform seam. The URL is built in the same expression as the call,
        // from the route type and this bundle's own identifier — never from a
        // value that reached the scene from anywhere else.
        let app = try macSource("RelayiumApp.swift")
        XCTAssertTrue(app.contains("InboxNotificationSettingsRoute"),
                      "the notification-settings route lost its deep link")
        XCTAssertTrue(app.contains(".url(forBundleIdentifier: Bundle.main.bundleIdentifier)"),
                      "the notification-settings route no longer names THIS app; a "
                        + "constant or a missing id opens whichever row System "
                        + "Settings was last left on")
        let openers = try macSources().filter {
            $0.text.contains("InboxNotificationSettingsRoute")
        }.map(\.name)
        XCTAssertEqual(openers, ["RelayiumApp.swift"],
                       "the notification settings pane is opened from more than one place")
        // And the URL itself exists in exactly one place, which is the place the
        // execution tests can drive. A second copy in the app would be a route
        // nothing proves selects an app row.
        for (name, text) in try macSources() {
            XCTAssertFalse(text.contains("Notifications-Settings.extension"),
                           "\(name) builds the notification settings URL a second time")
        }
    }

    /// **The pane identifier alone is not the route, and this is what would have
    /// caught the shipped defect.**
    ///
    /// The first version of this recovery opened
    /// `x-apple.systempreferences:com.apple.Notifications-Settings.extension`,
    /// and on macOS 26.6 that re-opened System Settings on whichever app row it
    /// was last left on — Google Chrome's, in the observed case — while the
    /// button claimed to have opened Relayium's. The guard then in place checked
    /// only that the pane identifier was present, so it passed the wrong target.
    ///
    /// The binding is checked end to end instead: the identifier this app is
    /// actually built with must produce a URL that selects that app's row. An
    /// identifier the route refuses — one carrying a character macOS allows in a
    /// product name but not in an identifier, say — would leave every denied Mac
    /// with a recovery that reports failure, and no unit test over a fixture id
    /// would notice.
    func testTheShippedBundleIdentifierProducesARowSelectingRoute() throws {
        let project = try String(
            contentsOf: try appsRoot.appendingPathComponent("mac/Relayium.xcodeproj/project.pbxproj"),
            encoding: .utf8)
        let configured = Set(project.components(separatedBy: "\n").compactMap { line -> String? in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("PRODUCT_BUNDLE_IDENTIFIER = ") else { return nil }
            // Xcode writes the value bare or quoted depending on its content;
            // both forms name the same identifier.
            return trimmed.dropFirst("PRODUCT_BUNDLE_IDENTIFIER = ".count)
                .trimmingCharacters(in: CharacterSet(charactersIn: ";\""))
        })
        XCTAssertFalse(configured.isEmpty, "no bundle identifier is configured at all")
        // Every target's identifier must be routable — the app is the one that
        // matters, and its extensions share its prefix, so a change that broke
        // the shape would break all of them together.
        for identifier in configured {
            guard let url = InboxNotificationSettingsRoute
                .url(forBundleIdentifier: identifier) else {
                return XCTFail("the shipped identifier \(identifier) cannot be routed")
            }
            XCTAssertTrue(url.absoluteString.hasSuffix("?id=\(identifier)"),
                          "the route for \(identifier) does not select its row")
        }
        // The app itself, named explicitly: the extensions extend it, and the
        // notification row this recovery opens is the app's.
        XCTAssertTrue(configured.contains("com.relayium.mac"),
                      "the macOS app's bundle identifier changed; the notification "
                        + "recovery's verified route must be re-verified against macOS")
    }

    /// A blocked banner is NOT an inbox runtime state.
    ///
    /// The tempting shortcut is to reuse `.attention`, and it would put "needs
    /// attention" on the status line of a Mac that is receiving, decrypting and
    /// committing perfectly — the mirror image of the `ready`-over-a-broken-grant
    /// untruth the closed state enum exists to prevent. The two axes stay apart,
    /// and the state enum stays free of any notion of notifications.
    func testNotificationAuthorizationIsNotFoldedIntoTheRuntimeState() throws {
        let state = try packageSource("DeviceInbox/InboxRuntimeState.swift")
        for banned in ["notification", "Notification", "banner", "Banner"] {
            XCTAssertFalse(state.contains(banned),
                           "InboxRuntimeState learned about \(banned)")
        }
        // And the pane renders it from its own closed presentation rather than
        // from a second switch over the runtime state.
        let pane = try macSource("DeviceInbox/DeviceInboxSurface.swift")
        XCTAssertTrue(pane.contains("InboxNotificationPermissionPresentation"),
                      "the pane no longer renders the banner permission from the copy layer")
        XCTAssertTrue(pane.contains("inbox.refreshNotificationPermission()"),
                      "the pane never re-measures notification authorization")
        XCTAssertTrue(pane.contains("NSApplication.didBecomeActiveNotification"),
                      "the pane cannot notice authorization changed while it stayed open")
    }

    /// One mapping decides both what the pane says and whether a banner is
    /// posted, so the claim and the behaviour cannot drift apart.
    func testTheNotifierAndThePaneShareOneAuthorizationMapping() throws {
        let notifier = try macSource("InboxNotifier.swift")
        XCTAssertTrue(notifier.contains("InboxNotificationPermission("),
                      "the notifier interprets the platform status on its own again")
        XCTAssertFalse(notifier.contains("settings.authorizationStatus {"),
                       "the notifier switches over the raw status a second time")
        XCTAssertTrue(notifier.contains("onPermission"),
                      "the notifier measures authorization and tells nobody")
    }

    // MARK: - the credential

    /// Nothing in the Device Inbox package sources persists or publishes a
    /// bearer. The controller holds one privately for the life of a generation
    /// and drops it; nothing else may keep a copy.
    func testTheBearerIsNeverPublishedOrPersisted() throws {
        let names = try FileManager.default.subpathsOfDirectory(
            atPath: try packageRoot.appendingPathComponent("DeviceInbox").path)
            .filter { $0.hasSuffix(".swift") }.sorted()
        XCTAssertGreaterThanOrEqual(names.count, 12,
                                    "found \(names.count) Device Inbox sources")
        for name in names {
            let source = try code(try packageRoot.appendingPathComponent("DeviceInbox")
                .appendingPathComponent(name))
            XCTAssertFalse(source.contains("@Published public private(set) var identity"),
                           "\(name) publishes the credential")
            XCTAssertFalse(source.contains("UserDefaults") && source.contains("bearer"),
                           "\(name) writes a bearer to defaults")
        }
        let controller = try packageSource("DeviceInbox/InboxController.swift")
        XCTAssertTrue(controller.contains("private var identity: InboxAccountIdentity?"),
                      "the credential is no longer private to the controller")
        XCTAssertFalse(controller.contains("@Published public private(set) var identity"))
    }

    // MARK: - the acceptance suite

    /// The runtime suite exists and covers the five modes the acceptance contract
    /// names, plus the residency path. A UI suite that lost a mode is a mode with
    /// no runtime evidence at all.
    func testTheRuntimeSuiteCoversEveryRequiredMode() throws {
        let ui = try String(contentsOf: try macRoot.deletingLastPathComponent()
            .appendingPathComponent("RelayiumUITests/DeviceInboxUITests.swift"), encoding: .utf8)
        for name in ["testSignedOutSetupExplainsWhatDeviceInboxNeeds",
                     "testAReadyAutomaticInboxNamesItsFolderAndItsPolicy",
                     "testAFolderAttentionStateAsksForTheFolderRatherThanARetry",
                     "testMultipleAskDeliveriesAreVisiblyDistinct",
                     "testAWorkingInboxIdentifiesTheFileAndShowsRealReceiveProgress",
                     // Renamed with the surface it drives: the rows name their
                     // files now and the Finder action belongs to the section.
                     "testACompletedDeliveryNamesItsFilesAndOffersOneFinderAction",
                     // The owner's report, as a runtime property: the complete
                     // Help section is readable with every section above it
                     // present, which is where the scaffold clipped it.
                     "testTheFullHelpSectionIsReadableUnderTheLongestContent",
                     "testClosingTheWindowLeavesTheInboxRunningAndReopeningMakesNoSecondWindow",
                     "testTheMenuBarOffersNoFolderGrantAndNoPolicyChange",
                     "testBlockedBannersSayReceivingStillWorksAndOfferSystemSettings",
                     "testTheSystemSettingsActionSaysSoWhenThePlatformRefusesIt",
                     "testAllowingNotificationsRemovesTheWarningWithoutARelaunch",
                     // The first-class entry, and the three things about it that
                     // only exist at runtime: the sidebar row opens the
                     // destination, the destination carries the WHOLE surface
                     // rather than a link to Settings, and the signed-out screen's
                     // two account actions actually go somewhere.
                     "testTheSidebarRowOpensTheDeviceInboxDestination",
                     "testTheDestinationCarriesTheCompleteSignedInSurface",
                     "testTheSignedOutDestinationExplainsItselfAndCanReachTheForm",
                     "testTheSignedOutDestinationCanReachTheCreateAccountForm",
                     "testTheMenuBarOpensTheDeviceInboxWithEveryWindowClosed",
                     // The third branch, driven rather than inferred from the two
                     // beside it. It is the one state where the session and the
                     // receiver disagree permanently, and both obvious renderings
                     // of it are defects.
                     "testAnAccountTheReceiverCannotUseSaysSoAndOffersARouteOut",
                     // Check now, pressed and observed: Checking…, an empty
                     // answer, then a found delivery.
                     "testCheckNowShowsCheckingThenNothingNewThenDefersToTheReceipt"] {
            XCTAssertTrue(ui.contains(name), "the runtime suite lost \(name)")
        }
        for argument in ["--relayium-ui-testing-inbox-ready",
                         "--relayium-ui-testing-inbox-attention",
                         "--relayium-ui-testing-inbox-ask",
                         "--relayium-ui-testing-inbox-working",
                         "--relayium-ui-testing-inbox-result",
                         "--relayium-ui-testing-inbox-check",
                         "--relayium-ui-testing-inbox-notifications-denied",
                         "--relayium-ui-testing-inbox-notifications-recover",
                         "--relayium-ui-testing-unusable-account"] {
            XCTAssertTrue(ui.contains(argument), "no launch drives \(argument)")
        }
        // The fixture behind the last one substitutes the account id and nothing
        // else, so the identifier check it exercises is the product's own.
        let mode = try macSource("UITestMode.swift")
        XCTAssertTrue(mode.contains("hasUnusableAccount ? \"acct/uitest\" : \"acct_uitest\""),
                      "the refused-account fixture no longer supplies an id this build rejects")
    }

    /// Check now wakes the running loop and is never an alias of Try again.
    ///
    /// `retryNow()` restarts the generation, which cancels a delivery mid-
    /// download; a button for "is there anything else?" must not be able to do
    /// that. The controller behaviour is proven in `InboxControllerTests`; this
    /// pins the wiring the runtime suite clicks.
    func testCheckNowIsWiredToTheWakeAndNotToTheRestart() throws {
        let surface = try macSource("DeviceInbox/DeviceInboxSurface.swift")
        let start = try XCTUnwrap(surface.range(of: ".accessibilityIdentifier(\"inbox-check-now\")"))
        let window = surface[surface.index(start.lowerBound, offsetBy: -600)..<start.lowerBound]
        XCTAssertTrue(window.contains("inbox.checkNow()"), "check now is not wired to checkNow")
        XCTAssertFalse(window.contains("inbox.retryNow()"),
                       "check now restarts the receiver and can cancel a transfer")
        XCTAssertTrue(window.contains(".disabled(inbox.manualCheck == .checking)"),
                      "a running check can be pressed again")
        XCTAssertTrue(surface.contains(".accessibilityIdentifier(\"inbox-check-result\")"))
    }

    func testConversationAndOverviewShareTheSameCheckAndRealProgress() throws {
        let surface = try macSource("DeviceInbox/DeviceInboxSurface.swift")
        let page = try macSource("DeviceInbox/DeviceConversationPage.swift")
        XCTAssertTrue(page.contains("InboxCheckControl(inbox: inbox, showsStatus: true)"))
        XCTAssertTrue(page.contains("progress.sourceDeviceID == peerID"), "another peer's file leaked into this conversation")
        XCTAssertTrue(page.contains("InboxReceiveProgressView(progress: progress, compact: true)"))
        XCTAssertTrue(surface.contains("InboxReceiveProgressView(progress: progress)"))
        XCTAssertTrue(page.contains("deliveries.activity(for: entry)"), "timeline still flattens live states to waiting")
        XCTAssertTrue(page.contains("liveState: timelineState(entry)"), "VoiceOver describes a stale state")
    }

    /// The acceptance fixture exists only in DEBUG. What it substitutes is the
    /// thing that decides what gets written to a user's disk, so a shipped binary
    /// must not contain the flags at all.
    func testTheAcceptanceFixtureIsAbsentFromRelease() throws {
        let raw = try String(contentsOf: try macRoot.appendingPathComponent("UITestInbox.swift"),
                             encoding: .utf8)
        XCTAssertTrue(raw.hasPrefix("#if DEBUG"),
                      "the inbox acceptance fixture is not compiled out of Release")
        XCTAssertTrue(raw.hasSuffix("#endif\n"))
        let mode = try macSource("UITestMode.swift")
        XCTAssertTrue(mode.contains("static func makeInboxController() -> InboxController? { nil }"),
                      "a Release launch can be pointed at a substituted receiver")
        // Every store the fixture touches is isolated: the keychain history, the
        // folder grant, the journal directory and the receive folder itself.
        // Isolating one store is not isolating the app.
        let fixture = try macSource("UITestInbox.swift")
        for isolated in ["InMemoryInboxFolderStore()", "InMemoryInboxDeviceKeyStore()",
                         "uitest-inbox-receive", "uitest-inbox-journal"] {
            XCTAssertTrue(fixture.contains(isolated),
                          "the acceptance fixture shares \(isolated) with the installed product")
        }
        XCTAssertTrue(fixture.contains("receiveCapability: InboxCapability.receiveV3"),
                      "the acceptance server no longer negotiates the required v3 receiver")
        XCTAssertTrue(fixture.contains("InboxManifest.files("))
        XCTAssertTrue(fixture.contains("InboxManifest.encode(manifest)"))
        XCTAssertTrue(fixture.contains("seal(key: contentKey, seq: 0"))
        XCTAssertFalse(fixture.contains("encryptManifest(key: contentKey"),
                       "the v3 fixture still seals a retired StoredManifest frame")
        XCTAssertFalse(fixture.contains("receiveCapability: InboxCapability.receiveV1"),
                       "the v3 acceptance client is being forced onto the retired v1 protocol")
        XCTAssertFalse(fixture.contains("temporaryDirectory"),
                       "a delivery or its journal may not land somewhere the system can purge")
        XCTAssertFalse(fixture.contains("cachesDirectory"))

        // The same ordering rule, on the surface that replaced the deleted pane.
        // A session's only exit must sit ABOVE its potentially long content: on
        // the minimum window an exit below a full transcript exists in the lazy
        // scroll tree but is not visible, leaving the owner with no apparent
        // release.
        let pane = try macSource("Transfer/TransferLinkPane.swift")
        let body = try XCTUnwrap(pane.range(of: "var body: some View"))
        let exit = try XCTUnwrap(pane.range(of: "\n            exit",
                                            range: body.upperBound..<pane.endIndex))
        let transcript = try XCTUnwrap(pane.range(of: "\n            transcript",
                                                  range: body.upperBound..<pane.endIndex))
        XCTAssertLessThan(exit.lowerBound, transcript.lowerBound,
                          "long session content hides the session owner's only exit")
    }

    // MARK: - what the surface puts first

    /// **Pending work, then the answer to "can this receive", then what
    /// arrived — and the configuration last, on both platforms.**
    ///
    /// The defect was an ordering one and it was the same on each: a set of
    /// controls a configured person changes approximately never — the receive
    /// folder, the auto-accept policy, the login item — rendered ABOVE the
    /// deliveries central was holding for an answer, above what was arriving,
    /// and above every device on the account. Someone opening this destination
    /// to read what turned up scrolled past their own settings to get there,
    /// every single time, and on a phone that is several screens.
    ///
    /// Positions rather than mere presence, because presence is what already
    /// held while the pane was unusable. `range(of:)` on the rendered branch is
    /// the whole mechanism: each section is named once in the body, so its
    /// offset IS its position on screen.
    func testTheInboxPutsPendingWorkAndArrivalsAboveItsConfiguration() throws {
        // ── macOS ──────────────────────────────────────────────────────────
        let surface = try macSource("DeviceInbox/DeviceInboxSurface.swift")
        let afterSurface = try XCTUnwrap(
            surface.components(separatedBy: "case .surface:").dropFirst().first)
        let mac = try XCTUnwrap(afterSurface.components(separatedBy: "case .statusOnly:").first)

        func macAt(_ needle: String) throws -> String.Index {
            try XCTUnwrap(mac.range(of: "\n                        \(needle)")?.lowerBound,
                          "the macOS Device Inbox no longer renders \(needle)")
        }
        let ask = try macAt("askSection")
        let status = try macAt("statusSection(offersControls: true)")
        let conversations = try macAt("conversationsSection")
        let send = try macAt("DeviceSendSection(")
        for (name, later) in [("configured receive folder", try macAt("if inbox.folder.url != nil")),
                              ("policySection", try macAt("policySection")),
                              ("residencySection", try macAt("residencySection"))] {
            XCTAssertLessThan(ask, later,
                              "macOS: \(name) is above the questions awaiting an answer")
            XCTAssertLessThan(status, later, "macOS: \(name) is above the status and its recovery")
            XCTAssertLessThan(conversations, later, "macOS: \(name) is above the conversations")
            XCTAssertLessThan(send, later, "macOS: \(name) is above the devices to send to")
        }

        let setup = try macAt("if inbox.folder.url == nil")
        XCTAssertLessThan(ask, setup)
        XCTAssertLessThan(setup, send,
                          "an unusable receive folder needs recovery above the device directory")
        XCTAssertTrue(surface.contains("!listedDeviceIDs.contains($0.peerDeviceID)"),
                      "history for listed devices would be repeated below the device directory")
        let list = try macSource("DeviceInbox/DeviceSendSection.swift")
        XCTAssertTrue(list.contains("$0.peerDeviceID == candidate.id"))
        XCTAssertTrue(list.contains("deliveries.focusPeer(conversation.peerDeviceID)"),
                      "a listed but blocked device must still be able to open its stored history")

        // ── iOS ────────────────────────────────────────────────────────────
        let ios = try code(try RepoRoot.directory("apps/ios/Relayium")
            .appendingPathComponent("DeviceInboxView.swift"))
        let branch = try XCTUnwrap(ios.components(separatedBy: "case .surface:").dropFirst().first?
            .components(separatedBy: "case .statusOnly:").first)
        func iosAt(_ needle: String) throws -> String.Index {
            try XCTUnwrap(branch.range(of: "\n            \(needle)")?.lowerBound,
                          "the iOS Device Inbox no longer renders \(needle)")
        }
        let iosAsk = try iosAt("askSection")
        let iosStatus = try iosAt("statusSection")
        let iosDeliveries = try iosAt("DeviceDeliveryList(")
        let iosConversations = try iosAt("conversationsSection")
        let iosSettings = try iosAt("settingsSection")
        // Pending questions expire, and answering one is what starts a download
        // at all. On a phone the status card alone is a screenful, so this is
        // first rather than second.
        XCTAssertLessThan(iosAsk, iosStatus, "iOS: pending questions sit below the status card")
        for (name, later) in [("deliveries", iosDeliveries),
                              ("conversations", iosConversations)] {
            XCTAssertLessThan(iosStatus, later, "iOS: \(name) is above the status and its recovery")
        }
        for (name, earlier) in [("askSection", iosAsk), ("statusSection", iosStatus),
                                ("the deliveries", iosDeliveries),
                                ("the conversations", iosConversations)] {
            XCTAssertLessThan(earlier, iosSettings, "iOS: the consent control is above \(name)")
        }
    }

    /// **The one consent control is findable when it is still owed, and its
    /// refusals can never be closed away.**
    ///
    /// iOS discloses it and macOS does not, and that asymmetry is the point
    /// rather than a drift: a Mac shows a resizable window with three short
    /// sections in a scrolling `Form`, and collapsing the receive folder —
    /// without which nothing is delivered at all — would hide the single thing a
    /// Mac user most needs to find. A phone genuinely cannot show the whole
    /// destination at once.
    ///
    /// What the disclosure must never cost:
    ///
    ///  - **discoverability while unconfigured.** `.off` is not a setting on a
    ///    working feature, it is the feature being off, so the control that
    ///    fixes it is open when the screen appears;
    ///  - **a visible refusal.** `inbox.settingsError` renders OUTSIDE the
    ///    disclosure, so a user who collapses the section still sees that their
    ///    last change was refused. A warning behind a closed chevron is not a
    ///    warning;
    ///  - **the answer itself.** The collapsed label states the current policy,
    ///    so the fact somebody would open it to check is already on screen.
    func testTheIOSConsentControlOpensWhenUnconfiguredAndNeverHidesARefusal() throws {
        let ios = try code(try RepoRoot.directory("apps/ios/Relayium")
            .appendingPathComponent("DeviceInboxView.swift"))

        // Exactly one piece of presentation state, and it is a Bool.
        let flags = ios.components(separatedBy: "@State private var ").dropFirst().map {
            String($0.prefix { $0.isLetter })
        }
        XCTAssertEqual(flags.sorted(), ["favorites", "showingInbox", "showsSettings"],
                       "The surface only owns visibility, the favorites sheet and the consent disclosure")
        XCTAssertTrue(ios.contains("@State private var showsSettings = false"))
        // Seeded once on appearance, in one direction. A re-derived value would
        // slam the section shut under the finger the moment somebody answered.
        XCTAssertTrue(ios.contains("if inbox.policy == .off { showsSettings = true }"),
                      "an unconfigured inbox no longer opens on the control that configures it")
        XCTAssertTrue(ios.contains("openSettingsIfUnconfigured()"))
        // Exactly two writes exist in the file: the declaration's `= false` and
        // the one-directional seed. A third would be something closing the
        // section under the user, which is the behaviour the seed exists to
        // avoid. (`code()` has already stripped the comments, so a mention in
        // prose cannot inflate this.)
        XCTAssertEqual(ios.components(separatedBy: "showsSettings = ").count - 1, 2,
                       "something else writes the disclosure flag")

        let card = try XCTUnwrap(ios.components(separatedBy: "private var settingsSection:")
            .dropFirst().first?.components(separatedBy: "\n    private ").first)
        let disclosure = try XCTUnwrap(card.range(of: "DisclosureGroup(isExpanded: $showsSettings)"))
        let error = try XCTUnwrap(card.range(of: "if let error = inbox.settingsError"),
                                  "the settings refusal is no longer rendered on this card")
        XCTAssertLessThan(error.lowerBound, disclosure.lowerBound,
                          "a refused settings change can be collapsed out of sight")
        XCTAssertTrue(card.contains("InboxPolicyPresentation.label(for: inbox.policy)"),
                      "the collapsed row does not say what the current answer is")
        // The control itself is inside; the picker is what the disclosure holds.
        let inside = card[disclosure.upperBound...]
        XCTAssertTrue(inside.contains("inbox.setPolicy($0)"),
                      "the policy control is not the thing being disclosed")

        // The platform limit is not part of any of this: it is true in every
        // state, it is why a file sent to a locked phone waits, and it stays on
        // the status card in the open.
        // Sliced to the next declaration, NOT to the next `// MARK:` — `code()`
        // strips comment lines, so a MARK-based slice silently runs to the end
        // of the file and every negative assertion after it becomes a statement
        // about some other section.
        let status = try XCTUnwrap(ios.components(separatedBy: "private var statusSection:")
            .dropFirst().first?.components(separatedBy: "\n    private ").first)
        XCTAssertTrue(status.contains("L10n.t(.inboxIOSForegroundOnly)"),
                      "the foreground-only limitation left the status card")
        XCTAssertFalse(status.contains("DisclosureGroup"),
                       "the status card put one of its facts behind a chevron")
    }

    /// **A refused ANSWER renders beside the buttons that failed, not with the
    /// settings.**
    ///
    /// `.askResponseFailed` is an `InboxSettingsError` by type only:
    /// `InboxController.respond` produces it and restores the question, so the
    /// Accept/Decline are back on screen at the top while the warning was being
    /// filed at the bottom of the destination, below every conversation.
    /// `InboxSettingsErrorSource` partitions the cases, which is what makes the
    /// two cards mutually exclusive rather than merely differently ordered — a
    /// second copy would be the other failure mode.
    func testTheRefusedAnswerRendersWithTheQuestionAndNotWithTheSettings() throws {
        let ios = try code(try RepoRoot.directory("apps/ios/Relayium")
            .appendingPathComponent("DeviceInboxView.swift"))

        let ask = try XCTUnwrap(ios.components(separatedBy: "private var askSection:")
            .dropFirst().first?.components(separatedBy: "\n    private ").first)
        XCTAssertTrue(ask.contains("InboxSettingsErrorCopy.message(askFailure)"),
                      "the ask card does not render the refusal of its own action")
        XCTAssertTrue(ios.contains("error.source == .pendingAnswer"),
                      "the ask card selects the refusal by something other than its source")
        // The card has to survive the roster emptying under it, or the one
        // state this exists for renders nothing at all.
        XCTAssertTrue(ask.contains("!inbox.asking.isEmpty || askFailure != nil"),
                      "a failed answer with no restored question would render nowhere")

        let card = try XCTUnwrap(ios.components(separatedBy: "private var settingsSection:")
            .dropFirst().first?.components(separatedBy: "\n    private ").first)
        XCTAssertTrue(card.contains("error.source == .configuration"),
                      "the settings card claims refusals its own controls did not produce")
        XCTAssertEqual(ios.components(separatedBy: "InlineMessage(.warning, InboxSettingsErrorCopy")
                          .count - 1, 2,
                       "the same refusal is rendered in more than the two routed places")

        // macOS routes on the same property rather than on a hand-written list
        // of exceptions, so a new case cannot silently land in the wrong pane.
        let mac = try macSource("DeviceInbox/DeviceInboxSurface.swift")
        XCTAssertTrue(mac.contains("error.source != .notificationAccess"),
                      "the macOS pane no longer routes refusals by their source")
    }
}
