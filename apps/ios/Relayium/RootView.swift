import Combine
import SwiftUI
import RelayiumAppKit

/// The app's shell, and deliberately the dumbest file in it.
///
/// It never reads `session.state`. The receive flow R3-A shipped works with no
/// account, and the only way to keep that true in a shell that hosts
/// account-backed destinations is to make it structural: every browseable
/// surface exists in every session state, so signing out, failing to sign in, or
/// never signing in cannot remove, gate or rebuild the anonymous ones. Every
/// gate lives INSIDE the destination it belongs to, and the only thing this file
/// learns about the account is where to route a user who needs one — as
/// destination selections handed down as closures, not session reads.
///
/// ## 0.3.0: one screen list, two shells, and a destination that is presented
///
/// **The five surfaces are enumerated once.** `IOSSurface.browseable` is the
/// list, `destination(for:)` is the switch, and both the tab bar and the iPad
/// sidebar render from them. That is what makes "compact and regular show the
/// same app" a property of the composition rather than a rule two layouts have
/// to keep — and it is also the positive form of a guard this file used to need
/// as a ban. `IOSSurfaceGuardTests` refused the word `deviceInbox` anywhere
/// under `apps/ios`, because `AppDestination` had a case iOS could not draw and
/// a `TabView` handed a selection with no matching `.tag` renders an empty
/// screen. iOS draws it now, so the ban is gone; what replaces it is that the
/// selection binding below can only ever produce `IOSShellPlacement.backgroundRoute`,
/// which is a browseable surface's route by construction.
///
/// **`storedReceive` is presented, not selected.** Opening a stored link is
/// something the OS hands this app — a verified Universal Link, or a stored-file
/// row inside Account — rather than somewhere a person sets out to go, so it no
/// longer occupies one of five primary tabs. `IOSShellModel` keeps the
/// browseable surface underneath it, which is what makes dismissing the sheet
/// return the user to where they actually were rather than to whichever tab
/// happens to be first.
///
/// ## What this file still owns, and why each has to be here
///
///  1. **The selection is app-scoped**, in `AppNavigationModel`. An unsolicited
///     nearby session has to be able to select the LAN Transfer surface from
///     outside the view tree — it is admitted on a socket's queue, with no view
///     involved — and a `@State` is reset whenever SwiftUI rebuilds that tree.
///  2. **It reconciles `TransferPresence` when both models go idle.** Ownership
///     outlives a transfer on purpose, so the one fact that can make it stale is
///     that there is no session left at all — and the surface that claimed it
///     may be the one SwiftUI has torn down.
///  3. **The one Universal Link subscription.** A link the OS delivers arrives
///     for a surface that is not on screen; a handler inside a destination is
///     absent for exactly the case that matters. It decides nothing:
///     `AppDeepLinkCoordinator` owns where a link goes and what it may
///     overwrite, and that object lives where a test can drive it.
///  4. **Showing a shared draft the app loaded on its own.** The send model
///     loads a single newly shared draft into an empty Send screen; this only
///     decides whether the Send tab may also come forward, and
///     `SharedDraftArrivalNavigation` makes that decision — never over a link
///     or a tab choice made since the app was last in the background.
struct RootView: View {
    @EnvironmentObject private var session: AccountSession
    /// The ONE account-adjacent fact this file learns, and it is not who is
    /// signed in: whether a sign-out's network revocation is currently running.
    ///
    /// That distinction is the whole reason this does not break the rule above.
    /// A gate on `session.state` would decide which surfaces exist from whether
    /// somebody has an account, which is what the shell's structure exists to
    /// avoid. This is a transient operation — it goes up when a revocation
    /// starts and comes down when it ends, signed in or not — and while it is up
    /// the bearer is either already dead server-side or being killed, so an
    /// action on ANY surface would be spent against a credential that is going
    /// away.
    @EnvironmentObject private var signOut: AccountSignOutCoordinator
    @ObservedObject var download: CloudDownloadModel
    @ObservedObject var upload: CloudUploadModel
    @ObservedObject var send: SendSelectionModel
    @State private var chooseShareDestination = false
    /// The receive half of the Device Inbox, and the send half. Passed through
    /// for the same reason every other model here is: this file renders none of
    /// it and decides none of it.
    @ObservedObject var inbox: InboxController
    @ObservedObject var deliveries: InboxSendModel
    // The direct half's app-scoped owners, passed through rather than read:
    // this file renders none of their state and decides none of it. The four
    // that both transfer surfaces share are handed to BOTH — one set of models,
    // one set of security scopes, one answer to files-or-text.
    @ObservedObject var direct: RealtimeSessionModel
    @ObservedObject var directText: RealtimeTextSessionModel
    @ObservedObject var directSelection: DirectSendSelection
    @ObservedObject var directModes: DirectModeSelection
    @ObservedObject var foreground: ForegroundSessionCoordinator
    @ObservedObject var discovery: LanDiscoveryModel
    @ObservedObject var nearbyReceive: NearbyReceiveModel
    @ObservedObject var residency: NearbyResidencyCoordinator
    /// The same-network `link/1` and its own post-connect file selection. Both
    /// go to LAN Transfer alone: this link observes the code-less room and
    /// cannot watch a code, so Cross-network Transfer has its own below.
    @ObservedObject var link: LinkWorkspaceModel
    @ObservedObject var linkSelection: DirectSendSelection
    /// The Cross-network module and its workspace's own picker. They go to
    /// Cross-network alone, for the mirror of the reason above.
    @ObservedObject var crossNetwork: TransferModule
    @ObservedObject var crossNetworkSelection: DirectSendSelection
    @ObservedObject var navigation: AppNavigationModel
    /// Which surface is drawn and which is presented over it, derived from the
    /// one selection above. App-scoped so "where the user was before the link"
    /// survives the rebuild that presenting a sheet causes.
    @ObservedObject var shell: IOSShellModel
    @ObservedObject var presence: TransferPresence
    // Routing only. This file renders neither: it observes the one place a
    // verified link arrives and hands it straight to the coordinator that
    // decides what it may touch.
    @ObservedObject var deepLinks: AppDeepLinkRouter
    @ObservedObject var deepLinkRouting: AppDeepLinkCoordinator
    /// A `@State` on purpose, and the reset that rule 1 warns about is the
    /// safe direction here: a rebuilt tree starts from zero, any real selection
    /// has already moved the counter past it, and the tab then stays put.
    @State private var arrivalNavigation = SharedDraftArrivalNavigation()

