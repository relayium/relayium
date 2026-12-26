import Foundation
import RelayiumKit
import RelayiumShareKit

/// Why a nearby transfer could not be started, before any connection exists.
public enum NearbyError: Error, Equatable {
    /// A device was picked, but the room socket the roster came from is gone —
    /// discovery was stopped, or the signalling connection dropped in between.
    case notScanning
    /// The connection was built and the offer was sent, but the chosen device
    /// never answered.
    case noAnswer
}

/// One OTHER device in the same-network rendezvous room.
public struct NearbyDevice: Identifiable, Equatable {
    /// The signalling peer id. Selection, signalling and the connection are
    /// bound to this and never to the name: names are peer-supplied, arbitrary,
    /// and duplicated across devices as a matter of course (two Macs both
    /// called "MacBook Pro" is the normal case, not the attack).
    public let id: String
    /// What the peer called itself, sanitized for display. A label, never an
    /// identity and never a key.
    public let name: String
    /// `name`, plus a short id fragment when another device in the room is
    /// showing the same name, so two identical labels are still tellable apart
    /// before the user picks one.
    public let label: String
    /// Whether this peer announced exact `link/1`.
    ///
    /// A CAPABILITY, never an identity and never a security input. The
    /// signalling relay sees every roster frame and can strip this (link mode is
    /// denied) or forge it (we offer a link to a peer that cannot answer — also
    /// only a denial). It can never put plaintext on the wire, because the
    /// session keys are derived through commit/reveal rather than negotiated
    /// from an announcement. Treat it as "what this peer says it can do", which
    /// is exactly what it is worth.
    public let supportsLink: Bool
    /// Whether this peer announced exact `text/1`.
    ///
    /// Carried for exactly one reason, and it is a connect-first reason: the
    /// screen no longer asks the user which legacy generation a peer that cannot
    /// speak `link/1` should get, so the answer has to come from the peer's own
    /// announcement at the moment Connect is pressed. `LegacyLane.mode` is what
    /// reads it; `LinkWorkspaceModel` reads the identical fact out of a pairing
    /// room's registry.
    ///
    /// The same hint caveat as `supportsLink` applies in full, and with the same
    /// bound: a relay that strips or forges this can only push the connection
    /// onto the other legacy lane, where a mismatch reaches a truthful terminal
    /// state. It is never a key input and never an identity.
    public let announcesLegacyText: Bool

    public init(id: String, name: String, label: String,
                supportsLink: Bool = false,
                announcesLegacyText: Bool = false) {
        self.id = id
        self.name = name
        self.label = label
        self.supportsLink = supportsLink
        self.announcesLegacyText = announcesLegacyText
    }
}

public enum LanDiscoveryState: Equatable {
    /// Not resident: the app is tearing down, or nothing has started it yet.
    case off
    /// The user turned receiving off. Truthful and sticky — nothing reconnects
    /// until they turn it back on.
    case paused
    /// Socket opening/open, no `welcome` yet — the roster cannot be trusted to
    /// exclude us, so nothing is listed.
    case connecting
    /// Joined the room: the roster is meaningful, though possibly empty.
    case joined
    /// The socket dropped and a bounded-backoff retry is scheduled. Not a
    /// terminal state: a resident app that stops retrying is an app that is
    /// silently no longer reachable.
    case reconnecting(String)
}

/// A signalling client whose transport has been BUILT but not yet ARMED, plus
/// the one call that arms it.
///
/// The split exists for exactly one ordering: `LanDiscoveryModel.openSocket`
/// installs `onSelfId`/`onPeers`/`onClose`, the capability listener and the
/// room observers on the client it is handed, and only a transport armed AFTER
/// all of that can guarantee its first edges land in installed handlers. A
/// factory that returns an already-live client leaves a window in which a
/// synchronously-ready transport (the local link with a peer already on it)
/// delivers `welcome`, the roster and the capability credit into nil handlers —
/// frames nothing re-sends.
///
/// `activate` is called exactly once, by the model, when installation is done.
/// A connection that needs no arming step (the hub's WebSocket, every existing
/// test double) uses a no-op.
public struct PreparedNearbyConnection {
    public let client: SignalingClient
    public let activate: () -> Void

    public init(client: SignalingClient, activate: @escaping () -> Void) {
        self.client = client
        self.activate = activate
    }
}

/// One discovery source owns the list at a time.
public enum NearbyDiscoveryMode: String, Sendable {
    case server
    case localNetwork
}