    /// Which shell to draw.
    ///
    /// **The size class, not the idiom.** A `UIDevice.userInterfaceIdiom` check
    /// would give an iPad in a narrow Split View or a Slide Over the sidebar it
    /// has no room for, and would give the iPhone-sized layout to nothing at
    /// all. The size class is the platform's own answer to "is there room for a
    /// second column", it changes live as the user resizes, and it is what makes
    /// a full-width iPad and a compact one two layouts of one app rather than
    /// two apps.
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        shellBody
            // Acceptance diagnostics only, and absent from every other launch:
            // `NavigationTrace.shared` is nil unless a Debug build was launched
            // with BOTH the UI-testing flag and the trace flag, and then this
            // builds nothing. See `NavigationTrace` for what it may record.
            .background(alignment: .topLeading) { navigationTraceProbe }
            // Applied to the shell itself, so it reaches every control on every
            // surface AND the tab bar or sidebar — a surface the user could
            // still switch to would be a surface they could still act in. It is
            // the one place this rule lives; no individual screen repeats it.
            .disabled(signOut.isSigningOut)
            // Said out loud, not merely enforced. A shell that stops responding
            // with no explanation reads as the app having hung, and a bare
            // `ProgressView()` reads as nothing at all to VoiceOver. The overlay
            // is deliberately outside the `.disabled` chain's meaning — it
            // states what the app is waiting for, and it goes away when the call
            // does.
            .overlay {
                if signOut.isSigningOut {
                    ProgressView { Text(L10n.t(.accountSigningOut)) }
                        .padding(Metrics.section)
                        .background(.regularMaterial,
                                    in: RoundedRectangle(cornerRadius: Metrics.corner,
                                                         style: .continuous))
                }
            }
            // The one non-browseable surface, over whichever browseable one the
            // user was on. `isPresented` is derived from the placement rather
            // than held here, so a link arriving from outside the view tree
            // raises it — the case a `@State` flag would miss entirely.
            .sheet(isPresented: isPresentingStoredReceive) {
                storedReceive
            }
            // **A nearby device is asking to connect (A23), and the user is on
            // another tab.** App-wide because the ask has a deadline and
            // arrives from outside the view tree; LAN Transfer draws the same
            // question as a card at the top of its own screen instead. Nothing
            // has connected, claimed a tab or navigated yet — Accept does all
            // three through the app's one admission gate; Decline answers no.
            .alert(Text(incomingAskTitle), isPresented: presentsIncomingAsk,
                   presenting: link.inboundAsk) { _ in
                Button(L10n.t(.nearbyIncomingAccept)) { link.acceptInboundAsk() }
                Button(L10n.t(.nearbyIncomingDecline), role: .cancel) {
                    link.declineInboundAsk()
                }
            } message: { _ in
                Text(incomingAskMessage)
            }
            // Launch restore. This is the ONE call site, which is what the
            // surface guard checks — not that it runs once. SwiftUI decides when
            // a view's task runs, and a rebuilt root or a re-created scene can
            // start it again; no Info.plist key makes that impossible. Safety
            // comes from the session instead: it is App-scoped, so every
            // invocation reaches the same object, and `restore()` is re-entrant
            // — early-returning on a live account or an in-flight sign-in,
            // refreshing rather than cold-starting when a token is held, and
            // guarding every post-await write on its operation generation.
            .task { await session.restore() }
            // A link the OS handed this app. `AppDeepLinkRouter` has already
            // refused anything that is not a relayium.com link this app can
            // serve, so what arrives is one of exactly two shapes — and
            // everything that happens to it is the shared coordinator's. In
            // particular this file does not decide whether the link may
            // overwrite a transfer that is running; that is the whole reason the
            // coordinator exists.
            .onReceive(deepLinks.$pending.compactMap { $0 }) { link in
                deepLinkRouting.deliver(link)
                // Consumed one turn later, and BOTH halves of that are
                // load-bearing.
                //
                // Deferred, because `@Published` emits in `willSet`: this
                // handler runs before the router has stored the link, so a
                // `consume()` from here is overwritten by the very assignment
                // that delivered it — leaving the router holding a link that
                // `Published` then replays to the next subscriber, which is a
                // re-resolve of a download the user may already have saved.
                // `AppDeepLinkTests` pins that ordering.
                //
                // And EXPECTED, because that deferral is real time: a second
                // link can land inside it, and a bare `consume()` would throw
                // away a link this subscription has never seen and `Published`
                // will not re-emit.
                Task { @MainActor in deepLinks.consume(link) }
            }
            // After the link subscription, so a link and an arrival reported
            // in the same turn are seen in that order. Loading happened in the
            // model already; this is only whether the user is moved to it.
            .onReceive(send.arrivalSignals) { signal in
                if arrivalNavigation.handle(signal,
                                            selectionWrites: navigation.selectionWrites,
                                            current: navigation.selection,
                                            linkPending: deepLinks.pending != nil) {
                    navigation.select(.storedSend)
                    chooseShareDestination = send.adoptedDraft != nil
                }
            }
            .confirmationDialog(L10n.t(.inboxChooseTarget), isPresented: $chooseShareDestination) {
                Button(L10n.t(.tabDeviceInbox)) {
                    guard send.adoptedDraft != nil else { return }
                    deliveries.focusPeer(nil)
                    navigation.select(.deviceInbox)
                }
                Button(L10n.t(.navStoredSend)) { navigation.select(.storedSend) }
                Button(L10n.t(.commonCancel), role: .cancel) {}
            }
    }

    // MARK: - a nearby device is asking (A23)

    /// Up while an ask is pending and LAN Transfer is not the surface drawn.
    /// The setter is inert on purpose: the prompt goes away when the MODEL
    /// says the ask is answered, withdrawn or timed out — never merely because
    /// the alert was dismissed.
    private var presentsIncomingAsk: Binding<Bool> {
        Binding(get: { link.inboundAsk != nil && shell.placement.background != .lanTransfer },
                set: { _ in })
    }

    private var incomingAskTitle: String {
        L10n.t(.nearbyIncomingTitle, [L10n.token(link.inboundAsk?.peerLabel ?? "")])
    }

    private var incomingAskMessage: String {
        let detail = L10n.t(.nearbyIncomingDetail)
        guard link.inboundAskDiscardsLocalText else { return detail }
        return detail + "\n\n" + L10n.t(.nearbyIncomingDiscardsText)
    }

    // MARK: - the two shells, over one list of surfaces

    @ViewBuilder
    private var shellBody: some View {
        if horizontalSizeClass == .regular {
            splitShell
        } else {
            tabShell
        }
    }

    /// iPhone, and an iPad that is not at full width: five tabs.
    ///
    /// `ForEach` over `IOSSurface.browseable` rather than five written-out tabs,
    /// so the tab bar and the sidebar cannot list different things or list them
    /// in a different order. Each tab's `.tag` is that surface's route, and the
    /// selection binding can only ever produce a browseable route — which is
    /// what makes "a selection with no matching tag" unreachable rather than
    /// merely avoided.
    private var tabShell: some View {
        TabView(selection: surfaceSelection) {
            ForEach(IOSSurface.browseable, id: \.self) { surface in
                destination(for: surface)
                    // Addressed by the surface's own raw value, exactly as the
                    // sidebar row and the detail column below are. Acceptance
                    // used to reach these tabs by their rendered copy, which is
                    // why a batch that renamed one destination and removed
                    // another compiled, built for testing, and then failed at
                    // runtime waiting for a tab that no longer exists. An
                    // identifier is the same string on both shells and in both
                    // languages, so a copy change stops being able to break
                    // navigation that has nothing to do with copy.
                    //
                    // iOS 18 exposes this identifier on the SELECTED tab's bar
                    // button only (iOS 26 exposes all of them), so acceptance
                    // falls back to the `browseable` ORDER for unselected tabs
                    // — reordering this list moves both halves together, but
                    // `Shell.browseable` in the UI-test target must follow.
                    .tabItem {
                        Label(title(for: surface), systemImage: surface.symbol)
                            .accessibilityIdentifier("tab-\(surface.rawValue)")
                    }
                    .tag(surface.route)
            }
        }
    }

    /// A full-width iPad: a sidebar and a detail column.
    ///
    /// It renders the SAME `destination(for:)` the tab bar does — one app in two
    /// layouts, not two implementations.
    ///
    /// **The sidebar names the destinations; the screen it opens explains the
    /// one you are on.** For one round every row printed its full explanatory
    /// sentence under its title — five sentences, up to three wrapped lines
    /// each, four of them about screens the reader was not looking at. Two of
    /// them run past a hundred characters, and at the accessibility content
    /// sizes this app supports the five rows stopped fitting the column at all.
    /// It is also the exact defect the macOS sidebar removed a round earlier
    /// (`SidebarView`'s own comment is the argument), reintroduced on the other
    /// platform.
    ///
    /// **Nothing was lost to anyone.** Every row still carries the complete
    /// sentence as its `accessibilityHint`, so VoiceOver reads exactly what it
    /// read before; and every destination states its own purpose in its detail
    /// column, which is where the reader who selected it is looking.
    ///
    /// `.balanced` rather than `.prominentDetail`: the destinations here are
    /// full working surfaces rather than a reading pane over a list, so the
    /// sidebar is not something to push out of the way.
    @State private var columns = NavigationSplitViewVisibility.all

    private var splitShell: some View {
        NavigationSplitView(columnVisibility: $columns) {
            List(selection: sidebarSelection) {
                ForEach(IOSSurface.browseable, id: \.self) { surface in
                    sidebarRow(surface)
                }
            }
            // The brand is the visible title; the destination description is for VoiceOver.
            .navigationTitle(Text(verbatim: "Relayium"))
            .accessibilityLabel(L10n.t(.navA11ySections))
            .accessibilityIdentifier("sidebar")
        } detail: {
            destination(for: shell.placement.background)
                // Keyed on the SURFACE, so acceptance observes the detail column
                // itself rather than mistaking an identically titled sidebar row
                // for proof that a destination rendered.
                .accessibilityIdentifier("destination-\(shell.placement.background.rawValue)")
        }
        .navigationSplitViewStyle(.balanced)
        .onChange(of: shell.placement.background) { surface in
            columns = surface == .deviceInbox ? .detailOnly : .automatic
        }
    }

    /// A name, its symbol, and its selection. Nothing else.
    ///
    /// **No live-session marker, and its absence is a decision rather than an
    /// oversight.** The macOS sidebar carries one, and it was the obvious thing
    /// to bring across — but it cannot be brought across honestly here, for two
    /// separate reasons:
    ///
    ///  1. **This file may not know.** A truthful marker needs BOTH ownership
    ///     and activity (ownership alone keeps announcing "a transfer is running
    ///     here" over a completed one, which is the exact defect macOS recorded)
    ///     — and activity means reading `direct.isBusy`.
    ///     `IOSSurfaceGuardTests.testTheLinkPathNeitherJoinsNorDownloads` bans
    ///     this file from reading a transfer model at all, because it is also
    ///     the file that receives every Universal Link and holds every model
    ///     that link touches. A cosmetic badge is not worth widening that.
    ///  2. **It would split the two layouts.** The iPhone tab bar has no marker
    ///     and cannot easily have one, so a sidebar-only badge would make the
    ///     regular and compact shells disagree about the same app — which is the
    ///     one property `IOSSurface.browseable` and `destination(for:)` exist to
    ///     hold.
    ///
    /// The fact itself is not lost: the destination that owns a session draws
    /// it, and `TransferPresence` puts a "the session is on the other surface"
    /// card with a button on the one that does not.
    private func sidebarRow(_ surface: IOSSurface) -> some View {
        Label {
            Text(title(for: surface))
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: surface.symbol)
                // Decorative, and hidden for the reason the conversation rows'
                // chevron is: the glyph repeats what the title beside it already
                // says, and an `Image(systemName:)` with nothing else to go on
                // is announced by its SYMBOL NAME. The first iPad run of this
                // shell found a sidebar whose rows read "number.circle" and
                // "link.badge.plus" aloud.
                .accessibilityHidden(true)
        }
        .tag(surface.route)
        // **One element per row, not three.**
        //
        // Without this the row published its icon, its title and its subtitle as
        // three separate accessibility elements — so a VoiceOver user swiping
        // the sidebar met each destination three times, and automation
        // addressing the row by identifier resolved whichever of the three came
        // first. `.combine` makes the row what it looks like: one thing, whose
        // spoken name is its title followed by what it does.
        .accessibilityElement(children: .combine)
        // The purpose sentence, kept where a VoiceOver user still hears it
        // before opening the destination — the same reason the macOS sidebar's
        // subtitles are its hints, and the reason dropping the visible second
        // line costs a browsing reader nothing.
        .accessibilityHint(subtitle(for: surface))
        .accessibilityIdentifier("sidebar-\(surface.rawValue)")
    }

    // MARK: - one screen list

    /// The five browseable screens.
    ///
    /// **No `default`**: a sixth browseable surface is a compile error here
    /// rather than a tab or a sidebar row that opens nothing. `storedReceive` is
    /// listed and draws the same screen the sheet does, because a `switch` over
    /// `IOSSurface` must be total — and if a future change ever makes it
    /// browseable, that arm is already honest rather than empty.
    @ViewBuilder
    private func destination(for surface: IOSSurface) -> some View {
        switch surface {
        case .lanTransfer:
            NearbyView(file: direct, text: directText,
                       selection: directSelection, modes: directModes,
                       foreground: foreground, presence: presence,
                       discovery: discovery, receive: nearbyReceive,
                       residency: residency,
                       link: link, linkSelection: linkSelection,
                       onShowSession: { navigation.select($0) })
        case .crossNetworkTransfer:
            DirectView(module: crossNetwork, selection: crossNetworkSelection,
                       receiving: direct, foreground: foreground,
                       // Two destination selections, and neither is a session
                       // read. The first is the honest route for a large file —
                       // a live transfer needs both devices open, a stored link
                       // does not — and the second is where a user who needs an
                       // account goes.
                       onOpenSend: { navigation.select(.storedSend) },
                       onOpenAccount: { navigation.select(.account) })
        case .storedSend:
            SendView(upload: upload, selection: send,
                     onOpenAccount: { navigation.select(.account) })
        case .deviceInbox:
            DeviceInboxView(inbox: inbox, deliveries: deliveries, library: deliveries.library, shared: send,
                            onOpenAccount: { navigation.select(.account) })
        case .account:
            AccountTab(onOpenStoredLink: { deepLinkRouting.deliverStoredLink($0) })
        case .storedReceive:
            ReceiveView(model: download)
        }
    }

    /// The stored-link screen, presented over whatever the user was on.
    ///
    /// It carries an explicit dismissal rather than relying on the swipe alone:
    /// a sheet that can only be dismissed by a gesture is a sheet a VoiceOver
    /// user cannot leave. Dismissing goes through `navigation.select`, like every
    /// other navigation event in this app, so there is still exactly one
    /// authority for where the user is — `IOSShellModel` reads that selection
    /// and never writes it.
    private var storedReceive: some View {
        ReceiveView(model: download,
                    onDismiss: { navigation.select(shell.placement.backgroundRoute) })
    }

    // MARK: - bindings, and why they cannot produce an untaggable selection

    /// The tab bar's selection.
    ///
    /// **Reads the placement, writes the navigation model.** Reading
    /// `navigation.selection` directly would hand the `TabView` `.storedReceive`
    /// the moment a link arrived — a selection with no matching `.tag`, which
    /// renders an empty screen behind the sheet and leaves the user on it after
    /// dismissing. Reading `backgroundRoute` cannot: it is a browseable
    /// surface's route by construction.
    private var surfaceSelection: Binding<AppDestination> {
        Binding(get: { shell.placement.backgroundRoute },
                set: { next in
                    // Inert unless the acceptance trace is on; the write itself
                    // is the same single `select` either way.
                    NavigationTrace.shared?.record("tab-before", requested: next,
                                                   navigation: navigation, shell: shell)
                    navigation.select(next)
                    NavigationTrace.shared?.record("tab-after", requested: next,
                                                   navigation: navigation, shell: shell)
                })
    }

    /// The sidebar's selection. The same binding as the tab bar's, made optional
    /// because `List(selection:)` is — and a nil write (the user deselecting) is
    /// deliberately ignored rather than treated as a navigation event, because
    /// there is no "no destination" state for the detail column to draw.
    private var sidebarSelection: Binding<AppDestination?> {
        Binding(get: { shell.placement.backgroundRoute },
                set: {
                    guard let next = $0 else { return }
                    NavigationTrace.shared?.record("side-before", requested: next,
                                                   navigation: navigation, shell: shell)
                    navigation.select(next)
                    NavigationTrace.shared?.record("side-after", requested: next,
                                                   navigation: navigation, shell: shell)
                })
    }

    /// Whether the stored-link screen is up.
    ///
    /// Derived rather than stored, so a link arriving from outside the view tree
    /// raises it. The setter handles the swipe-to-dismiss the sheet does on its
    /// own: SwiftUI writes `false`, and the selection has to follow, or the
    /// navigation model would still say `.storedReceive` while nothing showed it
    /// — and the next link would then be a no-op change that raises nothing.
    private var isPresentingStoredReceive: Binding<Bool> {
        Binding(get: { shell.placement.presented != nil },
                set: { presented in
                    guard !presented else { return }
                    navigation.select(shell.placement.backgroundRoute)
                })
    }

    // MARK: - opt-in acceptance trace

    /// The trace's only on-screen footprint: one 1-point, non-hit-testable
    /// accessibility element in the top-leading corner, behind the shell. It
    /// exists only while `NavigationTrace.shared` does, so every ordinary
    /// launch — Release, the app run by hand, every other UI test — builds
    /// nothing here at all.
    @ViewBuilder
    private var navigationTraceProbe: some View {
        if let trace = NavigationTrace.shared {
            NavigationTraceProbe(trace: trace)
                .onAppear { trace.attach(navigation: navigation, shell: shell) }
        }
    }

    // MARK: - what each surface is called

    /// The tab item and sidebar row title.
    ///
    /// `storedReceive` answers with its own screen title. It is not browseable,
    /// so nothing renders this for it today; it is here because the `switch` is
    /// total and an arm returning an empty string would be a blank row if that
    /// ever changed.
    private func title(for surface: IOSSurface) -> String {
        switch surface {
        case .lanTransfer:          return L10n.t(.navNearby)
        case .crossNetworkTransfer: return L10n.t(.navCrossNetworkShort)
        case .storedSend:           return L10n.t(.navStoredSend)
        case .deviceInbox:          return L10n.t(.tabDeviceInbox)
        case .account:              return L10n.t(.tabAccount)
        case .storedReceive:        return L10n.t(.navStoredReceive)
        }
    }

    /// The sidebar row's second line, and its accessibility hint.
    ///
    /// Three of these are the macOS sidebar's own subtitles, unchanged, because
    /// they name platform-neutral facts — an account, a network, both sides
    /// online. The Device Inbox has its own: the macOS one promises *a folder
    /// you choose* and *works with the window closed*, and neither is true here.
    private func subtitle(for surface: IOSSurface) -> String {
        switch surface {
        case .lanTransfer:          return L10n.t(.navLanTransferSubtitle)
        case .crossNetworkTransfer: return L10n.t(.navCrossNetworkSubtitle)
        case .storedSend:           return L10n.t(.navStoredSendSubtitle)
        case .deviceInbox:          return L10n.t(.navIOSDeviceInboxSubtitle)
        case .account:              return L10n.t(.navAccountSubtitle)
        case .storedReceive:        return L10n.t(.navStoredReceive)
        }
    }
}

// MARK: - opt-in acceptance navigation trace

/// A bounded record of navigation writes, for one acceptance case that needs to
/// see whether a tab tap reached the selection setter at all.
///
/// **What it may contain, and nothing else:** route and surface names, the
/// navigation model's `selectionWrites` counter, and the shell placement's
/// background and presented surfaces. No account, token, file, link, peer or
/// content value is read, so none can be recorded. It is not a log: the app
/// layer does not log (`IOSSurfaceGuardTests`), and nothing here writes to one.
/// The only way out is the accessibility value of `NavigationTraceProbe`, which
/// the UI-test helper reads and attaches to its own result.
///
/// **When it exists:** a Debug build, launched with `--relayium-ui-testing` AND
/// `--relayium-ui-testing-navigation-trace`. Either flag alone resolves `shared`
/// to nil, and every call site is `shared?.…`. A Release build compiles the
/// argument check out and resolves `shared` to nil unconditionally; the two
/// string constants remain, unread.
///
/// It decides nothing: it never writes the selection and never gates or
/// rejects a write, and the root view does not observe it — only the 1-point
/// probe does — so recording does not re-render the shell. It is not free of
/// timing effects when ON: each setter records synchronously before and after
/// its one `select`, two extra subscribers run on every selection and
/// placement change, and the probe re-renders as entries arrive. When OFF
/// (`shared` nil) each setter only evaluates a nil optional twice and the
/// background builds no view.
@MainActor
final class NavigationTrace: ObservableObject {
    // nonlocalized: a test-only launch argument; only a Debug build reads it
    static let argument = "--relayium-ui-testing-navigation-trace"
    // nonlocalized: an accessibility identifier only acceptance reads
    static let identifier = "relayium-navigation-trace"
    /// In memory: oldest entries are dropped beyond this. The exported value
    /// is bounded separately, by `NavigationTraceSummary.budget`.
    static let capacity = 32