/// Notified when the room socket is replaced or lost.
///
/// The reason this is a protocol rather than the discovery model simply owning
/// the listener: reconnecting mints a *new* `SignalingClient` (and a new peer
/// id), so anything subscribed to inbound signals has to re-subscribe on every
/// socket. Handing that responsibility to an observer keeps the roster model
/// ignorant of what receiving is, and keeps exactly one socket in the room.
@MainActor
public protocol NearbyRoomObserver: AnyObject {
    /// A new socket is live. Any subscription to the previous one is already
    /// invalid; register again on this one.
    func roomDidConnect(_ signaling: SignalingClient)
    func roomDidConnect(_ signaling: SignalingClient, mode: NearbyDiscoveryMode)
    /// The socket is gone — dropped, paused or stopped.
    func roomDidDisconnect()
    /// The room's OTHER devices, as this model currently lists them.
    ///
    /// Representative presence, not physical-link authority: a device can leave
    /// this list because a handoff moved its advertised id to another of its
    /// connections. An observer may withdraw an ask to an id that vanished; it
    /// must not tear down a session on one.
    func roomRosterChanged(peerIds: Set<String>)
    /// The hub said one peer's signalling connection actually closed.
    ///
    /// The one signal that IS definitive permission to end what is bound to that
    /// id. Deliberately separate from the roster for exactly that reason.
    func roomPeerLeft(_ peerId: String)
}

public extension NearbyRoomObserver {
    func roomDidConnect(_ signaling: SignalingClient, mode: NearbyDiscoveryMode) {
        roomDidConnect(signaling)
    }

    /// Defaulted, because the observer this protocol was written for — the
    /// background-receive listener — has no use for either: it answers offers
    /// and owns no per-peer lifecycle. Only the link router does.
    func roomRosterChanged(peerIds: Set<String>) {}
    func roomPeerLeft(_ peerId: String) {}
}

/// Turns a raw room roster into the list the user picks from.
///
/// Pure and public because the rules that matter are here, and every one of
/// them is a way this feature can go wrong: excluding ourselves by id, never
/// inheriting the hub's ordering, and disambiguating duplicate names.
public func nearbyDevices(roster: [Peer],
                          selfId: String,
                          supportsLink: (String) -> Bool = { _ in false },
                          announcesLegacyText: (String) -> Bool = { _ in false }) -> [NearbyDevice] {
    // The hub broadcasts the WHOLE room to every member, us included
    // (server/internal/signal/hub.go's broadcastRoster). Before `welcome`
    // there is no way to tell which entry is ours, so nothing is offered at
    // all rather than offering the user their own Mac to send to.
    guard !selfId.isEmpty else { return [] }

    var seen: Set<String> = []
    var unique: [(id: String, name: String)] = []
    for peer in roster where peer.id != selfId && !peer.id.isEmpty {
        guard seen.insert(peer.id).inserted else { continue }
        // Peer-supplied text rendered in our UI: strip bidi overrides and
        // control characters, the same treatment incoming file names get, so a
        // device cannot dress its name up as another one.
        let cleaned = safeDisplayName(peer.name)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        unique.append((peer.id, cleaned.isEmpty ? L10n.t(.nearbyUnnamedDevice) : cleaned))
    }

    var nameCounts: [String: Int] = [:]
    for device in unique { nameCounts[device.name, default: 0] += 1 }

    // The hub builds the roster by ranging a Go map, so its order differs
    // between broadcasts. Sorting is what stops the list from reshuffling
    // under the pointer between two roster frames — which, with selection
    // bound to a row's position rather than its id, is how the wrong device
    // gets picked.
    return unique
        .sorted { ($0.name, $0.id) < ($1.name, $1.id) }
        .map { device in
            let ambiguous = (nameCounts[device.name] ?? 0) > 1
            return NearbyDevice(
                id: device.id,
                name: device.name,
                label: ambiguous ? "\(device.name) · \(shortPeerID(device.id))" : device.name,
                supportsLink: supportsLink(device.id),
                announcesLegacyText: announcesLegacyText(device.id)
            )
        }
}

/// Enough of a peer id to tell two same-named devices apart on screen without
/// putting a full opaque id in front of the user.
func shortPeerID(_ id: String) -> String { String(id.suffix(6)) }

/// Joins the same-network rendezvous room, keeps the roster the user picks
/// from, and keeps that one socket alive for as long as the app is resident.
///
/// This is NOT Bonjour/mDNS and does not look at the local network at all: it
/// joins the hub's code-less room, which the server keys by the public IP it
/// observes. Devices behind the same NAT therefore see each other — and so, in
/// principle, does anything else sharing that address, which is why nothing
/// here ever selects a peer on the user's behalf.
///
/// Residency is why this model, and not the pane, owns the lifecycle: the room
/// membership is what makes this Mac reachable, so it has to outlive the window
/// (`MenuBarExtra` keeps the process up) and it has to survive a dropped socket.
/// Exactly one socket exists at a time — two would put this Mac in the room
/// twice, under two peer ids, and every other device would see it as two
/// devices.
@MainActor
public final class LanDiscoveryModel: ObservableObject {
    @Published public private(set) var state: LanDiscoveryState = .off
    @Published public private(set) var devices: [NearbyDevice] = []
    /// The peer id the user picked, or nil. Only ever set by `select`.
    @Published public private(set) var selectedId: String?