    static let shared: NavigationTrace? = {
        #if DEBUG
        guard UITestMode.isActive,
              ProcessInfo.processInfo.arguments.contains(argument) else { return nil }
        return NavigationTrace()
        #else
        return nil
        #endif
    }()

    @Published private(set) var entries: [String] = []
    private var sequence = 0
    private var attached = false
    private var subscriptions: Set<AnyCancellable> = []

    private init() {}

    /// Observe later selection and placement changes as well as the writes the
    /// bindings report. Idempotent: a rebuilt root re-appears and must not
    /// subscribe twice.
    func attach(navigation: AppNavigationModel, shell: IOSShellModel) {
        guard !attached else { return }
        attached = true
        append("attach", requested: nil, navigation: navigation, shell: shell)
        // `@Published` emits in `willSet`, so the emitted value is the NEW one
        // while the model still holds the old; both are recorded.
        navigation.$selection
            .sink { [weak self, weak navigation, weak shell] next in
                guard let self, let navigation, let shell else { return }
                self.append("sel-will", requested: next,
                            navigation: navigation, shell: shell)
            }
            .store(in: &subscriptions)
        shell.$placement
            .sink { [weak self, weak navigation] next in
                guard let self, let navigation else { return }
                self.append("plc-will", requested: nil, navigation: navigation,
                            placement: next)
            }
            .store(in: &subscriptions)
    }

    func record(_ event: String, requested: AppDestination,
                navigation: AppNavigationModel, shell: IOSShellModel) {
        append(event, requested: requested, navigation: navigation, shell: shell)
    }

    /// What the probe exports: newest entries first, whole entries only, within
    /// `NavigationTraceSummary.budget` characters. A real iOS 26.5 readback
    /// of the oldest-first r3 join returned the same 512-character PREFIX at
    /// every phase — boot events only, never a tab write — so the export is
    /// both bounded below that and ordered so a cut can only lose the oldest.
    var summary: String {
        NavigationTraceSummary.render(newestLast: entries, total: sequence)
    }

    private func append(_ event: String, requested: AppDestination?,
                        navigation: AppNavigationModel, shell: IOSShellModel) {
        append(event, requested: requested, navigation: navigation,
               placement: shell.placement)
    }

    private func append(_ event: String, requested: AppDestination?,
                        navigation: AppNavigationModel, placement: IOSShellPlacement) {
        sequence += 1
        // Short keys so more whole entries fit the export budget:
        // r = requested route, s = navigation.selection, w = selectionWrites,
        // bg / pr = the shell placement's background / presented surface.
        let entry = "#\(sequence) \(event)"
            + " r=\(requested?.rawValue ?? "-")"
            + " s=\(navigation.selection.rawValue)"
            + " w=\(navigation.selectionWrites)"
            + " bg=\(placement.background.rawValue)"
            + " pr=\(placement.presented?.rawValue ?? "-")"
        entries.append(entry)
        if entries.count > Self.capacity {
            entries.removeFirst(entries.count - Self.capacity)
        }
    }
}