    /// The name the CURRENT room socket announced this Mac under, or nil while
    /// there is no socket.
    ///
    /// Captured at socket open rather than derived on demand, because those two
    /// answers diverge in an ordinary way: the label is read once when the
    /// socket is built, so renaming the Mac in Sharing settings changes what
    /// `AppEnvironment.deviceName()` returns while every other device in the
    /// room still sees the old one. A surface that showed the live system name
    /// would be telling the user to look for something nobody else can see.
    ///
    /// Nil is a real answer and is rendered as "no socket", never as a blank
    /// name: `teardown()` clears it, so a paused, stopped or reconnecting room
    /// makes no claim about what this Mac is called anywhere.
    @Published public private(set) var announcedName: String?

    /// The live room socket. Handed to `RealtimeConnectionFactory.connectNearby`
    /// so a transfer reuses the very socket the roster came from — reconnecting
    /// would earn a new peer id and a roster the user never saw.
    ///
    /// Not `@Published`: it is wiring, not view state, and republishing it
    /// would only invalidate views that must not depend on it.
    public private(set) var client: SignalingClient?

    /// Re-subscribed on every socket. Weak: the observer (the receive model)
    /// outlives individual sockets and must not be kept alive by this one.
    public weak var observer: NearbyRoomObserver?

    /// Everything else that has to re-subscribe on every socket.
    ///
    /// A SECOND registry rather than turning `observer` into a list, and the
    /// asymmetry is deliberate: background receive is the one observer whose
    /// interceptor must keep its existing position in the socket's routing
    /// order, because that order decides which router sees a legacy offer
    /// first. Everything added here is registered strictly after it, so adding
    /// an observer cannot reorder a shipped path.
    ///
    /// Weak, for the same reason `observer` is: `LinkWorkspaceModel` outlives
    /// individual sockets and must not be kept alive by one. Entries whose
    /// observer has gone are dropped on the next room edge rather than in a
    /// timer — the list has at most a couple of entries for the life of the
    /// process, so there is nothing to reclaim eagerly.
    private var additionalObservers: [WeakRoomObserver] = []

    private struct WeakRoomObserver {
        weak var value: NearbyRoomObserver?
    }

    /// Observe every socket this model opens, from now on.
    ///
    /// Idempotent by identity: registering the same object twice would give it
    /// two subscriptions on one socket, and the second one's interceptor would
    /// see frames the first had already consumed.
    ///
    /// It does NOT retroactively announce the socket that is already open. A
    /// caller that registers mid-room is told about the room on the next
    /// `roomDidConnect`, which is the same contract `observer` has always had —
    /// and the app registers both before residency starts.
    public func addRoomObserver(_ observer: NearbyRoomObserver) {
        additionalObservers.removeAll { $0.value == nil }
        guard !additionalObservers.contains(where: { $0.value === observer }) else { return }
        additionalObservers.append(WeakRoomObserver(value: observer))
    }

    /// The one place both registries are announced to, in one fixed order.
    private func announceRoomConnected(_ socket: SignalingClient) {
        observer?.roomDidConnect(socket, mode: discoveryMode)
        additionalObservers.removeAll { $0.value == nil }
        for entry in additionalObservers { entry.value?.roomDidConnect(socket, mode: discoveryMode) }
    }

    private func announceRoomDisconnected() {
        observer?.roomDidDisconnect()
        additionalObservers.removeAll { $0.value == nil }
        for entry in additionalObservers { entry.value?.roomDidDisconnect() }
    }

    private func announceRoster(_ peerIds: Set<String>) {
        observer?.roomRosterChanged(peerIds: peerIds)
        additionalObservers.removeAll { $0.value == nil }
        for entry in additionalObservers { entry.value?.roomRosterChanged(peerIds: peerIds) }
    }

    private func announcePeerLeft(_ peerId: String) {
        observer?.roomPeerLeft(peerId)
        additionalObservers.removeAll { $0.value == nil }
        for entry in additionalObservers { entry.value?.roomPeerLeft(peerId) }
    }

    /// What each peer in the room says it can speak.
    ///
    /// Owned HERE because its lifetime is the room's: a peer id only means
    /// something inside the room that issued it, and this model is the one thing
    /// that knows when a room ends. Exposed so the workspace layer reads the
    /// same announcements the roster was built from, rather than keeping a
    /// second copy that can disagree with what the user is looking at.
    public let capabilities = PeerCapabilityRegistry(
        // The code-less room IS this model — it joins the hub's room with an
        // empty code — so the room half of the predicate is constant here and
        // the build flag is the only thing that can turn it off.
        linkRoomActive: { linkRoomActive(isCodelessRoom: true) }
    )
    /// **What this client announces in the code-less room.**
    ///
    /// Injectable, and defaulted to `linkCapsHello` so every existing consumer —
    /// the iOS Nearby composition, the headless acceptance hosts, every test
    /// written before this seam — announces exactly what it announced before.
    ///
    /// macOS passes `linkOnlyCapsHello`. Its legacy file and text transports are
    /// deleted and it refuses every legacy inbound session, so a hello naming
    /// `text/1` would be a promise the app cannot keep: the peer would open a
    /// lane this build has no surface, model or exit for. `AppEnvironment` is
    /// where that is stated, once, for both room types.
    public var localHello: (Bool) -> JSONValue = linkCapsHello(linkRoomActive:) {
        didSet { announcerBox = nil }
    }

    private var announcerBox: LinkCapabilityAnnouncer?
    private var announcer: LinkCapabilityAnnouncer {
        if let announcerBox { return announcerBox }
        let made = LinkCapabilityAnnouncer(
            registry: capabilities,
            linkRoomActive: { linkRoomActive(isCodelessRoom: true) },
            send: { [weak self] peerId, signal in
                self?.client?.sendSignal(to: peerId, data: signal)
            },
            hello: localHello)
        announcerBox = made
        return made
    }

    public var selectedDevice: NearbyDevice? { devices.first { $0.id == selectedId } }

    /// A presentation-only snapshot for an admitted inbound offer. Peer ids are
    /// scoped to this room and device names are peer-supplied, so callers use
    /// the result only as a visible label and never as identity or routing.
    public func label(forPeerID peerID: String) -> String {
        devices.first { $0.id == peerID }?.label
            ?? "\(L10n.t(.nearbyUnnamedDevice)) · \(shortPeerID(peerID))"
    }
    /// A socket exists or is being opened. `reconnecting` is deliberately false:
    /// the roster is empty and unmaintained during the gap, and a UI that claims
    /// otherwise is showing devices that may not be there.
    public var isScanning: Bool {
        switch state {
        case .connecting, .joined: return true
        case .off, .paused, .reconnecting: return false
        }
    }

    public var isPaused: Bool { isPausedByUser }

    /// Bounded backoff. It stops growing rather than stopping altogether: the
    /// common cause is a network this Mac will rejoin (sleep, Wi-Fi change), and
    /// a listener that gives up permanently is a listener that silently stops
    /// receiving. One retry every 30 s against a rendezvous socket is not a load
    /// worth trading that for.
    static let reconnectBackoff: [TimeInterval] = [1, 2, 5, 10, 20, 30]

    @Published public private(set) var discoveryMode: NearbyDiscoveryMode = .server
    private let prepare: () -> PreparedNearbyConnection
    private var prepareLocal: (() -> PreparedNearbyConnection)?
    private var modeDefaults: UserDefaults?
    private static let localPreference = "nearby.useLocalNetwork"

    /// Configure once at composition time. Installing the option never
    /// creates a listener, starts a browser or prompts for permission.
    public func configureLocalAlternative(defaults: UserDefaults,
                                           prepare: @escaping () -> PreparedNearbyConnection) {
        precondition(!isResident && prepareLocal == nil && discoveryMode == .server)
        prepareLocal = prepare
        modeDefaults = defaults
        if defaults.bool(forKey: Self.localPreference) { discoveryMode = .localNetwork }
    }

    /// Recheck the live owner when confirmation returns. An invitation
    /// may have arrived while the user was reading the notice.
    @discardableResult
    public func changeDiscoveryMode(to mode: NearbyDiscoveryMode, owner: TransferModule) -> Bool {
        guard mode != discoveryMode, let modeDefaults, owner.route == .nearby,
              additionalObservers.contains(where: { $0.value === owner.link }),
              owner.acceptsNewSession, owner.link.inboundAsk == nil,
              !owner.link.connection.isActive else { return false }
        discoveryMode = mode
        modeDefaults.set(mode == .localNetwork, forKey: Self.localPreference)
        reconnectAttempt = 0
        // openSocket ends the old epoch before preparing its replacement.
        if isResident && !isPausedByUser { openSocket() }
        return true
    }