/// The trace's export format, kept free of any app type so it can be compiled
/// and exercised on its own.
///
/// Output: `n=<total> newest-first: <newest> | <older> | … | +<k> older
/// omitted`. Entries are taken newest first and only ever whole; the marker
/// appears whenever anything — including entries already dropped from the
/// in-memory ring — is not shown, and its length is reserved before an entry
/// is admitted, so the result never exceeds `budget`.
enum NavigationTraceSummary {
    /// Comfortably below the 512 characters a real readback returned.
    static let budget = 480

    static func render(newestLast entries: [String], total: Int,
                       budget: Int = budget) -> String {
        let header = "n=\(total) newest-first:"
        func marker(_ omitted: Int) -> String {
            // nonlocalized: acceptance-only diagnostic marker, never shown to a user
            omitted > 0 ? " | +\(omitted) older omitted" : ""
        }
        var shown: [String] = []
        var used = header.count
        for entry in entries.reversed() {
            let cost = 1 + (shown.isEmpty ? 0 : 2) + entry.count
            let omittedAfter = total - (shown.count + 1)
            if used + cost + marker(omittedAfter).count > budget { break }
            shown.append(entry)
            used += cost
        }
        let body = shown.isEmpty ? "" : " " + shown.joined(separator: " | ")
        return header + body + marker(total - shown.count)
    }
}

/// The trace's one accessibility element. Not hit-testable, one point square,
/// and drawn as `Color.clear` behind the shell, so it takes no touch, covers no
/// control and moves no layout.
private struct NavigationTraceProbe: View {
    @ObservedObject var trace: NavigationTrace

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .allowsHitTesting(false)
            .accessibilityElement()
            .accessibilityIdentifier(NavigationTrace.identifier)
            .accessibilityValue(trace.summary)
    }
}