    private let sleep: @Sendable (UInt64) async -> Void
    /// Reconnection message for the original source. Bonjour has its own copy.
    private let reconnectingCopy: L10nKey
    private var roster: [Peer] = []
    /// Where the roster this model currently holds sat in DELIVERY order — the
    /// stamp `PeerCapabilityRegistry.rosterDelivered()` returned for the frame
    /// that produced it. Zero while no roster frame has been applied.
    ///
    /// It decides two things, and `applyDeliveredRoster` is where both are
    /// spelled out: which announcements this membership is entitled to prune,
    /// and which roster frames are too old to be applied at all.
    private var rosterPosition = 0
    private var selfId = ""
    /// Operation identity: a callback from a socket the user has stopped must
    /// not repopulate a roster they closed, and a retry timer armed for a socket
    /// epoch that has since been replaced must not open a second one. Same
    /// pattern as `RealtimeSessionModel.generation`.
    private var generation = 0
    private var isResident = false
    private var isPausedByUser = false
    private var reconnectAttempt = 0
    private var reconnectTask: Task<Void, Never>?
    /// Records inbound capability hellos. A plain listener, never an
    /// interceptor: a hello must keep travelling to whatever else is listening,
    /// and this must not compete with the inbound-offer router for a frame.
    private var capsSubscription: SignalSubscription?
    private var capsRetryTask: Task<Void, Never>?

    /// Spacing between the bounded capability-hello retries. Short, because the
    /// whole point is to cover a hello lost to a socket that was still opening.
    ///
    /// The wire's constant, not this model's: a pairing room now runs the same
    /// retries from `LinkWorkspaceModel`, and two independently written cadences
    /// is how one room ends up covering a dropped hello while the other does not.
    static let capsRetryInterval: TimeInterval = LINK_CAPS_RETRY_INTERVAL

    public init(connect: @escaping () -> SignalingClient,
                // Optional rather than a defaulted closure literal — see
                // `realSleep`. `nil` means the real timer.
                sleep: (@Sendable (UInt64) async -> Void)? = nil,
                reconnectingCopy: L10nKey = .nearbyReconnecting) {
        // A client from this factory is live the moment it exists — the hub's
        // WebSocket, and every double written against this initializer — so
        // there is nothing left to arm and the activation is a no-op.
        self.prepare = { PreparedNearbyConnection(client: connect(), activate: {}) }
        self.sleep = sleep ?? realSleep
        self.reconnectingCopy = reconnectingCopy
    }

    /// For a connection whose transport must not be armed until this model has
    /// installed every callback — see `PreparedNearbyConnection`.
    public init(prepare: @escaping () -> PreparedNearbyConnection,
                mode: NearbyDiscoveryMode = .server,
                sleep: (@Sendable (UInt64) async -> Void)? = nil,
                reconnectingCopy: L10nKey = .nearbyReconnecting) {
        self.prepare = prepare
        self.discoveryMode = mode
        if mode == .localNetwork { self.prepareLocal = prepare }
        self.sleep = sleep ?? realSleep
        self.reconnectingCopy = reconnectingCopy
    }

    /// Join the room and stay in it. Idempotent, and deliberately refuses to
    /// override an explicit pause — the app calls this on every launch and on
    /// every window that appears, and none of those is a decision to start
    /// receiving again.
    public func startResident() {
        guard !isResident else { return }
        isResident = true
        guard !isPausedByUser else {
            state = .paused
            return
        }
        reconnectAttempt = 0
        openSocket()
    }

    /// Join now, from a clean slate. Distinct from `startResident` in that it
    /// always reopens: the explicit "look again" action, and what the tests
    /// drive.
    public func start() {
        isResident = true
        isPausedByUser = false
        reconnectAttempt = 0
        openSocket()
    }

    /// The user turned receiving off. Sticky across reconnects and relaunched
    /// windows; only `resume` undoes it.
    public func pause() {
        guard !isPausedByUser else { return }
        isPausedByUser = true
        teardown()
        state = .paused
    }

    public func resume() {
        guard isPausedByUser else { return }
        isPausedByUser = false
        reconnectAttempt = 0
        guard isResident else {
            state = .off
            return
        }
        openSocket()
    }

    /// Leave the room and stay out of it. Not the pause the user sees — this is
    /// teardown.
    public func stop() {
        isResident = false
        teardown()
        state = .off
    }

    private func openSocket() {
        // `teardown` bumps the generation and closes any previous socket first,
        // so no path through here can end up with two live rooms.
        teardown()
        let g = generation
        state = .connecting
        let prepared: PreparedNearbyConnection
        switch discoveryMode {
        case .server:
            prepared = prepare()
        case .localNetwork:
            guard let prepareLocal else { stop(); return }
            prepared = prepareLocal()
        }
        let socket = prepared.client
        // The one object that sees both clocks — roster frames and
        // announcements are stamped against each other inside it, under the
        // lock that also answers `supports`. Captured here so every handler
        // below stamps into the same registry this model publishes from.
        let registry = capabilities
        socket.onSelfId = { [weak self] id, _ in
            Task { @MainActor in
                self?.apply(g) { model in
                    model.selfId = id
                    model.state = .joined
                    // A join is what proves the retry worked; anything short of
                    // it and the next drop should not start from zero again.
                    model.reconnectAttempt = 0
                    model.refresh()
                }
            }
        }
        socket.onPeers = { [weak self] peers in
            // Stamped HERE, on the delivery queue, because this is the instant
            // the frame became the room's answer — and the only place where it
            // is ordered against the announcements recorded inline on this same
            // queue. The projection below runs later, on the main actor, and by
            // then that order is no longer observable.
            let position = registry.rosterDelivered()
            Task { @MainActor in
                self?.apply(g) { model in
                    model.applyDeliveredRoster(peers, deliveredAt: position)
                }
            }
        }
        socket.onClose = { [weak self] in
            Task { @MainActor in self?.apply(g) { $0.dropped() } }
        }
        // The hub's physical-departure frame, which nothing claimed before. It
        // is NOT derivable from `onPeers`: a representative handoff removes an
        // id from the roster while the device is still there, and ending a
        // session on that would be a bug. Forwarded rather than acted on here —
        // this model lists devices and owns no per-peer lifecycle.
        socket.onPeerLeft = { [weak self] peerId in
            Task { @MainActor in
                self?.apply(g) { model in model.announcePeerLeft(peerId) }
            }
        }
        // Registered before the observer's own subscription, and deliberately as
        // a listener rather than an interceptor: a capability hello is not this
        // model's to claim, it is only this model's to notice.
        //
        // **Recorded synchronously, on the delivery queue.** The hop below is
        // for this model's own published state; the ANNOUNCEMENT has to be
        // written before the frame behind it reaches `LinkRoomRouter.intercept`,
        // which gates inline on the same queue. See
        // `PeerCapabilityRegistry.recordProvenLink` for the full account — the
        // room shapes differ but the queue ordering is identical, and a rule
        // that held in one room and not the other is the drift the shared
        // announcer exists to prevent.
        //
        // Each recorder stamps its own delivery position inside the same lock
        // that stores the capabilities, so an announcement is never visible
        // without the position that says which roster frames may prune it.
        capsSubscription = socket.addSignalListener { [weak self] from, data in
            let announced = registry.record(peerId: from, signal: data)
            let proven = announced ? false : registry.recordProvenLink(peerId: from, signal: data)
            guard announced || proven else { return }
            Task { @MainActor in
                guard let self, g == self.generation else { return }
                // Only ever RETIRES retries, and only for a real hello: proof
                // read off an establishment frame says what the peer speaks, not
                // that it has heard us. Answering a hello with a hello is how
                // two devices talk past each other forever.
                if announced { self.announcer.didHearFrom(peerId: from) }
                // Republishes what the hello can change and NOTHING else — see
                // `republishDevices`. A hello is not a roster frame and must
                // never be read as one.
                self.republishDevices()
            }
        }
        client = socket
        // Snapshotted HERE, from the socket itself, and never recomputed. The
        // device name is read once — when `connect()` builds the socket — so
        // asking the system again later would print a name the room has never
        // been told about, which is exactly what a user who renames their Mac
        // and does not reconnect would be shown.
        announcedName = socket.announcedName
        // `teardown()` above has already ended the previous room for the
        // announcer, so this only has to arm the new one's retries.
        scheduleCapsRetries()
        announceRoomConnected(socket)
        // Armed LAST, and exactly once. Every handler, listener and observer
        // above is installed by now, so a transport that is ready the instant
        // it starts — the local link with a peer already advertising — cannot
        // deliver `welcome`, the roster or the capability credit into a nil
        // handler. Nothing re-sends those frames; arming earlier loses them.
        prepared.activate()
    }

    /// Bounded, and tied to this socket epoch. The hello is unacknowledged, so
    /// it repeats; it repeats a fixed number of times because a client that
    /// keeps talking to a peer that never answers is a client that never stops.
    private func scheduleCapsRetries() {
        capsRetryTask?.cancel()
        let g = generation
        let sleep = self.sleep
        capsRetryTask = Task { [weak self] in
            for _ in 0..<LINK_CAPS_ANNOUNCE_ATTEMPTS {
                await sleep(UInt64(Self.capsRetryInterval * 1_000_000_000))
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self, g == self.generation else { return }
                    self.announcer.retryTick()
                }
            }
        }
    }

    /// Everything that ends a socket epoch. Bumps first, so the `close()` below
    /// — which fires `onClose` synchronously on some channels — cannot be read
    /// as a drop worth reconnecting from.
    private func teardown() {
        generation += 1
        reconnectTask?.cancel()
        reconnectTask = nil
        capsRetryTask?.cancel()
        capsRetryTask = nil
        capsSubscription?.cancel()
        capsSubscription = nil
        // Discards every announcement with the room that issued the ids it
        // named. A peer id means nothing outside its own room.
        announcer.roomChanged()
        client?.close()
        client = nil
        announceRoomDisconnected()
        roster = []
        // Back to "no roster frame has been applied", so the first frame of the
        // next room — whatever position the registry's still-running counter
        // gives it — is accepted rather than compared against a room that has
        // ended. `announcer.roomChanged()` above has already discarded the
        // announcements those positions belonged to.
        rosterPosition = 0
        selfId = ""
        devices = []
        selectedId = nil
        // Cleared with the socket that announced it. A name left behind after
        // the room ends is a claim about a room this Mac is no longer in.
        announcedName = nil
    }

    /// The user picked a row. Rejects anything that is not currently in the
    /// room — including our own id, which the roster always contains.
    public func select(_ id: String) {
        guard id != selfId, devices.contains(where: { $0.id == id }) else { return }
        selectedId = id
    }

    public func clearSelection() { selectedId = nil }

    /// Recompute the published list from the roster we have and the
    /// announcements we have heard. **Prunes nothing and announces nothing.**
    ///
    /// The split exists because a capability hello and a roster frame are not
    /// the same authority, and treating them as one is what made a codeless LAN
    /// link flash and stick until the app was restarted:
    ///
    /// A hello arrives from a peer whose roster frame has not landed yet — the
    /// ordinary case for a device that reconnected and was issued a NEW id,
    /// because it announces the instant it sees the room while the hub's next
    /// `peers` broadcast is still in flight. The old code answered that hello by
    /// running the full roster path against the roster it still held, which
    /// (a) retained the registry against a list the new peer is not in, deleting
    /// the announcement one line after recording it, and (b) republished that
    /// stale membership to every room observer — and `LinkRoomRouter.rosterChanged`
    /// cancels a pending request whose target is absent from the roster it is
    /// given. So hearing from the replacement peer cancelled the very request
    /// being made to it.
    ///
    /// Roster frames therefore remain the only thing that prunes or announces
    /// membership. A hello may change what a listed device is shown as able to
    /// do, so this recomputes; it may also name a peer no roster frame has
    /// delivered, and such a peer is simply not listed until one does.
    private func republishDevices() {
        // `welcome` can land before this model's `onSelfId` is installed — the
        // socket stores the id for exactly that reason (see
        // `SignalingClient.selfId`). Without this fallback that race shows up
        // as a room that never lists anybody, because the roster arrives and
        // there is still no id to exclude ourselves by.
        if selfId.isEmpty, let known = client?.selfId, !known.isEmpty {
            selfId = known
            state = .joined
        }
        devices = nearbyDevices(roster: roster, selfId: selfId,
                                supportsLink: { [capabilities] in
                                    capabilities.supports($0, LINK_CAPABILITY)
                                },
                                // The same registry, read for the OTHER
                                // generation: a peer that cannot speak `link/1`
                                // still tells the room whether it is a text
                                // session, and that is the whole input
                                // `LegacyLane.mode` needs to pick a lane without
                                // asking the user anything.
                                announcesLegacyText: { [capabilities] in
                                    capabilities.supports($0, TEXT_CAPABILITY)
                                })
    }

    /// Project ONE roster frame, identified by the delivery position it was
    /// stamped with when it arrived.
    ///
    /// ## Why a position and not just the frame
    ///
    /// Each roster frame reaches this model through its own
    /// `Task { @MainActor }`, and independent tasks carry no ordering guarantee
    /// between them. Nothing stops the frame stamped third from running before
    /// the frame stamped first. Without this guard the older one would then win
    /// twice over: it would overwrite `roster` with membership the room has
    /// already superseded, and it would overwrite `rosterPosition` with a
    /// smaller number — so the NEXT prune would be judged against a frame two
    /// deliveries stale and would spare announcements a later roster had
    /// already answered for.
    ///
    /// Rejecting anything not strictly newer than what has been applied makes
    /// `rosterPosition` monotonic, which is the property every other rule here
    /// rests on. A frame that loses this comparison is dropped whole rather than
    /// partially applied: it is not a correction, it is an older answer to a
    /// question the room has since re-answered.
    ///
    /// Internal rather than private so a test can apply stamped frames in an
    /// explicitly chosen order — the one thing firing frames in a burst and
    /// hoping the scheduler reverses them cannot do deterministically. It is the
    /// production path itself, not a copy of it.
    func applyDeliveredRoster(_ peers: [Peer], deliveredAt position: Int) {
        guard position > rosterPosition else { return }
        roster = peers
        rosterPosition = position
        refresh()
    }

    /// A roster frame landed, or a `welcome` finally made one meaningful. This
    /// is the ONLY path that prunes the registry and announces membership.
    private func refresh() {
        republishDevices()
        // Only once BOTH halves of a meaningful roster exist.
        //
        // `devices` is empty by construction until `welcome` gives us an id to
        // exclude ourselves by AND a `peers` frame has arrived — and those are
        // two independent frames on one socket, in either order. Handing that
        // empty list to the announcer retains nothing, which discards a hello
        // that arrived ahead of it: a peer already in the room announces the
        // instant it sees us join, so this is the ordinary case rather than a
        // rare one. The peer's own bounded retries would eventually repair it,
        // which is what made this survivable, but it threw away an announcement
        // already correctly received.
        //
        // The hub always includes us in the roster it broadcasts, so a non-empty
        // `roster` is exactly "a roster has been delivered".
        //
        // Greeting is driven by the roster gaining a peer, never by hearing from
        // one — see `LinkCapabilityAnnouncer`. Departed peers are dropped from
        // the registry in the same call.
        if !selfId.isEmpty, !roster.isEmpty {
            let peerIds = devices.map(\.id)
            // `deliveredAt` is what makes the prune inside this call correct
            // rather than merely usual. It prunes to this membership in ONE
            // registry mutation, sparing only announcements stamped after the
            // roster frame that produced it — the ones this frame cannot have
            // had an opinion about, whose own roster is still in flight behind
            // them. A departed peer's announcement is older than the frame that
            // dropped it and stays deleted.
            //
            // Nothing spared this way is listed, ranked, greeted or announced:
            // `peerIds` comes from `devices`, which comes from the roster alone,
            // and it is `peerIds` that this call greets and `announceRoster`
            // publishes. Membership authority did not move.
            //
            // `rosterPosition` is non-zero here by construction — the only path
            // that sets `roster` is `applyDeliveredRoster`, which sets both.
            announcer.rosterChanged(peerIds: peerIds, deliveredAt: rosterPosition)
            announceRoster(Set(peerIds))
        }
        // A device that left must not leave a selection pointing at nothing:
        // the next Send would dial a peer id the room no longer contains, and
        // the id could by then belong to a different device entirely.
        if let id = selectedId, !devices.contains(where: { $0.id == id }) {
            selectedId = nil
        }
    }

    private func dropped() {
        // Bump first: nothing from the dead socket may repaint this, and the
        // retry armed below is identified by the epoch that follows.
        generation += 1
        reconnectTask?.cancel()
        reconnectTask = nil
        capsRetryTask?.cancel()
        capsRetryTask = nil
        capsSubscription?.cancel()
        capsSubscription = nil
        announcer.roomChanged()
        client = nil
        announceRoomDisconnected()
        roster = []
        rosterPosition = 0
        selfId = ""
        devices = []
        selectedId = nil
        // Cleared here as well as in `teardown()`, because a DROP is the other
        // way a socket ends and this path does not go through it. Between the
        // drop and the next successful join this Mac is announced to nobody, so
        // keeping the last socket's name would leave the receive surface naming
        // a room it is no longer in — and the next socket earns a new one anyway.
        announcedName = nil
        guard isResident, !isPausedByUser else {
            state = isPausedByUser ? .paused : .off
            return
        }
        let copy = discoveryMode == .localNetwork && modeDefaults != nil
            ? L10nKey.discoveryLocalRetry : reconnectingCopy
        state = .reconnecting(L10n.t(copy))
        scheduleReconnect()
    }

    private func scheduleReconnect() {
        let index = min(reconnectAttempt, Self.reconnectBackoff.count - 1)
        let delay = Self.reconnectBackoff[index]
        reconnectAttempt += 1
        let g = generation
        let sleep = self.sleep
        reconnectTask = Task { [weak self] in
            await sleep(UInt64(max(0, delay) * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self else { return }
                // A stale timer: the epoch it was armed for has been replaced by
                // a stop, a pause, or a manual restart that already reopened.
                guard g == self.generation, self.isResident, !self.isPausedByUser else { return }
                // Cleared before `openSocket`, whose `teardown` would otherwise
                // cancel the very task running this line.
                self.reconnectTask = nil
                self.openSocket()
            }
        }
    }

    private func apply(_ g: Int, _ body: (LanDiscoveryModel) -> Void) {
        guard g == generation else { return }
        body(self)
    }
}
