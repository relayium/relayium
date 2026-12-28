import Combine
import Foundation
import os
import RelayiumKit
import WebRTC

// This file used to be entirely `#if os(macOS)`, and the reason was exact: a
// composition iOS merely happened not to call would still be one `import` away
// from being called, and the failure would not be a compile error but an iPhone
// announcing `link/1`, inviting a peer into a two-lane link, and being unable to
// answer the offer it had asked for.
//
// iOS now has the other half — a surface (`NearbyLinkWorkspaceView`), a receive
// destination (the residency-owned `Received` folder, never re-resolved here)
// and its own acceptance evidence — so the directive is gone and the constant
// `LINK_BUILD_SUPPORT` is true on both platforms.
//
// **The pairing-code room became cross-platform last, in iOS 0.4.0.** Until then
// the iOS factory passed no `connectPairingSocket` and `LINK_PAIRING_ROOM_SUPPORT`
// was false there, so an iPhone on a code announced `text/1` only — and once
// macOS and the Web stopped adopting legacy pairing peers, every current Mac and
// browser refused it as "an older version". iOS now builds a SECOND instance of
// this object for its Cross-network destination
// (`AppEnvironment.makeCrossNetworkLinkWorkspaceModel`), with the macOS answers:
// its own registry, the strict fallback policy and the link-only hello. The
// same-network instance still passes no socket factory, so the two halves stay
// independent: neither a forged announcement nor a stray call can make the
// roster's link watch a code.

/// Where the Workspace's ONE `link/1` attempt is, as a screen states it.
///
/// Deliberately coarser than `LinkSessionConnectionPhase`, and it exists because
/// a room owner knows two things a link projection cannot: that this side is
/// still ASKING a larger-id peer to offer, and why an attempt that never became
/// a link is over. `LinkSessionPresentationModel.phase` starts at `establishing`
/// because by the time it exists something is being established; `requesting`
/// happens before there is anything to project.
public enum LinkWorkspaceConnection: Equatable {
    /// No attempt. The Workspace shows its connect surface.
    case idle
    /// A pairing-code room is joined and is being watched for a peer that
    /// speaks `link/1`. Nothing is claimed yet: the peer may still turn out to
    /// be legacy, and then this room is handed to the path that ships today.
    case watching(code: String)
    /// This side is the larger id, so it may not offer. One immediate request
    /// plus the router's bounded retries are in flight.
    case requesting
    /// A transport is being built. `sas` is the digits to compare, once the
    /// handshake has produced them.
    case establishing(sas: String?)
    /// Both lanes are open under one authenticated identity.
    case open(sas: String)
    /// Terminal, with the reason the user is owed.
    case ended(LinkWorkspaceEnding)

    /// Whether this object is doing anything at all — including watching a room
    /// nothing has been claimed in yet, which is what stops a second `connect`
    /// or a second code from starting underneath one.
    public var isActive: Bool {
        switch self {
        case .watching, .requesting, .establishing, .open: return true
        case .idle, .ended: return false
        }
    }

    /// Whether an attempt has been CLAIMED for a peer. `watching` is deliberately
    /// false: no peer has been admitted, no admission has been moved, and the
    /// legacy path may still take the room.
    public var hasPeer: Bool {
        switch self {
        case .requesting, .establishing, .open, .ended: return true
        case .idle, .watching: return false
        }
    }

    /// The pairing code this room joined, or nil for the same-network room.
    public var pairingCode: String? {
        guard case let .watching(code) = self else { return nil }
        return code
    }

    /// Whether this object is sitting in a pairing room it deliberately opened,
    /// waiting for the peer that code names.
    ///
    /// **Read by the inbound-availability gate, and that is not cosmetic.** The
    /// surface-ownership signal the app feeds that gate means "nothing is using
    /// this module", and a watched pairing room makes it false — the code's own
    /// screen has claimed the surface. But a link request arriving in a room
    /// this side opened with a code is not an intrusion into somebody else's
    /// session: it is the exact peer the room exists for. Answering it `busy`
    /// refuses the connection this module is actively waiting to make.
    public var isWatchingPairingRoom: Bool { pairingCode != nil }

    public var isOpen: Bool {
        guard case .open = self else { return false }
        return true
    }
}

/// **Whether an unrequested same-network link is put to the user first.**
///
/// Every composition states it; the model's own default is `.prompt`, so a
/// composition that forgot is the safe one. Only a headless host with no user to
/// ask — `LinkCounterpart`, and the acceptance hosts built on it — declares
/// `.automatic`, and it does so by name.
///
/// A pairing-code room never prompts, whatever this says: the code IS the
/// consent, typed or shown on purpose by both people.
public enum LinkInboundConsent: Equatable, Sendable {
    /// Hold the ask, publish `inboundAsk`, build nothing until Accept.
    case prompt
    /// Admit an unrequested link as soon as the surface is free.
    case automatic
}

/// A device asking this one for a link it did not request.
///
/// Presentation only: `peerLabel` is the roster's peer-supplied name, never
/// identity. `id` fences the answer, so an Accept pressed on a prompt that has
/// since timed out, been withdrawn or been replaced does nothing.
public struct LinkInboundAsk: Equatable, Identifiable, Sendable {
    public let id: Int
    public let peerId: String
    public let peerLabel: String
}

/// Why the Workspace's link attempt is over.
///
/// Every case is something the user can act on, and none of them is a guess:
/// each is produced by exactly one observed transition. In particular there is
/// no "reconnecting" — `LINK_TRANSPORT_REPLACEMENT_SUPPORTED` is false, so a
/// transport that dies after the link opened is terminal, and this type says so
/// rather than implying a recovery no code performs.
public enum LinkWorkspaceEnding: Equatable {
    /// The peer answered `busy`: it already has a link, to us or to somebody
    /// else.
    case refused
    /// This side asked and the peer never offered inside the router's bound.
    case timedOut
    /// The room refused the attempt outright — it is holding a link for another
    /// peer, or the app would not give this one the Workspace.
    case unavailable
    /// The transport failed: before publication, or after it, which without
    /// replacement support is the same terminal answer with a different cause.
    case failed
    /// A clean end: the peer left, hung up, or this side did.
    case closed
    /// The user compared the digits and said they did not match. Distinct from
    /// `closed` because it is the one ending that means "something may be
    /// wrong", and the screen says so.
    case verificationRejected
    /// The room socket went away before the link ever opened, so the
    /// establishment could not finish. A link that HAD opened is not ended by
    /// this — see `roomDidDisconnect`.
    case roomLost
    /// A relayed link reached the bound its TURN credential states.
    ///
    /// Its own case, and not `failed`, because nothing went wrong: the
    /// allocation the server issued has a lifetime and this one ran out. The
    /// remedy is a new code, and the copy says so rather than inviting the user
    /// to retry something that will end the same way.
    case relayExpired
    /// The pairing code could not be joined at all — no ICE configuration, or a
    /// socket that never opened.
    case roomUnavailable
}

/// **What happens to a message that is still waiting for a conversation when a
/// second one is sent.**
///
/// A configuration for the same reason `LinkPairingFallbackPolicy` is: two
/// products read this model and only one of them was changed.
///
/// A composer that gates Send on `canCompose`, ignores what `send` returns and
/// clears its own draft either way is broken by a global refusal: the second
/// message is declined by the model AND wiped by the view. So the default stays
/// `replaceWaiting` for the headless hosts that script sends, and every app
/// composition whose composer reads `canSendMessage` and honours `send` opts in
/// to `refuseWhileWaiting` — both macOS link models and, since the iOS composer
/// moved onto `submitDraft`, both iOS ones (Nearby and Cross-network).
public enum LinkPendingMessagePolicy: String, Equatable, Sendable {
    /// Replace the waiting message with the new one, and report acceptance.
    /// **The default, and what every existing caller gets.**
    case replaceWaiting
    /// Refuse while one is already waiting, and say so. Requires a composer that
    /// reads `canSendMessage` and honours `send`'s answer — see
    /// `TransferLinkPane`.
    case refuseWhileWaiting
}

/// **What a pairing room does with a peer that is not exact `link/1`.**
///
/// A configuration rather than a behaviour change. The headless acceptance
/// hosts still compose the legacy file and text lanes and still need a room
/// handed to them, so the shared default adopts. Both APPS refuse: macOS 1.3.7
/// is the published minimum and every client at or above it speaks `link/1`, so
/// macOS has no lane to fall back TO; and the iOS Cross-network destination has
/// been connect-first since 0.4.0 and composes no legacy lane either — the only
/// pairing peer without `link/1` left is an internal iOS build at or below
/// 0.3.2. Handing either a room would hand it to nothing.
///
/// It is a two-case enum rather than a `Bool` because the call sites read as a
/// claim about the product, not as a flag: `legacyFallback: .terminateUnsupported`
/// says what the composition can do, where `disableLegacyFallback: true` would
/// say only what somebody switched off.
public enum LinkPairingFallbackPolicy: String, Equatable, Sendable {
    /// Hand the room, its socket, its peer and its configuration to the legacy
    /// session (`adoptLegacyRoom`) when the peer turns out not to speak
    /// `link/1`. **The default, and what every current caller gets.**
    case adoptLegacySession
    /// Refuse. The room is closed, no legacy callback fires, no batch is handed
    /// back, no offer is sent and no attempt is claimed — the peer is
    /// unsupported and `unsupportedPairingPeer` says so. For a composition with
    /// no legacy transport, this is the only truthful answer: the alternative is
    /// a room handed to a session that does not exist, which is a socket nobody
    /// closes and a screen that never changes.
    case terminateUnsupported
}

/// The one verification boundary a link has.
///
/// Per LINK, not per batch and not per message — which is the whole point of the
/// unified wire and the property the Workspace's copy promises. Once
/// `confirmed`, every later batch and every later message on the same link
/// crosses it without asking again; a new link starts over.
public enum LinkWorkspaceVerification: Equatable {
    /// The user's preference is off, so nothing is held.
    case notRequired
    /// Digits are on screen. Everything outbound, and every inbound consent, is
    /// held until the user answers.
    case pending(sas: String)
    /// Answered yes, once, for this link.
    case confirmed
}

/// The Workspace's owner of ONE same-network `link/1`: one authenticated
/// connection carrying an always-available text lane and repeated file/folder
/// batches, behind one verification boundary for the whole link.
///
/// ## What it is for
///
/// Everything below this object already existed and none of it was reachable.
/// `LinkRoomRouter` decides and claims on the socket's delivery queue,
/// `LinkRoomSession` owns the one establishment, `LinkSessionFactory` composes
/// the transport, and `LinkSessionAttempt` owns the runtime and both
/// projections. What none of them could state is which ROOM they belong to,
/// where received files land, what the peer is called on screen, and what the
/// user is allowed to do before the digits have been compared. That is this
/// object, and it is deliberately nothing else: it opens no socket, derives no
/// key, writes no byte and renders nothing.
///
/// ## The room it belongs to
///
/// The Workspace can own either the code-less same-network room or the one
/// pairing-code room opened by `watchPairingCode`. In both cases it follows one
/// existing signaling socket: one room, one socket, one link. Pairing-code rooms
/// keep that same socket when an older peer requires the legacy fallback.
///
/// The capability registry is that model's too, READ rather than copied. Two
/// registries would let the roster row the user is looking at ("this device can
/// do the unified workspace") disagree with the routing decision made a moment
/// later.
///
/// ## The invariants it exists to make structural
///
/// **1. One link, and one admission.** `LinkAdmission` is constructed here and
/// handed to the router, the session and every assembled link, so the claim, the
/// publication and the release are all the same object's. Nothing in this file
/// moves an admission phase.
///
/// **2. A healthy data channel survives signalling loss.** `roomDidDisconnect`
/// detaches the router ONLY while nothing has published. Once a link is open its
/// lanes are an SCTP association that no longer needs the room, so the socket
/// going away is reported (`signalingLost`) and nothing is torn down. The
/// consequence is stated rather than hidden: no NEW link can be established
/// until the open one ends, because attaching the router to the next socket
/// would replace the epoch that link was admitted under and end it. That is what
/// `pendingSocket` is for.
///
/// **3. Verification is one boundary and it fails closed.** While `verification`
/// is `pending`, nothing outbound is released — not a message, not the batch the
/// user armed before connecting — and no inbound offer or conversation request
/// may be consented to. `confirmSAS` is the only way past it and `rejectSAS`
/// ends the link. The preference is read ONCE, at the first digits this link
/// produced, exactly as the legacy models read it: flipping it mid-handshake
/// must not decide the gate.
///
/// **4. Nothing is claimed that the lane did not accept.** Every command
/// forwards to `LinkSessionAttempt`, which records a transcript entry or a batch
/// row only after the runtime returned. A refusal reaches the user as
/// `actionError` and changes no projection.
///
/// **5. An inbound link is admitted by the app, not by this object.**
/// `LinkAdmission`'s `canAcceptLink` runs on the socket's delivery queue, so it
/// reads a lock-guarded mirror rather than the main actor. That mirror is
/// advisory by construction — it is one hop behind whatever the user just did —
/// so the authoritative answer is asked again on the main actor and a link that
/// loses there is ended at once. Same two-stage shape as `InboundGate`, for the
/// same reason.
///
/// ## What it deliberately does not do
///
/// **It never falls back.** A peer that has not announced exact `link/1` is not
/// this object's business at all: `canLink` answers false, the Workspace uses
/// the existing legacy text or file path, and nothing here is constructed,
/// offered or announced for that peer. That is the whole downgrade boundary, and
/// it is `PeerCapabilityRegistry.supports` rather than a second rule here.
@MainActor
public final class LinkWorkspaceModel: ObservableObject, NearbyRoomObserver {

    // MARK: - what a view binds to

    @Published public private(set) var connection: LinkWorkspaceConnection = .idle
    @Published public private(set) var verification: LinkWorkspaceVerification = .notRequired
    /// The peer's roster label, snapshotted when the attempt began. Presentation
    /// only: peer ids route, names are peer-supplied and never identity.
    @Published public private(set) var peerLabel: String?
    /// The room socket went away while this link was open. The link still works;
    /// what is gone is any chance of recovering it if the transport dies too.
    @Published public private(set) var signalingLost = false
    /// The last command a lane refused, already localized. Cleared by the next
    /// command that is accepted.
    @Published public private(set) var actionError: String?
    /// A message this side typed that the lane never took, handed back so the
    /// composer can restore it.
    ///
    /// It exists because the ONE thing a user cannot recover is text they wrote
    /// and watched disappear. A draft is held for the conversation's consent
    /// round trip, and if the peer declines there is nothing to deliver and
    /// nothing to retry — so the words go back to the field rather than into a
    /// **The message the user is composing, before Send.**
    ///
    /// Model-owned rather than view-local `@State`, and that is a data-loss fix
    /// rather than tidiness. macOS keeps running with its window closed, so the
    /// pane is torn down and rebuilt while the link survives — a draft held by
    /// the view vanished on every close/reopen with the connection still up. It
    /// was also invisible to the quit guard, so ⌘Q with a draft and no
    /// transcript warned about nothing and discarded it.
    ///
    /// One holder means one answer: Leave and Quit ask the same predicate, and a
    /// confirmed teardown clears it exactly once.
    ///
    /// Published by hand rather than with `@Published`, for the one writer that
    /// must NOT publish: `mirrorComposerDraft(_:)`.
    public var draft: String {
        get { draftStorage }
        set {
            objectWillChange.send()
            draftStorage = newValue
        }
    }
    private var draftStorage = ""

    /// **Record what an iOS composer's field holds, without publishing.**
    ///
    /// This model is observed from the app root down (`RelayiumApp`'s
    /// `@StateObject`, `RootView`, `NearbyView`), so publishing a keystroke
    /// re-evaluates the whole app shell around the field being typed in —
    /// measured: one `RootView` → `NearbyView` → workspace pass per keystroke.
    /// With that happening on every key, the Nearby composer scrambled typed
    /// text on the CI iOS 18.5 simulator — "T2b-acceptance-peer-…" arrived as
    /// "Teptance-peer-…acc", i.e. the caret/selection put back to an earlier
    /// position mid-typing — in two hosted runs (35877967996, 35888861444), with
    /// the field bound to `draft` directly and then through a view buffer that
    /// still mirrored every edit with a publishing write. `main`, whose composer
    /// kept its text in view `@State` and published nothing per keystroke,
    /// passed the same path on every run, and so does Cross-network on this
    /// branch, whose model the app root does not observe.
    ///
    /// Nothing is lost by not publishing: the composer re-renders from its own
    /// `@State`, and every reader of `draft` here (`holdsLocalText`,
    /// `submitDraft`, `restoreReturnedDraft`, `inboundAskDiscardsLocalText`)
    /// reads the current value at the moment it is asked.
    public func mirrorComposerDraft(_ text: String) {
        draftStorage = text
    }

    /// **Counts the times the MODEL replaced `draft`, never the times a
    /// composer edited it.**
    ///
    /// The iOS composer edits its own `@State`, mirrors every edit here with
    /// `mirrorComposerDraft(_:)`, and adopts `draft` back ONLY when this counter
    /// moves — a send that took the text, a restored hand-back, a new attempt,
    /// a confirmed discard. Typing never reads the model back, so no published
    /// value can race it.
    @Published public private(set) var draftReplacement = 0

    /// The one way the model changes the composer's text. Always counted, even
    /// to the same value: an edit the composer has not mirrored yet must still
    /// be told that the model decided what the field holds.
    private func replaceDraft(with text: String) {
        draft = text
        draftReplacement &+= 1
    }

    /// Whether this link holds text a teardown would destroy — the draft, the
    /// transcript, or a message still waiting for a conversation to open.
    ///
    /// The ONE predicate. `TransferModule.hasLocalText` (the quit guard) and the
    /// pane's Leave both read it, so ⌘Q and the exit cannot disagree about
    /// whether there is anything to warn about.
    public var holdsLocalText: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || pendingMessage != nil
            // A message the lane handed back and the composer has not been free
            // to take yet. It is the user's words, held only here — omitted, it
            // was invisible to the exit's confirmation AND to the quit guard, so
            // the one text nobody could see was also the one nobody warned
            // about.
            || returnedDraft != nil
            || !(textModel?.textMessages.isEmpty ?? true)
    }

    /// log. Restored by `restoreReturnedDraft()`, which never consumes it into a
    /// composer that already holds something.
    @Published public private(set) var returnedDraft: String?

    /// **Put a returned message back, but only where it can actually land.**
    ///
    /// The order is the whole of it. An earlier `takeReturnedDraft` consumed
    /// `returnedDraft` and THEN let the composer decide whether it was free — so
    /// a user who had started typing something new lost the returned text
    /// entirely: taken out of the model, refused by the destination, and held by
    /// nobody. Both Apple composers now own their draft on this model and call
    /// this instead, and the unconditional variant is gone.
    ///
    /// Refusing is not losing. The text stays in `returnedDraft` and lands the
    /// next time the composer is free, which is what makes both this and a
    /// second send order-safe rather than racing each other.
    @discardableResult
    public func restoreReturnedDraft() -> Bool {
        guard let returned = returnedDraft else { return false }
        guard draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        replaceDraft(with: returned)
        returnedDraft = nil
        return true
    }
    /// **A device is asking for a link this side did not request (A23).**
    ///
    /// Non-nil only in the same-network room under `.prompt` consent. While it
    /// is set NOTHING has happened: no admission claim, no transport, no
    /// surface ownership, no navigation. `acceptInboundAsk` is the only way it
    /// becomes a link; `declineInboundAsk`, the thirty-second deadline, the
    /// peer leaving and the socket changing all end it with the peer told
    /// `busy` (or nothing, when the peer is gone).
    @Published public private(set) var inboundAsk: LinkInboundAsk?

    /// Whether accepting the pending ask would destroy text on this page.
    ///
    /// A new attempt clears the draft, the handed-back message and the
    /// transcript — the words belong to the peer they were written for — so a
    /// prompt that can replace an ended page must say so, and Decline must be
    /// the way to keep them. Live, not snapshotted: the user may type on that
    /// page while the prompt is up.
    public var inboundAskDiscardsLocalText: Bool {
        inboundAsk != nil && holdsLocalText
    }

    /// See `LinkInboundConsent`. Read on the socket's delivery queue through a
    /// lock-guarded mirror, so a change applies to the next ask routed.
    public var inboundConsent: LinkInboundConsent = .prompt {
        didSet { consent.setPrompts(inboundConsent == .prompt) }
    }

    /// The conversation and the connection, as the attempt projects them.
    @Published public private(set) var textModel: LinkSessionPresentationModel?
    /// The transfer, as the attempt projects it. A separate object, because a
    /// file lane that failed closed leaves a live link carrying a live
    /// conversation.
    @Published public private(set) var fileModel: LinkFilePresentationModel?
    /// The relayed link's bound, or nil when nothing relays.
    ///
    /// Present for a pairing-code room that was issued TURN credentials, and
    /// absent for the same-network room, whose credentials are dropped before a
    /// link is built. A view renders `warnAt` as a warning and `deadlineAt` as
    /// the moment this link stops.
    @Published public private(set) var relayDeadline: RelayDeadline?
    /// Whether the relayed link has passed its warning boundary and is inside
    /// the last few minutes of the credential it was issued.
    @Published public private(set) var relayExpiringSoon = false

    /// Take the pairing-code room this peer turned out not to be able to link
    /// in, and run the legacy session on it.
    ///
    /// Set once by the app layer. The socket is still open and still this
    /// object's; the callee builds its connection on it through
    /// `RealtimeConnectionFactory.connectInRoom`. Nil in a headless test, where
    /// the fallback is observed rather than performed.
    ///
    /// `mode` is this object's own answer — see `legacyFallbackMode` — and never
    /// a verb the user pressed. The callee has to move the surface to it as well
    /// as start the session, because the lane it names may not be the one the
    /// code was minted in.
    public var adoptLegacyRoom: ((_ peerId: String,
                                  _ role: Role,
                                  _ config: ICEConfig,
                                  _ mode: TransferMode) -> Void)?

    /// **A peer turned up in this object's pairing room and could not speak
    /// `link/1`, under a policy with nothing to fall back to.**
    ///
    /// Only ever true for `LinkPairingFallbackPolicy.terminateUnsupported`; the
    /// default policy hands the room over instead and leaves this false, exactly
    /// as it did before this flag existed.
    ///
    /// Published rather than folded into `LinkWorkspaceEnding` for two reasons,
    /// and the second is the load-bearing one. It is not the ending of an
    /// attempt — no attempt was ever claimed for this peer, no offer was sent
    /// and no SAS was derived. And `LinkWorkspaceEnding` is rendered by an
    /// exhaustive `switch` in `LinkEndingCopy`, in `TransferLinkPane` and in the
    /// paused iOS `NearbyLinkWorkspaceView`; a tenth case would be an iOS-source
    /// edit made to describe a state iOS cannot reach.
    ///
    /// Cleared by `watchPairingCode` (a new rendezvous is a new question) and by
    /// `dismiss()` (the user has read it).
    @Published public private(set) var unsupportedPairingPeer = false

    /// WHY the room was refused, when the reason is the relayium CLI rather than
    /// an out-of-date app. Read only by the surfaces that already render
    /// `unsupportedPairingPeer`, to choose the sentence; the refusal itself, its
    /// lifecycle and every consumer of the flag above are unchanged.
    ///
    /// Separate from the flag rather than replacing it because "the room was
    /// refused" and "here is why" have different audiences: a notification and a
    /// destination only need the first, and neither should have to learn a new
    /// vocabulary to keep working.
    @Published public private(set) var pairingPeerIsCli = false

    /// The socket of the pairing room this object currently owns, for the ONE
    /// caller that needs it: the legacy connection the fallback builds.
    ///
    /// Read at call time, never captured. A builder that held a socket from a
    /// previous code would dial a peer id that means nothing in the room it is
    /// actually in.
    public var pairingRoomSignaling: SignalingClient? { pairing?.signaling }

    /// Every file the user has armed and not yet had released, flattened across
    /// however many batches are waiting. Held, never sent.
    ///
    /// The screen renders this as one "staged, waiting for verification" line;
    /// the BATCHES are kept apart underneath, because each is a separate thing
    /// the lane will number and the user chose separately.
    public var armedFiles: [FileMeta] { armedBatches.flatMap(\.files) }

    /// The app's answer to "may an inbound link take the Workspace right now".
    ///
    /// Set once by the app layer, exactly like `NearbyReceiveModel`'s
    /// `shouldAcceptSession`, and called on the MAIN ACTOR as the authoritative
    /// second gate. `nil` preserves headless behaviour where no presentation
    /// arbitration exists.
    public var shouldAcceptLink: ((String) -> Bool)?

    /// Whether an unsolicited link may be admitted at all, as the socket's
    /// delivery queue sees it.
    ///
    /// Advisory and one hop behind on purpose — see invariant 5. The app writes
    /// it whenever surface ownership changes; the value it holds while a user
    /// action is in flight is exactly the value that cannot be trusted, and the
    /// main-actor re-check is what covers that.
    public func setAvailableForInboundLink(_ value: Bool) {
        gate.setAvailable(value)
        // Something else took the surface while a prompt was up — a legacy
        // session, or the other tab. Accept could now only be refused, so the
        // asking peer is told `busy` rather than left to the deadline. One turn
        // later, not now: a local Connect claims the surface in the same turn
        // it calls `connect`, and `connect` to the ASKING peer is an accept,
        // which a decline issued from inside the claim would pre-empt.
        guard !value, let pending = inboundAsk else { return }
        Task { @MainActor [weak self] in
            guard let self, self.inboundAsk?.id == pending.id,
                  !self.gate.isAvailable else { return }
            self.declineInboundAsk()
        }
    }

    /// What the advisory gate is answering right now.
    ///
    /// Internal, and read by tests only: the gate is consulted on the signalling
    /// delivery queue inside `LinkAdmission`, so "does this module admit an
    /// inbound link" is otherwise only observable by running a whole pairing
    /// room. `TransferModuleTests` drives the transitions that move it.
    var acceptsInboundLinkNow: Bool { gate.isAvailable }

    /// What the gate would answer for ONE peer, reservation included.
    ///
    /// Internal, and read by tests only, for the same reason as above. The
    /// distinction from `acceptsInboundLinkNow` is the whole point of the
    /// reservation: during a relay hold the general answer is no and the answer
    /// for the peer this side has already committed to is yes.
    func admitsInboundLink(from peerId: String) -> Bool { gate.accepts(peerId) }

    /// Keep the advisory mirror in step with the app's own ownership fact.
    ///
    /// Subscribed here rather than in the scene because the App struct is a
    /// value type with nowhere durable to keep a cancellable, and because the
    /// subscription must outlive the window exactly as the link does.
    public func observeAvailability(_ available: AnyPublisher<Bool, Never>) {
        availabilityObserver = available.sink { [weak self] value in
            self?.setAvailableForInboundLink(value)
        }
    }

    /// Close a handed-over pairing room when nothing owns the Workspace.
    ///
    /// The fallback deliberately leaves the code's socket open, because the
    /// legacy connection is built on it. This is the other end of that: the
    /// surface returning to its connect phase is the one honest signal that the
    /// session it served is over.
    public func observeSurfaceIdle(_ idle: AnyPublisher<Bool, Never>) {
        surfaceIdleObserver = idle.sink { [weak self] isIdle in
            guard isIdle else { return }
            self?.releaseHandedOverPairingRoom()
        }
    }

    /// Where an unsolicited peer's roster label comes from. Set by the app so a
    /// link nobody picked is named the same way the roster named it.
    public func resolvePeerLabel(_ resolve: @escaping (String) -> String) {
        peerLabelResolver = resolve
    }

    // MARK: - what the room is made of

    private let capabilities: PeerCapabilityRegistry
    private let admission: LinkAdmission
    private let gate = LinkAcceptanceGate()
    private let consent = LinkConsentBox()
    private let socketBox = LinkSocketBox()
    /// The registry of the room that is currently routed.
    ///
    /// `LinkAdmission.supportsLink` runs on the socket's delivery queue, so it
    /// cannot read a main-actor property — and it must read the ACTIVE room's
    /// announcements, not the same-network model's. A code room's peers are in
    /// its own registry, and answering from the wrong one is how a pairing peer
    /// that announced `link/1` gets refused as unsupported.
    private let activeCapabilities = LinkCapabilityBox()
    private let receiveDirectory: () -> URL
    private let requiresVerification: () -> Bool
    private let assemble: Assemble

    /// Builds one link for an admitted peer.
    ///
    /// A seam rather than a direct call to `LinkSessionFactory`, for the same
    /// reason `LinkRoomSession` has one: the socket, the ICE configuration and
    /// the receive directory are this object's to resolve, and a unit test
    /// cannot have a live `RTCPeerConnection` or a second browser.
    typealias Assemble = @MainActor (_ signaling: SignalingClient,
                                     _ peerId: String,
                                     _ role: Role,
                                     _ iceServers: [RTCIceServer],
                                     _ relayOnly: Bool,
                                     _ authenticationGeneration: Int,
                                     _ receiveDirectory: URL,
                                     _ admission: LinkAdmission,
                                     _ initialSignal: JSONValue?,
                                     /// The room's renewal seam, handed in at
                                     /// COMPOSITION rather than installed after.
                                     /// `LinkSessionRuntime.publish` is what
                                     /// fires `published`, and a seam attached
                                     /// afterwards would be attached after the
                                     /// only call it exists to receive.
                                     _ renewal: LinkRenewalSeam?)
    -> LinkSessionAssembly

    private var session: LinkRoomSession!

    /// The socket the router is listening to.
    ///
    /// Cleared only alongside `router.detach()`, which is why a link that
    /// outlives its room keeps a non-nil (dead) socket here: the link was
    /// admitted under that epoch, its leave payload is addressed with that
    /// self id, and `signalingLost` — not a nil socket — is what states the
    /// truth about it.
    private var attached: SignalingClient?
    /// A socket that arrived while an open link still belonged to the previous
    /// epoch. Attached when that link ends — see invariant 2.
    private var pendingSocket: SignalingClient?

    /// The STUN-only servers a same-network link is built with, resolved once
    /// per process.
    ///
    /// Credentials are dropped by `nearbyICEServers`, so a link in this room
    /// cannot allocate a TURN relay and therefore has no relay lifetime to
    /// bound. That is why this batch needs no equivalent of the Web's
    /// `relay-deadline.ts` — and precisely why a pairing-code link would.
    private var iceSnapshot: [ICEServerConfig] = []
    private var localDiscoveryOnly = false
    private let iceClient: ICEConfigClient?
    /// Opens the socket for one pairing code. Injected rather than built here
    /// for the reason every other seam in this file is: a unit test cannot have
    /// a hub, and the URL this resolves against belongs to the application.
    /// Nil on a client with no pairing-code surface, which then simply cannot
    /// watch a code.
    private let connectPairingSocket: ((String) -> SignalingClient)?
    /// Where the pairing room's socket is published for the ONE other reader it
    /// has: the legacy connection the fallback builds. Holding it there rather
    /// than here is what lets that connection outlive this object's attempt —
    /// see `LinkRoomHandle`.
    private let pairingRoomHandle: LinkRoomHandle
    /// **What this client announces in the pairing room it opens.**
    ///
    /// Defaulted to `linkCapsHello`, so iOS, the headless acceptance hosts and
    /// every test built before this seam announce exactly what they announced
    /// before. macOS passes `linkOnlyCapsHello` for the same reason it passes
    /// `legacyFallback: .terminateUnsupported`: this build refuses a legacy
    /// peer, and a client that refuses a lane must not advertise it.
    ///
    /// The two facts are set together in `AppEnvironment` on purpose. Rejecting
    /// `text/1` while still announcing it is the dishonest half-state — the peer
    /// is told it may open a conversation and is then met with silence — and
    /// pairing them here is what makes that combination unreachable.
    private let localHello: (Bool) -> JSONValue
    /// What a second Send does while one message is still waiting. Immutable for
    /// the model's life: a policy that changed mid-session would answer two
    /// presses by two different rules.
    private let pendingMessages: LinkPendingMessagePolicy
    /// What this composition does with a pairing peer that is not exact
    /// `link/1`. Immutable for the model's life: a policy that could change
    /// mid-room would let one peer be answered by two different rules.
    private let legacyFallback: LinkPairingFallbackPolicy

    /// What this composition does with a pairing peer that is not exact
    /// `link/1`, readable so a test can assert the DEFAULT rather than only its
    /// consequences — a behavioural test built through a helper that re-supplies
    /// the argument proves nothing about the value every real caller inherits.
    public var pairingFallbackPolicy: LinkPairingFallbackPolicy { legacyFallback }
    /// Every bounded wait this object arms: the capability window, the relay
    /// warning and the relay deadline. One scheduler so a test can drive all
    /// three without a clock.
    private let scheduler: LinkRecoveryScheduler
    /// Read rather than captured, and injected for the same reason: a deadline
    /// derived from a real clock cannot be asserted.
    private let now: () -> Date
    private var iceTask: Task<Void, Never>?
    /// Times this device's round trip to each relay in the room's pool, calling
    /// back once per relay AS IT ANSWERS.
    ///
    /// Injected for the reason every other seam here is: the real one needs a
    /// live TURN allocation, and every decision made from its output — the
    /// exchange, the choice, the gate, the fallback — is worth testing without
    /// one. Streaming rather than returning a finished map is not a detail: a
    /// single unreachable relay would otherwise hold the whole map, and this
    /// room's, for the full probe timeout.
    private let relayMeasure: RelayNegotiator.Measure
    /// How long the room waits for a PEER's relay map before falling back.
    /// Counted from the moment that peer exists, not from the moment the room
    /// starts measuring — see `RelaySelection.choiceDeadline` and
    /// `armRelayGrace`.
    private let relayChoiceDeadline: TimeInterval
    /// The link attempt that is waiting for the relay gate, if any.
    ///
    /// A link asked for before the gate opened is HELD, not refused and not sent
    /// early: `router.ensure` is what puts the first legal `link/1` request or
    /// offer on the wire, and its own thirty-second request timeout starts with
    /// it. Sending it before the RTC configuration is decided would either race
    /// the choice or start the timeout against a wait the peer knows nothing
    /// about.
    ///
    /// **Every write to this also moves the acceptance gate's reservation**, so
    /// the parked intent and the one peer the gate will admit during the hold
    /// cannot disagree. `didSet` rather than five call sites: the intent is
    /// cleared on gate release, on a peer departure, on attempt replacement and
    /// on terminal teardown, and a reservation left standing past any one of
    /// them would keep admitting a peer this room is no longer building with.
    private var gatedLinkAttempt: (peerId: String, peerLabel: String, generation: Int)? {
        didSet { gate.reserve(gatedLinkAttempt?.peerId) }
    }

    /// Bumped by every attempt, so a request settlement, a projection change or
    /// an availability re-check belonging to an older one changes nothing.
    private var generation = 0
    /// Identifies THIS authentication step to every assembled link, so a stale
    /// async result can never be accepted by a later link to the same peer.
    private var authenticationGeneration = 0
    private var requestObserver: LinkRequestOperation.ObserverToken?
    private var projectionObservers: Set<AnyCancellable> = []
    private var availabilityObserver: AnyCancellable?
    private var surfaceIdleObserver: AnyCancellable?
    /// A message the user typed before the conversation was open. Sent once the
    /// lane accepts it, handed back if the conversation is refused.
    private var pendingMessage: String?
    /// The batches waiting behind the verification boundary, in the order the
    /// user chose them.
    ///
    /// A QUEUE rather than one slot: a second armed batch is a second thing the
    /// user asked for, and replacing the first would lose work with no error and
    /// no way to tell. Published so a view repaints when one is added, released
    /// or cancelled.
    @Published private var armedBatches: [ArmedBatch] = []

    /// One armed batch. `sources` is pristine: `PlaintextSource` is a value type
    /// over a class-held descriptor, so copying the array is what makes every
    /// attempt the driver makes — including a resumed one — start at offset zero
    /// while the pinned descriptor stays the one staging opened.
    private struct ArmedBatch {
        let files: [FileMeta]
        let sources: [PlaintextSource]
    }
    private var peerLabelResolver: ((String) -> String)?
    /// The attempt this object is painting. Held weakly and only to forward
    /// commands: `LinkRoomSession` is the owner and `leave()` is the only exit.
    private weak var attemptBinding: LinkSessionAttempt?

    // MARK: - construction

    /// - Parameters:
    ///   - capabilities: the ROOM's registry, owned by `LanDiscoveryModel`. Read,
    ///     never written: this object announces nothing.
    ///   - receiveDirectory: resolved by the application and snapshotted per
    ///     link. Not created or tested here — an unreachable directory is
    ///     refused by the batch that needs it, where the user can be told which
    ///     transfer failed.
    ///   - requiresVerification: read at the moment the digits arrive, never
    ///     captured, so flipping the preference applies to the next link rather
    ///     than the next launch.
    ///   - iceClient: the code-less `/api/ice`, fetched once and filtered to
    ///     STUN.
    public convenience init(capabilities: PeerCapabilityRegistry,
                            receiveDirectory: @escaping () -> URL,
                            requiresVerification: @escaping () -> Bool,
                            iceClient: ICEConfigClient?,
                            connectPairingSocket: ((String) -> SignalingClient)? = nil,
                            pairingRoomHandle: LinkRoomHandle? = nil,
                            legacyFallback: LinkPairingFallbackPolicy = .adoptLegacySession,
                            localHello: @escaping (Bool) -> JSONValue
                                = linkCapsHello(linkRoomActive:),
                            pendingMessages: LinkPendingMessagePolicy = .replaceWaiting) {
        self.init(capabilities: capabilities,
                  receiveDirectory: receiveDirectory,
                  requiresVerification: requiresVerification,
                  iceClient: iceClient,
                  connectPairingSocket: connectPairingSocket,
                  pairingRoomHandle: pairingRoomHandle,
                  legacyFallback: legacyFallback,
                  localHello: localHello,
                  pendingMessages: pendingMessages,
                  assemble: LinkWorkspaceModel.liveAssembly)
    }

    /// The real composition, and the only place a Workspace link is built.
    static let liveAssembly: Assemble = {
        signaling, peerId, role, iceServers, relayOnly, authenticationGeneration,
        receiveDirectory, admission, initialSignal, renewal in
        LinkSessionFactory.make(signaling: signaling,
                                peerId: peerId,
                                role: role,
                                iceServers: iceServers,
                                // The ROOM's answer, never this layer's. A
                                // same-network room is STUN-only and host
                                // candidates are the point; a pairing room that
                                // was issued a relay must not spend the ICE
                                // timeout on direct candidates first.
                                iceTransportPolicy: relayOnly ? .relay : .all,
                                authenticationGeneration: authenticationGeneration,
                                receiveDirectory: receiveDirectory,
                                admission: admission,
                                initialSignal: initialSignal,
                                renewal: renewal)
    }

    init(capabilities: PeerCapabilityRegistry,
         receiveDirectory: @escaping () -> URL,
         requiresVerification: @escaping () -> Bool,
         iceClient: ICEConfigClient?,
         connectPairingSocket: ((String) -> SignalingClient)? = nil,
         pairingRoomHandle: LinkRoomHandle? = nil,
         // Defaulted, so every existing caller — the paused iOS composition, the
         // headless acceptance hosts, every test built before this seam — keeps
         // the behaviour it had. Only a composition that says so gets the other
         // one.
         legacyFallback: LinkPairingFallbackPolicy = .adoptLegacySession,
         localHello: @escaping (Bool) -> JSONValue = linkCapsHello(linkRoomActive:),
         pendingMessages: LinkPendingMessagePolicy = .replaceWaiting,
         scheduler: LinkRecoveryScheduler = LinkDispatchRecoveryScheduler(),
         now: @escaping () -> Date = Date.init,
         // The real probe, as a literal rather than a `static let` beside
         // `liveAssembly`: a stored property of a `@MainActor` type is
         // main-actor isolated, and a default argument is evaluated in the
         // caller's isolation — which is an error under the Swift 6 language
         // mode. Nothing in the closure touches this object.
         relayMeasure: @escaping RelayNegotiator.Measure = { pool, sink in
             await RelayProbe.measureAll(pool, sink: sink)
         },
         relayChoiceDeadline: TimeInterval = RelaySelection.choiceDeadline,
         assemble: @escaping Assemble) {
        self.capabilities = capabilities
        self.receiveDirectory = receiveDirectory
        self.requiresVerification = requiresVerification
        self.iceClient = iceClient
        self.connectPairingSocket = connectPairingSocket
        // Defaulted to a private one rather than to a shared singleton: a model
        // with no app-supplied handle still owns its room's socket, it simply
        // has no legacy path to hand it to.
        self.pairingRoomHandle = pairingRoomHandle ?? LinkRoomHandle()
        self.legacyFallback = legacyFallback
        self.localHello = localHello
        self.pendingMessages = pendingMessages
        self.scheduler = scheduler
        self.now = now
        self.relayMeasure = relayMeasure
        self.relayChoiceDeadline = relayChoiceDeadline
        self.assemble = assemble

        // Both predicates run on the SOCKET's delivery queue, so neither may
        // touch the main actor. `LinkSocketBox` and `PeerCapabilityRegistry` are
        // lock-guarded for exactly that reason, and `SignalingClient.selfId` has
        // its own lock. Read at call time rather than captured: the socket is
        // replaced on every reconnect, and a peer's announcement can arrive
        // after the roster row it belongs to.
        let gate = self.gate
        let socketBox = self.socketBox
        let active = self.activeCapabilities
        let consent = self.consent
        active.registry = capabilities
        self.admission = LinkAdmission(
            selfId: { socketBox.selfId },
            supportsLink: { active.supportsLink($0) },
            canAcceptLink: { gate.accepts($0) },
            requiresConsent: { _ in consent.required })

        self.session = LinkRoomSession(admission: admission) { [weak self] peerId, role, signal in
            guard let self else {
                // Structurally unreachable: this object owns the router that
                // drives the session, and both stop with it. The honest fallback
                // is still an assembly, so the room is not left claiming a link
                // that was never built — `LinkRoomSession.begin` has no failure
                // path — and the only way to produce one without an owner would
                // be a second composition. There is none.
                // nonlocalized: a developer assertion for a structurally unreachable state
                preconditionFailure("LinkRoomSession outlived its LinkWorkspaceModel")
            }
            return self.buildAssembly(peerId: peerId, role: role, initialSignal: signal)
        }
    }

    /// The router for the room that is currently attached, or nil.
    ///
    /// Built per ROOM rather than once, because `LinkRoomRouter` reads its
    /// capability registry at construction and a code room's registry is its
    /// own. One router at a time is the same one-room rule everything else here
    /// obeys; `attach` is the only place one is made.
    private var router: LinkRoomRouter? {
        // A prompt belongs to the router that raised it. A detached router's
        // queue may never drain again, so its withdrawal cannot be waited for.
        didSet { if router !== oldValue { inboundAsk = nil } }
    }

    private func makeRouter(_ capabilities: PeerCapabilityRegistry) -> LinkRoomRouter {
        LinkRoomRouter(admission: admission,
                       capabilities: capabilities,
                       session: session,
                       scheduler: scheduler,
                       onAsk: { [weak self] source, event in
                           self?.routerAskChanged(event, from: source)
                       })
    }

    // MARK: - the inbound consent prompt (A23)

    private func routerAskChanged(_ event: LinkRoomRouter.AskEvent, from source: LinkRoomRouter) {
        guard source === router else { return }
        switch event {
        case let .raised(promptId, peerId):
            // Never over a live attempt: the room would already have answered
            // `busy`, and this is the main-actor half of that rule.
            guard !connection.isActive else {
                source.declineAsk(promptId: promptId)
                return
            }
            inboundAsk = LinkInboundAsk(id: promptId, peerId: peerId,
                                        peerLabel: peerLabelResolver?(peerId) ?? peerId)
        case let .withdrawn(promptId):
            if inboundAsk?.id == promptId { inboundAsk = nil }
        }
    }

    /// **The user accepted the device that asked.**
    ///
    /// The order is the consent: the app's authoritative gate first — it claims
    /// the surface and navigates to it, which is the move from arrival to
    /// accept — then a new attempt, which discards whatever text the ended page
    /// still held (the prompt said so), then the room's claim. A refusal at any
    /// step answers the peer `busy`; nothing is built for it.
    public func acceptInboundAsk() {
        guard let pending = inboundAsk else { return }
        inboundAsk = nil
        guard let router else { return }
        guard !connection.isActive else {
            router.declineAsk(promptId: pending.id)
            return
        }
        if let shouldAcceptLink, !shouldAcceptLink(pending.peerId) {
            router.declineAsk(promptId: pending.id)
            return
        }
        beginAttempt(peerLabel: pending.peerLabel)
        guard router.acceptAsk(promptId: pending.id) else {
            // The peer withdrew, or the room changed, in the instant between the
            // prompt and the tap. The surface was already claimed, so the user
            // is shown that the connection is gone rather than a blank page.
            session.end()
            finish(.closed)
            return
        }
        connection = .establishing(sas: nil)
    }

    /// The user declined. The peer is told `busy`, and the same ask is not put
    /// to the user again while its own window is open.
    public func declineInboundAsk() {
        guard let pending = inboundAsk else { return }
        inboundAsk = nil
        router?.declineAsk(promptId: pending.id)
    }

    // MARK: - the room's socket

    public func roomDidConnect(_ signaling: SignalingClient, mode: NearbyDiscoveryMode) {
        localDiscoveryOnly = mode == .localNetwork
        if localDiscoveryOnly {
            // An HTTP response from an earlier server list must never seed a
            // local connection, even if that request ignores cancellation.
            iceTask?.cancel()
            iceTask = nil
            iceSnapshot = []
        }
        roomDidConnect(signaling)
    }

    public func roomDidConnect(_ signaling: SignalingClient) {
        // An OPEN link belongs to the epoch it was admitted under. Attaching the
        // router here would bump that epoch and end it — see invariant 2 — so
        // the new socket waits, and `attachPending` takes it when the link is
        // over. A PAIRING room is the same rule for a different reason: this
        // object routes one room at a time, and the code room is the one the
        // user is looking at.
        guard !holdsLiveLink, pairing == nil else {
            pendingSocket = signaling
            return
        }
        attach(signaling, ice: nil)
    }

    public func roomDidDisconnect() {
        // A pairing room is not the discovery model's to end. Its socket is this
        // object's own and its lifetime is the code's.
        guard pairing == nil else {
            pendingSocket = nil
            return
        }
        pendingSocket = nil
        iceTask?.cancel()
        iceTask = nil
        guard !holdsLiveLink else {
            // The lanes are an SCTP association; they do not need the room. What
            // is gone is the ability to recover this link if the transport dies
            // too, and the screen says exactly that rather than pretending.
            signalingLost = true
            return
        }
        let wasAttempting = connection.isActive
        // Nothing has published, so this establishment cannot finish: its answer
        // and its candidates have nowhere to go. Fail closed rather than leave
        // the room connecting to a peer nothing can reach.
        router?.detach()
        router = nil
        session.end()
        attached = nil
        socketBox.client = nil
        if wasAttempting { finish(.roomLost) }
    }

    /// Route one room, and record the ICE a link built in it must use.
    ///
    /// `ice` is nil for the code-less same-network room, whose configuration is
    /// fetched once per process and filtered to STUN — see `loadICEIfNeeded`.
    /// A pairing room passes its own, credentials included, because a code is
    /// the authorisation that pays for relayed bytes.
    /// - Parameter awaitingRoomICE: this is a PAIRING room whose own `/api/ice`
    ///   answer is still in flight. It is not the same nil as the same-network
    ///   room's, and the difference is which fetch the room is entitled to: a
    ///   code room must not fall back to the code-less STUN snapshot, so this
    ///   suppresses `loadICEIfNeeded`. `applyPairingICE` installs `roomICE`
    ///   directly rather than re-attaching, because a second `attach` would bump
    ///   the router's epoch and end whatever it had already claimed.
    private func attach(_ signaling: SignalingClient,
                        ice: ICEConfig?,
                        capabilities roomCapabilities: PeerCapabilityRegistry? = nil,
                        holdingRelayGate: Bool = false,
                        awaitingRoomICE: Bool = false) {
        let registry = roomCapabilities ?? capabilities
        activeCapabilities.registry = registry
        // Consent is a same-network rule. A pairing room supplies its own
        // registry, and the code both people exchanged is its consent.
        consent.setSameNetworkRoom(roomCapabilities == nil)
        router?.detach()
        router = makeRouter(registry)
        attached = signaling
        socketBox.client = signaling
        signalingLost = false
        if let ice {
            // Resolved with NO choice yet, and through `RelaySelection` rather
            // than by reading `ice.iceServers` alone. That single line is the
            // defect this batch exists for: the pool the server just issued was
            // dropped here, so a code room reached WebRTC with the legacy
            // top-level TURN and — for an account whose "only my nodes" setting
            // withholds that entry — with no TURN at all. The fallback now folds
            // the pool in, capped, and stays relay-only whenever anything in it
            // relays. `applyRelayChoice` replaces this the moment the two peers
            // agree on one relay.
            let resolved = RelaySelection.resolve(ice, chosen: nil)
            roomICE = RoomICE(config: ice, servers: resolved.servers,
                              relayOnly: resolved.relayOnly, chosenRelayID: nil)
        } else {
            roomICE = nil
        }
        router?.attach(to: signaling, holdingHandoff: holdingRelayGate)
        if ice == nil, !awaitingRoomICE { loadICEIfNeeded() }
    }

    private func attachPending() {
        guard let socket = pendingSocket else { return }
        pendingSocket = nil
        attach(socket, ice: nil)
    }

    /// What a link built in the CURRENT room is configured with.
    ///
    /// Nil means the same-network room, whose STUN-only snapshot is
    /// `iceSnapshot`. A pairing room's is per code and is never cached across
    /// codes: TURN credentials are ephemeral and one code's must never build
    /// another's link.
    private struct RoomICE {
        /// The room's whole `/api/ice` answer, kept so a relay choice that
        /// settles AFTER the room was attached can be resolved against the pool
        /// the credentials were actually issued for. Never re-fetched and never
        /// carried across codes.
        let config: ICEConfig
        let servers: [ICEServerConfig]
        let relayOnly: Bool
        /// The relay the two peers converged on, or nil before they had.
        ///
        /// Kept because a RENEWAL has to resolve a freshly issued pool the same
        /// way this one was resolved. Re-running the choice against new
        /// credentials would let a migration land on a different relay from the
        /// one the peer is still using — two hops, and roughly twice the
        /// metered bandwidth, for a link that had already agreed.
        let chosenRelayID: String?
    }
    /// Held for the whole room rather than per attempt, which is what makes a
    /// REPLACEMENT transport reuse the relay the first one converged on:
    /// `buildAssembly` reads this, and a rebuild goes through the same path.
    private var roomICE: RoomICE? {
        // Published for the ONE reader that is not on the main actor: a
        // `link:§8` rebuild, built on the recovery coordinator's thread. Every
        // assignment goes through here — the first resolution, the relay
        // choice, and a renewal commit — so the box can never lag the room.
        didSet { renewICEBox.set((roomICE?.servers ?? []).map(rtcServer)) }
    }

    /// Whether an authenticated link has published and has not ended.
    private var holdsLiveLink: Bool { session.isPublished }

    /// Whether the SAME-NETWORK room's observer callbacks own the router.
    ///
    /// Both callbacks below arrive from `LanDiscoveryModel`, which announces its
    /// roster to every registered observer and knows nothing about which room
    /// this object is actually routing. While a pairing code owns the router,
    /// the ids in those announcements belong to the OTHER room — and a peer id
    /// means nothing outside the room that issued it, which is the same rule
    /// `PairingRoom` is built on.
    ///
    /// Acting on them anyway is not inert: `LinkRoomRouter.rosterChanged`
    /// cancels a pending request whose target is absent from the roster it is
    /// given, and a same-network roster never contains a pairing peer. So one
    /// ordinary LAN refresh — a device appearing, a device leaving, or the empty
    /// list a reconnecting room publishes — cancelled the request a code room
    /// had in flight, which is exactly the macOS-to-Web pairing attempt that
    /// oscillated until the app was restarted.
    ///
    /// The pairing room is not left without either signal: its own socket feeds
    /// `pairingRosterChanged` and `router.peerLeft` directly — see
    /// `openPairingRoom` — so what this drops is the announcement from a room
    /// that has no say, never the one from the room being routed.
    ///
    /// Same guard, and the same reason, as `roomDidConnect`/`roomDidDisconnect`.
    private var lanObserverOwnsRouter: Bool { pairing == nil }

    /// The roster changed. Forwarded so the router can withdraw an ask to a
    /// device that vanished. Never a teardown: representative presence is not
    /// physical-link authority.
    public func roomRosterChanged(peerIds: Set<String>) {
        guard lanObserverOwnsRouter else { return }
        router?.rosterChanged(peerIds: peerIds)
    }

    /// A server `left(peer)` frame: physical departure authority, and the one
    /// signal that may end the exact lifecycle bound to that id.
    ///
    /// Authority over the room it came FROM. A same-network departure is not
    /// authority over a link established in a pairing room, and the ids are not
    /// even comparable across the two.
    public func roomPeerLeft(_ peerId: String) {
        guard lanObserverOwnsRouter else { return }
        router?.peerLeft(peerId)
    }

    // MARK: - a pairing-code room

    /// How long a joined code waits for its peer to say what it speaks.
    ///
    /// The same five seconds `RealtimeConnectionFactory.connectNearby` already
    /// waits for `text/1`, and for the same reason: a hello is an unacknowledged
    /// frame that repeats a bounded number of times, so the window has to cover
    /// the retries and no more. What elapses at the end of it is not an error —
    /// it is the answer "this peer is legacy", and the legacy path takes the
    /// room.
    public static let pairingCapabilityWait: TimeInterval = 5

    /// One pairing-code room, as this object holds it.
    ///
    /// Everything in here is scoped to ONE code. The registry above all: a peer
    /// id means nothing outside the room that issued it, and TURN credentials
    /// are ephemeral, so nothing here is reused across codes.
    private final class PairingRoom {
        let code: String
        /// The role the LEGACY path must use if the fallback fires. It is the
        /// verb the user pressed — creating a code offers, joining one answers —
        /// and it is not `linkRole`'s: that rule is the link's and is computed
        /// from the two room ids.
        ///
        /// It is the ONE thing about the fallback the user still decides, and it
        /// is not a product choice: which of the two actions they took is a fact,
        /// not a question. Which LANE the fallback runs is no longer theirs —
        /// see `legacyFallbackMode`.
        let legacyRole: Role
        let signaling: SignalingClient
        let capabilities: PeerCapabilityRegistry
        /// This room's `/api/ice` answer, or nil while that answer is still in
        /// flight.
        ///
        /// Nil is a real state now, and it is the point of this room's shape:
        /// the socket is opened and joined in the same turn the fetch starts, so
        /// for one round trip the room exists, has a roster, and has no
        /// configuration to build anything with. `applyPairingICE` is the one
        /// writer, exactly once per room.
        var config: ICEConfig?
        /// The room's relay-RTT exchange, or nil when there is nothing to
        /// exchange: the answer has not arrived yet, or it named no pool — every
        /// same-network room, and a code the server issued no pool for. Nil for
        /// an empty pool is what makes the LAN case immediate rather than merely
        /// fast: no gate is ever held, so nothing waits.
        var negotiator: RelayNegotiator?
        /// Where the peer's relay maps go while `negotiator` does not exist yet.
        /// See `LinkRelayInbox`: joining before the pool is known is what creates
        /// the window, and dropping what lands in it would decide the room's
        /// relay on one side's measurements alone.
        let relayInbox = LinkRelayInbox()
        /// Whether the relay choice has settled (or timed out) for THIS room.
        ///
        /// Starts false for every room, including one that will turn out to have
        /// no pool at all: until `/api/ice` answers, "is there anything to
        /// choose?" is itself unanswered, and an open gate would let a link be
        /// built on no configuration. `applyPairingICE` opens it immediately for
        /// a pool-less answer, which is what keeps a STUN-only code as immediate
        /// as it was.
        var relayGateOpen = false
        /// The peer whose bounded relay grace is running, or nil when nobody is
        /// here to wait for.
        ///
        /// A room with no peer waits INDEFINITELY, on purpose: there is no link
        /// to build, so nothing the fallback would unblock. Arming the grace at
        /// room open instead — which is what this replaced — expires it while
        /// the other person is still typing the code, and the late peer's first
        /// legal frame then lands on an already-open gate with no map behind it.
        var relayGracePeer: String?
        /// Which grace is current. Bumped every time one is armed, retargeted or
        /// abandoned, and carried by the parked wait so a superseded one can
        /// recognise itself.
        ///
        /// Identity alone cannot: a peer that leaves the roster and comes back
        /// under the SAME id arms a second grace while the first is still parked,
        /// and the first would then find its own id in `relayGracePeer` and
        /// release the gate on a deadline that started before the departure. That
        /// is the stale-deadline release this whole peer scoping exists to
        /// prevent, reached by the one route the id check cannot see.
        var relayGraceToken = 0
        /// Peers this room has already told about its map. `peerJoined`
        /// broadcasts, so asking twice would put the same map on the wire twice
        /// for every roster frame the room sees.
        var greetedForRelay: Set<String> = []
        /// The peers the room's LAST roster frame named. The room's own record of
        /// who is here, kept because a departure is otherwise invisible: the hub
        /// sends `left` only for a physical disconnect, and a peer can leave the
        /// roster without one — see `pairingRosterChanged`.
        var roster: Set<String> = []
        /// Where the newest roster frame this room has APPLIED sat in DELIVERY
        /// order, as `PeerCapabilityRegistry.rosterDelivered()` stamped it.
        ///
        /// The room hears its rosters on the socket's delivery queue and acts on
        /// them one `Task { @MainActor }` later, and those two orders are not the
        /// same order: two frames delivered back to back are two independent
        /// hops, and the room has no other way to tell which of them the hub
        /// actually sent last. Everything a roster does — retiring a departed
        /// peer's grace and its merged map, withdrawing an ask, replacing
        /// `roster` — is destructive and unrecoverable, so applying the older of
        /// two frames after the newer would delete state the room had already
        /// correctly rebuilt.
        ///
        /// Zero, not nil: `rosterDelivered()` counts from one, so the first
        /// frame of every room is strictly newer than this and nothing has to
        /// special-case an empty room.
        var appliedRosterPosition = 0
        var announcer: LinkCapabilityAnnouncer?
        var capsSubscription: SignalSubscription?
        /// The per-peer capability windows. Cancelled the moment a peer is
        /// decided, which is why they are kept APART from the relay bound: that
        /// bound belongs to the room's credential and outlives every decision
        /// made in it.
        var timers: [LinkRecoveryTimer] = []
        /// The bounded capability-hello retries this room owes its peers.
        ///
        /// Their OWN array, beside the capability windows rather than inside
        /// them, because the two are cancelled by different facts: a window ends
        /// when one peer is decided, and these end when the room does. Folding
        /// them together would have the first peer's decision silence the hellos
        /// still owed to a second peer in the same room.
        var capsTimers: [LinkRecoveryTimer] = []
        /// The relayed link's warning and deadline. Cancelled only when the room
        /// itself ends.
        var relayTimers: [LinkRecoveryTimer] = []
        /// The INDEPENDENT `lastUserDataAt` clock this room's renewal decisions
        /// are made from.
        ///
        /// Per room, and never the existing surface-idle flag: that one is
        /// refreshed by the window being in front, so deriving a renewal from
        /// it would let a link nobody is using renew its credential forever —
        /// which is exactly what `relay-renew/1` §0.3 says renewal is not.
        let renewActivity = RelayRenewActivityClock()
        /// The live renewal controller for this room's link, if one has been
        /// attached. Cleared with the room, and with every link that ends.
        var renewController: RelayRenewController?
        /// The authentication the current controller belongs to.
        ///
        /// Kept so a `link:§8` rebuild can be told apart from a NEW link. The
        /// two look alike from here — both arrive as a published transport for
        /// the same peer — and treating a rebuild as new would construct a
        /// second controller, reset the epoch counter to zero, and make an
        /// aborted epoch's signed messages replayable into the next attempt.
        /// That is precisely what `relay-renew/1` §1 forbids, and it is why
        /// the counter is documented as surviving a rebuild.
        var renewIdentity: LinkIdentity?
        /// The sink lane events report user data to, from any thread. Created
        /// with the room so it exists before any link does.
        let renewSink: RelayRenewUserDataSink
        /// Whether the renewal margin of the CURRENT boundary has opened.
        ///
        /// Remembered by the room, because the margin timer is armed when the
        /// room's credential arrives — which is before anybody has opened or
        /// authenticated a link, and so routinely before a controller exists to
        /// be told. A timer that fired into `renewController == nil` and was
        /// forgotten would leave the controller built later believing its
        /// margin had never opened, and it would then refuse every user-data
        /// re-evaluation for the rest of the link. Reset only when a new
        /// boundary is armed.
        var renewMarginOpen = false
        /// Peers this room has already decided about, so a second roster frame
        /// cannot start a second capability window or a second fallback.
        var decided: Set<String> = []
        /// Peers this room has heard a real capability HELLO from, empty or not.
        ///
        /// The registry cannot answer this: `announcements(for:)` returns an
        /// empty array both for a peer that announced `{"caps":[]}` and for one
        /// that has never said anything, and those are opposite facts —
        /// the first is a peer stating it speaks none of these, the second is a
        /// peer that has not spoken yet. The room sees the difference (the
        /// listener's `announced` flag) and is the only thing that can remember
        /// it, so it does.
        ///
        /// Read by exactly one rule: whether a non-`link/1` peer is decidable
        /// NOW or is still owed the rest of its capability window. A peer that
        /// has revoked its capabilities has given its answer; a silent one has
        /// not.
        var spoke: Set<String> = []
        var resolved = false

        init(code: String, legacyRole: Role,
             signaling: SignalingClient, capabilities: PeerCapabilityRegistry) {
            self.code = code
            self.legacyRole = legacyRole
            self.signaling = signaling
            self.capabilities = capabilities
            self.renewSink = RelayRenewUserDataSink(clock: renewActivity)
        }

        /// Main-actor isolated because `LinkCapabilityAnnouncer` is, and the
        /// only caller — `endPairingRoom` — already is too.
        @MainActor
        func retire() {
            timers.forEach { $0.cancel() }
            timers.removeAll()
            capsTimers.forEach { $0.cancel() }
            capsTimers.removeAll()
            relayTimers.forEach { $0.cancel() }
            relayTimers.removeAll()
            // Terminal and idempotent. Every renewal timer, the demux handler
            // and the transport's epoch flag go with it, so no late
            // `setConfiguration` completion, retransmit or grant can reach a
            // room that is over.
            renewController?.close()
            renewController = nil
            renewIdentity = nil
            renewSink.attach(nil)
            capsSubscription?.cancel()
            capsSubscription = nil
            announcer?.stop()
            announcer = nil
            capabilities.reset()
            // Nothing will ever merge what is still parked in it, and the frames
            // are this code's. A room that ends holding them would carry one
            // rendezvous's measurements into whatever the object does next.
            relayInbox.retire()
        }
    }

    private var pairing: PairingRoom?
    private var pairingTask: Task<Void, Never>?

    /// Join a pairing code and watch it for a peer that speaks `link/1`.
    ///
    /// ## What this owns that nothing did before
    ///
    /// **The socket.** `RealtimeConnectionFactory.make` opens one inside the call
    /// that builds a legacy connection, so before this there was no room object
    /// above a code and therefore nowhere for a long-lived link to live. This is
    /// that object: one socket per code, opened here, routed by the same
    /// `LinkRoomRouter` the same-network room uses, and handed to the legacy path
    /// intact when the peer turns out not to speak the protocol.
    ///
    /// **The credential's lifetime.** A relayed link is bounded by the TURN REST
    /// expiry `/api/ice` issued — see `RelayDeadline` — and this arms both the
    /// warning and the terminal deadline from it. Without that a relayed link
    /// would run on past the grant it was issued under, on an allocation that
    /// may persist for an unmeasured time and then stop moving bytes with
    /// nothing to tell the user why — see `RelayDeadline` for what the expiry
    /// does and does not do to an existing allocation.
    ///
    /// ## The three outcomes, and none of them is a guess
    ///
    ///  1. The peer announces exact `link/1` inside `pairingCapabilityWait`: the
    ///     router is asked to establish, and everything afterwards is the same
    ///     unified session the same-network room produces.
    ///  2. The peer announces something else, or nothing, before the window
    ///     elapses: `adoptLegacyRoom` is called with the room's own socket, peer
    ///     and configuration, and this object steps out of the way.
    ///  3. The code could not be joined at all: `.ended(.roomUnavailable)`.
    ///
    /// **There is no `mode` parameter, and that is the product decision this
    /// carries.** A pairing code names a rendezvous, not a kind of transfer: the
    /// server mints one code for both, the Web has exactly one Create and one
    /// Enter action, and asking a macOS user to pick "messages" or "files"
    /// before there is a peer was asking them to guess what a stranger's client
    /// speaks. Outcome 1 never needed the answer — one link carries both lanes.
    /// Outcome 2 does, and it is now derived from evidence rather than from a
    /// question; see `legacyFallbackMode`.
    ///
    /// - Parameters:
    ///   - code: the live pairing code, already minted or typed.
    ///   - legacyRole: what the fallback must use — see `PairingRoom.legacyRole`.
    ///   - files/sources: a batch to arm, exactly as `connect` arms one.
    @discardableResult
    public func watchPairingCode(_ code: String,
                                 legacyRole: Role,
                                 files: [FileMeta] = [],
                                 sources: [PlaintextSource] = []) -> Bool {
        guard !connection.isActive, pairing == nil else { return false }
        guard let iceClient, let connect = connectPairingSocket else { return false }

        // A new rendezvous replaces the old one's answer. Left standing, the
        // previous room's code would still be offered as "the same code" beside
        // a session that has nothing to do with it.
        handedOverPairing = nil
        // And the previous room's REFUSAL goes with it, for the same reason: a
        // new code is a new question, and "the other device is too old" is an
        // answer about a peer that is not in this room.
        unsupportedPairingPeer = false
        pairingPeerIsCli = false
        beginAttempt(peerLabel: code)
        if !files.isEmpty { armBatch(files: files, sources: sources) }
        connection = .watching(code: code)

        let mine = generation

        // **The join and the configuration are started together, not in order.**
        //
        // Joining a room needs a code and a socket; it does not need an ICE
        // server, a TURN credential or a relay pool. Waiting for `/api/ice`
        // first cost every pairing one serial round trip before the hub had even
        // been told this side exists — so the roster, the capability hellos and
        // the peer's own announcement all started a fetch late, on both the
        // creating and the joining side.
        //
        // What the wait was really protecting is the CONFIGURATION a transport
        // is built from, and that is protected by the room's own relay gate
        // rather than by the order of these two lines: `openPairingRoom` attaches
        // the router with its handoff held and leaves `relayGateOpen` false, so
        // no `link/1` frame reaches the wire and no inbound establishment is
        // handed off until `applyPairingICE` has installed one. Nothing that
        // reads ICE runs any earlier than it did; everything that does not,
        // runs a round trip sooner.
        openPairingRoom(code: code, legacyRole: legacyRole,
                        connect: connect, generation: mine)
        pairingTask = Task { [weak self] in
            let config = try? await iceClient.fetch(code: code)
            await MainActor.run {
                // `pairing` is the room this answer belongs to. Nil means it has
                // already ended — a socket that closed before the fetch
                // returned, or the user leaving — and that room's ending is the
                // truthful one, so a late answer must not overwrite it.
                guard let self, self.generation == mine, self.pairing != nil else { return }
                self.pairingTask = nil
                guard let config else {
                    // No configuration is no room: the code could not be
                    // resolved, so the socket this object opened for it is
                    // closed by `finish` and the ending is the same one a code
                    // that never joined produced.
                    self.finish(.roomUnavailable)
                    return
                }
                self.applyPairingICE(config, generation: mine)
            }
        }
        return true
    }

    private func openPairingRoom(code: String,
                                 legacyRole: Role,
                                 connect: (String) -> SignalingClient,
                                 generation mine: Int) {
        let socket = connect(code)
        // Its OWN registry, and the room rule is read at call time so a scope
        // change takes effect on the next decision rather than the next launch.
        let capabilities = PeerCapabilityRegistry(
            linkRoomActive: { linkRoomActive(isCodelessRoom: false) })
        let room = PairingRoom(code: code, legacyRole: legacyRole,
                               signaling: socket, capabilities: capabilities)
        // Built here, before anything is listening, so the very first frame the
        // room delivers can already be routed into it. The NEGOTIATOR behind it
        // cannot be — its pool is the answer this room is still waiting for — so
        // what is installed now is the inbox that holds maps for it.
        let inbox = room.relayInbox
        room.announcer = LinkCapabilityAnnouncer(
            registry: capabilities,
            linkRoomActive: { linkRoomActive(isCodelessRoom: false) },
            send: { [weak socket] peerId, signal in socket?.sendSignal(to: peerId, data: signal) },
            // The composition's own hello — see `localHello`. A pairing room and
            // the code-less room must announce the SAME thing: a client that
            // withdrew `text/1` on one and kept it on the other would be two
            // different clients depending on how it was reached.
            hello: localHello)
        // A listener, never an interceptor: a hello must keep travelling to
        // whatever else is on this socket, and it must not compete with the link
        // router for a frame.
        //
        // **The recording is SYNCHRONOUS, and that is the whole fix.** This
        // listener is registered before `attach` installs the router, and
        // interceptors run in registration order on the delivery queue — so
        // whatever is written here is already visible to
        // `LinkRoomRouter.intercept`'s `supports(from, LINK_CAPABILITY)` gate,
        // for this frame and for every frame behind it in the same burst. The
        // previous shape recorded inside the main-actor hop below, which made
        // that ordering guarantee worthless: a peer that broadcast its caps and
        // established on the same roster event — the ordinary case whenever the
        // browser is the initiator, which the id comparison makes it about half
        // the time — had its offer gated on state that had not been written yet.
        // The router passed it, no legacy handler existed to catch it, and it
        // was dropped with no reply at all.
        //
        // The registry is lock-guarded and `@unchecked Sendable` precisely so it
        // can be written from this queue and read from the main actor; the room
        // object and every decision made from it stay on the main actor below.
        room.capsSubscription = socket.addSignalListener { [weak self, weak capabilities, weak inbox] from, data in
            // First, and unconditionally: the relay map rides the same envelope
            // as a capability hello and is neither a hello nor an establishment
            // frame, so every other branch below would drop it. The inbox
            // validates the payload itself — schema, finiteness and range —
            // and ignores everything that is not a map, which is every real
            // WebRTC signal on this socket. It routes to the negotiator when
            // there is one and holds the frame when there is not yet.
            inbox?.handleSignal(from: from, data: data)
            // The relayium CLI joined this code room. Decided on the spot rather
            // than waited out: the CLI exits on our own capability hello about
            // 0.2 s from now, and every second of `pairingCapabilityWait` after
            // that is spent to reach the same answer with the WRONG sentence —
            // "the other device is running an older version" is about a peer
            // that is not in this room. Placed after the relay inbox so no frame
            // that reaches a handler today stops reaching it; a CLI handshake is
            // not a relay map, so the inbox ignores it either way.
            if CliPeerSignal.isHandshake(data) {
                Task { @MainActor in
                    guard let self, self.generation == mine else { return }
                    self.refuseUnsupportedPairingPeer(peerId: from, generation: mine, isCli: true)
                }
                return
            }
            guard let capabilities else { return }
            let announced = capabilities.record(peerId: from, signal: data)
            // Not a hello, but possibly proof of the same thing — see
            // `recordProvenLink`. A `link`-generation frame from a peer that has
            // said nothing means its hello never arrived, and dropping the frame
            // would strand a peer that did everything right.
            let proven = announced ? false : capabilities.recordProvenLink(peerId: from, signal: data)
            guard announced || proven else { return }
            Task { @MainActor in
                guard let self, self.generation == mine, let room = self.pairing else { return }
                // Only a real hello retires the retries this side owes: proof
                // read off an establishment frame says what the peer speaks, not
                // that it has heard us.
                if announced {
                    room.announcer?.didHearFrom(peerId: from)
                    // Recorded even when the hello was EMPTY — especially then.
                    // See `PairingRoom.spoke`.
                    room.spoke.insert(from)
                }
                self.pairingPeerAnnounced(from, generation: mine)
            }
        }
        // **Stamped HERE, on the delivery queue, for the same reason the hello
        // above is recorded here rather than in the hop below.**
        //
        // This closure and that listener are the two clocks: an announcement is
        // written inline on this queue, a roster reaches the room through its
        // own `Task { @MainActor }`. Reading the roster's position after that
        // hop would read it against announcements the frame never saw, which is
        // no ordering at all. Taken here, it is the frame's real place in
        // delivery, and `retain(_:preservingAnnouncementsAfter:)` can tell an
        // announcement this roster was entitled to answer from one still in
        // flight behind it.
        //
        // It is also what makes two roster frames comparable to each other:
        // see `PairingRoom.appliedRosterPosition`.
        //
        // A registry that has gone means its room has, and the hop below would
        // find no room to change.
        socket.onPeers = { [weak self, weak capabilities] peers in
            guard let position = capabilities?.rosterDelivered() else { return }
            Task { @MainActor in
                guard let self, self.generation == mine else { return }
                self.pairingRosterChanged(peers, deliveredAt: position)
            }
        }
        socket.onClose = { [weak self] in
            Task { @MainActor in self?.pairingRoomClosed(generation: mine) }
        }
        socket.onPeerLeft = { [weak self] peerId in
            Task { @MainActor in
                guard let self, self.generation == mine else { return }
                self.router?.peerLeft(peerId)
                self.relayPeerLeft(peerId, generation: mine)
            }
        }

        pairing = room
        // Published for the fallback BEFORE anything can decide the peer is
        // legacy: `adoptLegacyRoom` runs on a later turn, and a handle that were
        // still empty then would make the fallback refuse a room it is holding.
        pairingRoomHandle.signaling = socket
        // The gate is installed by `attach`, in the same call that installs the
        // router's interceptor, so a peer whose offer arrives on the room's very
        // first frame is held rather than assembled on an undecided config.
        //
        // Held UNCONDITIONALLY here, because at this instant the room does not
        // know whether it has a pool — or a configuration at all. The pool-less
        // answer releases it in the same turn it arrives (`applyPairingICE`), so
        // a STUN-only code is held for the fetch and not a moment longer.
        attach(socket, ice: nil, capabilities: capabilities,
               holdingRelayGate: true, awaitingRoomICE: true)
    }

    /// **This room's `/api/ice` answer arrived: configure everything that needed
    /// it, and let go of everything that was waiting for it.**
    ///
    /// Exactly once per room — `config == nil` is the guard, not a flag — and
    /// only for the room the answer was fetched for. The generation stamp says
    /// "this attempt" and `pairing`'s identity says "this room"; a code that was
    /// left and re-watched fails both.
    ///
    /// Everything below used to run inside `openPairingRoom`, in the turn AFTER
    /// the fetch. Nothing here has moved earlier: the deadline, the pool, the
    /// probes and the transport configuration all still start from the answer.
    /// What moved is the socket, which needed none of them.
    private func applyPairingICE(_ config: ICEConfig, generation mine: Int) {
        guard generation == self.generation, let room = pairing, room.config == nil else { return }
        room.config = config

        // A peer already decided to be legacy while this was in flight. The
        // hand-over gives the legacy path this room's configuration, so it could
        // not run without one — see `fallBackToLegacy`. It runs FIRST: a room
        // being handed away wants no negotiator, no probes and no relay timers.
        if let deferred = deferredLegacyFallback, deferred.generation == mine {
            deferredLegacyFallback = nil
            fallBackToLegacy(peerId: deferred.peerId, generation: mine)
            // The fallback took the room, cleared `pairing` and left the socket
            // to the legacy connection. Nothing below has a room to configure.
            guard pairing === room else { return }
        }

        // Resolved with NO choice yet, exactly as `attach` did it for a room
        // whose configuration was already in hand: the pool is folded in,
        // capped, and stays relay-only whenever anything in it relays.
        // `applyRelayChoice` replaces this the moment the two peers agree.
        let resolved = RelaySelection.resolve(config, chosen: nil)
        roomICE = RoomICE(config: config, servers: resolved.servers,
                          relayOnly: resolved.relayOnly, chosenRelayID: nil)
        armRelayDeadline(config)

        guard !config.relays.isEmpty else {
            // No pool is nothing to choose. The gate opens now rather than on a
            // deadline nobody would answer, which is what keeps a STUN-only code
            // — and the whole LAN shape it mirrors — immediate.
            applyRelayChoice(nil, room: room, generation: mine)
            room.relayInbox.retire()
            return
        }

        let negotiator = RelayNegotiator(signaling: room.signaling,
                                         pool: config.relays, measure: relayMeasure)
        room.negotiator = negotiator
        // Whatever the peer sent while there was nothing to merge it into. Given
        // to the negotiator BEFORE it starts, so a map that beat the answer is
        // already in hand for the first choice this room makes.
        room.relayInbox.adopt(negotiator)
        // Probing starts as eagerly as the answer allows. Only the WAIT is
        // peer-scoped — see `armRelayGrace` — so by the time a peer finally
        // arrives this side's map is usually already complete and the grace is
        // spent on the peer alone.
        negotiator.start()

        // The roster this room already has. Greeting is idempotent per peer, so
        // this is the one place the peers that arrived during the fetch are told
        // what this side measures; `pairingRosterChanged` covers everyone after.
        for peerId in room.roster.sorted() where !room.greetedForRelay.contains(peerId) {
            room.greetedForRelay.insert(peerId)
            negotiator.peerJoined(peerId)
        }
        // And the grace, for the peer a link would actually be built with. An
        // intent this side parked while the gate was shut names that peer
        // exactly; otherwise the first peer on the roster does, which is the
        // same rule `pairingRosterChanged` applies.
        if let held = gatedLinkAttempt, held.generation == mine {
            armRelayGrace(for: held.peerId, generation: mine)
        } else if let peerId = room.roster.sorted().first {
            noteRelayPeerPresent(peerId, generation: mine)
        }
    }

    /// A peer this room decided was legacy before its `/api/ice` answer arrived.
    ///
    /// The hand-over hands the legacy path this room's ICE configuration, and
    /// there is not one yet — so the decision is HELD rather than dropped or
    /// performed against nothing. `applyPairingICE` runs it; a fetch that fails
    /// instead ends the room with `.roomUnavailable`, which is the same answer a
    /// code that could not be resolved has always produced.
    ///
    /// Deliberately does not latch `PairingRoom.resolved` while it waits: a peer
    /// that follows its text-only hello with a `link/1` one before the answer
    /// lands is still a link-capable peer, and this room should take it.
    private var deferredLegacyFallback: (peerId: String, generation: Int)?

    // MARK: - the room's relay choice

    /// ## Why a gate and not a best-effort read
    ///
    /// `RelayChoice.pick` is symmetric, so two peers holding the same pair of
    /// maps cannot disagree — but only if they both READ them after both maps
    /// have arrived. The configuration is snapshotted once, when the assembly is
    /// built, and a link built before the exchange completed is built on the
    /// fallback for the rest of its life. So the room holds the one step that
    /// reads it: `router.ensure` on the way out, and the router's handoff on the
    /// way in. Everything else — the roster, the capability hellos, the busy
    /// answers, the buffering of candidates that chase a consumed offer — runs
    /// exactly as before.
    ///
    /// ## The grace belongs to a PEER, and that is the correction
    ///
    /// The first version of this armed `relayChoiceDeadline` when the room
    /// started measuring. A code room measures at open and then routinely sits
    /// alone for minutes while the other person types the code, so that deadline
    /// expired with no peer in the room at all: the gate was already open when
    /// the late peer announced, and its capability hello and its relay map could
    /// race the first legal `link/1` frame — which is the fallback-on-the-wrong-
    /// relay defect this whole batch exists to close, reintroduced from the
    /// other end.
    ///
    /// So the wait starts here, at the first evidence of a peer: a roster frame,
    /// an announcement, an inbound `link` frame, or this side's own link intent.
    /// Deliberately not keyed on capabilities — a native peer sends its hello
    /// BEFORE its relay greet while a browser sends the greet first, so anything
    /// waiting for caps would arm late for one of the two.
    ///
    /// ## Why it cannot stall the room
    ///
    /// `waitForChoice` returns either when the choice can no longer change from
    /// this side or when `relayChoiceDeadline` elapses from THIS call, whichever
    /// comes first, and both outcomes open the gate. A peer that never sends a
    /// map — an older build, or a browser on a version without the exchange — is
    /// the deadline case, and it lands on the capped, relay-only, pool-folded
    /// fallback rather than on nothing. A room with no peer waits indefinitely,
    /// which costs nothing: there is no link to build.
    ///
    /// Idempotent per peer, so the roster frames and announcements a peer
    /// generates while it waits cannot each restart its own grace. A DIFFERENT
    /// peer supersedes it with a full fresh grace, because the peer the old wait
    /// was for is not the peer a link would now be built with.
    private func armRelayGrace(for peerId: String, generation mine: Int) {
        guard generation == self.generation, !peerId.isEmpty,
              let room = pairing, !room.relayGateOpen,
              let negotiator = room.negotiator,
              room.relayGracePeer != peerId else { return }
        room.relayGracePeer = peerId
        room.relayGraceToken &+= 1
        let token = room.relayGraceToken
        let deadline = relayChoiceDeadline
        Task { [weak self, weak room] in
            let chosen = await negotiator.waitForChoice(deadline: deadline)
            await MainActor.run {
                guard let self, let room, self.generation == mine,
                      self.pairing === room,
                      // Superseded, abandoned, or armed again after a departure
                      // while this was parked. Its answer is not this room's, and
                      // whoever replaced it is running its own full grace. The
                      // TOKEN and not the peer id, because the last of those three
                      // wears the same id — see `relayGraceToken`.
                      room.relayGraceToken == token else { return }
                self.applyRelayChoice(chosen, room: room, generation: mine)
            }
        }
    }

    /// A peer is here, however that was learned. Starts its grace unless one is
    /// already running for somebody — the first peer to appear is the one a link
    /// is going to be built with, and a second peer in the room does not get to
    /// restart the first one's wait.
    private func noteRelayPeerPresent(_ peerId: String, generation mine: Int) {
        guard let room = pairing, room.relayGracePeer == nil else { return }
        armRelayGrace(for: peerId, generation: mine)
    }

    /// A peer left. Its grace is abandoned rather than allowed to expire, and
    /// its map goes with it (`RelayNegotiator.peerLeft`): opening the gate on
    /// behalf of somebody who is gone, or handing the next peer a settled choice
    /// made from a departed one's measurements, is the same defect as opening it
    /// before anybody arrived.
    ///
    /// **The one departure path**, reached by a hub `left` frame and by a roster
    /// that no longer names the peer alike. It was reached by the `left` frame
    /// alone once, and a roster removal — which `pairingRosterChanged` documents
    /// as a departure the hub may send no `left` for — then cleared only the
    /// grace: the departed peer's map stayed merged in the negotiator, so the
    /// next peer's supposedly fresh grace returned instantly on a choice made
    /// from measurements taken by somebody who was gone, and its link was built
    /// on that relay.
    ///
    /// Idempotent, and has to be: both signals arrive for an ordinary
    /// disconnect, in either order.
    private func relayPeerLeft(_ peerId: String, generation mine: Int) {
        guard generation == self.generation, let room = pairing else { return }
        room.negotiator?.peerLeft(peerId)
        // The same rule one round trip earlier: before the pool arrives the
        // departed peer's maps are in the inbox rather than in a negotiator, and
        // adopting them later would hand the NEXT peer a choice made from
        // measurements nobody in the room ever took.
        room.relayInbox.peerLeft(peerId)
        room.greetedForRelay.remove(peerId)
        room.roster.remove(peerId)
        if room.relayGracePeer == peerId {
            room.relayGracePeer = nil
            // Not merely untargeted — INVALIDATED. Clearing the peer alone lets
            // the parked wait match again if the same id comes back before its
            // old deadline elapses; see `relayGraceToken`.
            room.relayGraceToken &+= 1
        }
        // An intent still behind the gate for the peer that just left must not
        // be handed to whoever opens it next. `router.peerLeft` has already
        // withdrawn the ask that reached the wire; this is the half that never
        // did.
        if gatedLinkAttempt?.peerId == peerId { gatedLinkAttempt = nil }
        recloseRelayGate(room, generation: mine)
    }

    /// **The hole between a settled choice and the transport that was going to
    /// use it.**
    ///
    /// The gate opens once and, until this, stayed open for the rest of the
    /// room. That is right for as long as the peer it opened for is here — the
    /// choice is that peer's, and the link about to be built is with it — and
    /// wrong the moment that peer leaves before anything has been built. The
    /// gate is then standing open with nobody's map behind it, so the NEXT
    /// peer's first legal `link/1` frame is assembled on the departed peer's
    /// relay, or on the fallback, before its own map can possibly arrive. It is
    /// the same defect the peer-scoped grace closed at the front of a room,
    /// reached from the one direction that grace cannot see: after the release.
    ///
    /// So the gate goes back to waiting, its old deadline is invalidated, and
    /// the room's ICE goes back to the unchosen fallback `attach` installed —
    /// which is what "clear the chosen configuration" means here, since a choice
    /// this room has not built anything with lives nowhere else. A replacement
    /// peer then arms a full fresh grace through `noteRelayPeerPresent`, exactly
    /// as the first one did.
    ///
    /// ## The three states it must leave alone
    ///
    ///  - **A room with no pool.** No negotiator, no gate, nothing to reopen:
    ///    every same-network room and every STUN-only code stays immediate.
    ///  - **A choice a peer that is still here is contributing to.** A room that
    ///    loses one of two contributors keeps the merged map and the choice made
    ///    from it, which is the same answer merging has always given.
    ///  - **A choice a transport has already consumed.** `LinkRoomRouter` answers
    ///    that rather than this object guessing from a connection state: a router
    ///    holding a claimed or assembling establishment refuses the hold, because
    ///    parking its queue head would stall the frames that link is being built
    ///    from. On a refusal nothing here changes, so the outbound half and the
    ///    inbound half of the gate cannot disagree about whether it is shut.
    private func recloseRelayGate(_ room: PairingRoom, generation mine: Int) {
        // `config` is non-nil for every room that has an open gate — nothing
        // opens one before `applyPairingICE` installs it — so this unwrap is the
        // same fact the `relayGateOpen` check already states, said in the form
        // the fallback below needs.
        guard let negotiator = room.negotiator, let config = room.config,
              room.relayGateOpen,
              !negotiator.hasPeerMaps(),
              router?.holdHandoff() == true else { return }
        room.relayGateOpen = false
        room.relayGracePeer = nil
        // Invalidated rather than merely cleared, for the same reason a departure
        // invalidates one: a deadline parked before this must not be able to
        // recognise the room it wakes up in — see `relayGraceToken`.
        room.relayGraceToken &+= 1
        let resolved = RelaySelection.resolve(config, chosen: nil)
        roomICE = RoomICE(config: config, servers: resolved.servers,
                          relayOnly: resolved.relayOnly, chosenRelayID: nil)
        // A peer that is STILL here gets its own bounded grace rather than an
        // indefinite hold. A gate can be open on one peer's elapsed deadline
        // while another sits in the room having sent nothing, and after this
        // nothing else would arm a grace for it until its next frame — which may
        // never come. Sorted, so the choice of peer is the same on every run.
        if let next = room.roster.sorted().first {
            noteRelayPeerPresent(next, generation: mine)
        }
    }

    /// Who this room had evidence of that the roster frame just published does
    /// not name.
    ///
    /// The last roster is not the whole answer. A peer proves it is here by
    /// announcing, by putting a `link`-generation frame on the socket, or by
    /// being named in this side's own link intent, and any of those can precede
    /// the roster frame that lists it — or be the only evidence there ever is.
    /// So a peer being waited on, or holding the parked intent, counts as known
    /// even if no roster frame has carried it yet; otherwise the one roster that
    /// says it is gone would look like a roster that never mentioned it.
    ///
    /// Sorted so the cleanup order is the same on every run.
    private func departedFromRoster(_ present: Set<String>,
                                    room: PairingRoom,
                                    generation mine: Int) -> [String] {
        var known = room.roster
        if let waiting = room.relayGracePeer { known.insert(waiting) }
        if let held = gatedLinkAttempt, held.generation == mine { known.insert(held.peerId) }
        return known.subtracting(present).sorted()
    }

    /// Commit the room's relay decision and let everything it was holding run.
    ///
    /// The id is resolved against THIS room's pool — `RelaySelection.resolve`
    /// ignores one that is not in it — so a decision belonging to a previous
    /// code can never select a credential in the current one. The generation and
    /// identity guards above are the first half of that; this is the second, and
    /// it is deliberately not the same check twice: the guards say "this room",
    /// and the resolve says "this room's credentials".
    private func applyRelayChoice(_ chosen: RelayEntry?,
                                  room: PairingRoom,
                                  generation mine: Int) {
        // A room with no configuration has nothing to resolve against, and
        // opening its gate would be the one thing this gate exists to stop: a
        // transport snapshotting the default because the room joined first. The
        // only caller that can reach this state is `applyPairingICE`, which sets
        // `config` in the line before — so this is a floor, not a path.
        guard !room.relayGateOpen, let config = room.config else { return }
        room.relayGateOpen = true
        room.relayGracePeer = nil
        let resolved = RelaySelection.resolve(config, chosen: chosen?.id)
        roomICE = RoomICE(config: config, servers: resolved.servers,
                          relayOnly: resolved.relayOnly, chosenRelayID: chosen?.id)
        logRelayChoice(chosen, room: room, config: config)
        // Inbound first: an offer already claimed and buffered by the router is
        // older than anything this side is about to ask for, and the room owes
        // it an answer before it starts a second conversation.
        router?.releaseHandoff()
        guard let held = gatedLinkAttempt, held.generation == mine else { return }
        gatedLinkAttempt = nil
        startLinkRequest(peerId: held.peerId, peerLabel: held.peerLabel, generation: mine)
    }

    /// Whether a link may be asked for right now.
    ///
    /// True for every same-network room and for a code room with no pool, which
    /// is what keeps those immediate.
    private var relayGateOpen: Bool { pairing?.relayGateOpen ?? true }

    /// **The one line that says whether any of this worked.**
    ///
    /// Its absence is not a missing nicety, it is how the defect this batch
    /// fixes survived a plan, an implementation and an acceptance pass: the
    /// legacy `RealtimeConnectionFactory.make` path logs exactly this, the
    /// unified `link/1` path logged nothing, and a real macOS↔Web pairing was
    /// therefore silent about a room that had thrown its whole relay pool away.
    /// Every failure here falls back quietly and on purpose, so a room that
    /// never converges is indistinguishable from one that always does — unless
    /// it says so.
    ///
    /// Same subsystem, category and privacy decisions as the legacy line, and
    /// deliberately the same field names so one predicate reads both:
    ///
    ///     log stream --predicate 'subsystem == "com.relayium"' --info
    ///
    /// `chosen=none` with a full `theirs` is a pool with nothing in common;
    /// `none` with `theirs` empty is a peer that sent no map at all — an older
    /// build — and `none` with `mine` short is this side's measurement losing
    /// the race against the deadline. Relay ids are fleet infrastructure and
    /// RTTs are network timings; the pairing code and the peer id are
    /// deliberately not here.
    private func logRelayChoice(_ chosen: RelayEntry?, room: PairingRoom, config: ICEConfig) {
        let maps = room.negotiator?.maps() ?? (mine: [:], theirs: [:])
        let measured = room.negotiator?.measuredMs()
        Self.relayLog.notice("""
            link relay choice chosen=\(chosen?.id ?? "none", privacy: .public) \
            measured=\(measured.map { "\($0)ms" } ?? "unfinished", privacy: .public) \
            deadline=\(Int(self.relayChoiceDeadline * 1000), privacy: .public)ms \
            pool=\(config.relays.count, privacy: .public) \
            mine=[\(Self.describeRtt(maps.mine), privacy: .public)] \
            theirs=[\(Self.describeRtt(maps.theirs), privacy: .public)]
            """)
    }

    private static let relayLog = Logger(subsystem: "com.relayium", category: "relay")

    /// Sorted: Swift's dictionary order is unspecified, and a log line that
    /// reorders itself between sessions cannot be diffed or grepped.
    private static func describeRtt(_ rtt: [String: Int]) -> String {
        rtt.isEmpty ? "-" : rtt.sorted { $0.key < $1.key }
                               .map { "\($0.key)=\($0.value)" }
                               .joined(separator: ",")
    }

    /// The room's roster. Every peer in it is greeted, and the FIRST one this
    /// room has not decided about starts the capability window.
    ///
    /// ## A roster removal is a departure, and it is handled BEFORE `resolved`
    ///
    /// The hub emits `left` only for a physical disconnect, so a peer can leave
    /// this roster with no `left` frame behind it — and the departure half below
    /// is the only signal the room gets when that happens. It therefore runs
    /// ahead of the `resolved` return: `resolved` means this room has decided
    /// which peer speaks `link/1`, which is exactly the state a gated link intent
    /// is parked in, and returning first left that intent, that peer's grace and
    /// its merged RTT map standing after the peer had gone. The room would then
    /// open its gate on a departed peer's deadline and ask a departed peer for a
    /// link, on a relay chosen from measurements nobody in the room had taken.
    ///
    /// What stays behind the return is everything that only makes sense for a
    /// room still choosing a peer: greeting, the capability windows, the hello
    /// retries and arming a grace. A latched room does not un-latch, and this
    /// does not change that.
    ///
    /// ## `position` is where the frame sat in DELIVERY, not in arrival here
    ///
    /// Taken by `openPairingRoom`'s `onPeers` on the signalling delivery queue,
    /// which is the only place a roster frame and a capability hello are ordered
    /// against each other at all. It answers two different questions with one
    /// number: which announcements this frame was entitled to prune, and whether
    /// this frame is newer than the last one the room acted on.
    ///
    /// Internal rather than private for the second of those. The socket cannot
    /// be made to hand this method two frames in the reversed order the `Task`
    /// hop really produces — the rig's own delivery is in order by construction
    /// — so `LinkPairingRoomTests` applies them here, through the exact method
    /// and the exact fence production runs. Nothing about the room is reachable
    /// through it that was not already reachable through the socket.
    func pairingRosterChanged(_ peers: [Peer], deliveredAt position: Int) {
        guard let room = pairing else { return }
        // **Before every effect below, because every one of them is
        // destructive.** A roster older than the newest this room has already
        // applied has no opinion left to offer: the frame that superseded it has
        // already retired whoever left, replaced `roster`, and told the router
        // and the registry who is here. Letting it run would abandon a live
        // peer's grace, withdraw the ask this room has in flight and prune an
        // announcement the newer frame kept — none of which the next roster
        // frame would put back, because the room would then agree with it.
        //
        // Strictly greater: the same frame applied twice is the same
        // destruction twice, and `rosterDelivered()` never issues a position
        // twice.
        guard position > room.appliedRosterPosition else { return }
        room.appliedRosterPosition = position
        // Every call below is scoped to the attempt this frame belongs to. The
        // socket closure has already proven that is the current one, so this
        // reads it rather than carrying a second copy of the same number.
        let mine = generation
        let selfId = room.signaling.selfId ?? ""
        let others = peers.map(\.id).filter { !$0.isEmpty && $0 != selfId }
        let present = Set(others)
        for peerId in departedFromRoster(present, room: room, generation: mine) {
            relayPeerLeft(peerId, generation: mine)
        }
        room.roster = present
        // Representative presence, so it may withdraw an ask to a peer that
        // vanished and never tears a live link down — `LinkRoomRouter`'s own
        // rule. The parked half of the same ask is retired above; this is the
        // half that reached the wire.
        router?.rosterChanged(peerIds: present)

        guard !room.resolved else { return }
        // ONE prune, and it is the announcer's — a second, un-stamped
        // `capabilities.retain(others)` ahead of this line deleted exactly what
        // the stamped one exists to keep, and did it in its own critical section
        // where no ordering evidence was even available.
        room.announcer?.rosterChanged(peerIds: others, deliveredAt: position)
        // Tell each newly seen peer what this side has measured so far. Once per
        // peer: `peerJoined` broadcasts, and the room sees a roster frame every
        // time anyone joins or leaves. Every later increment is broadcast by the
        // negotiator itself as each probe lands, so a peer greeted while the
        // pool was half measured still ends up with the whole map.
        if let negotiator = room.negotiator {
            for peerId in others where !room.greetedForRelay.contains(peerId) {
                room.greetedForRelay.insert(peerId)
                negotiator.peerJoined(peerId)
            }
            // A peer that IS here starts a grace — the departed ones gave theirs
            // up above. This is the ordinary path: the roster names the peer
            // before any of its frames are interpreted, on both the creating and
            // the joining side.
            if let peerId = others.first { noteRelayPeerPresent(peerId, generation: mine) }
        }
        let arriving = others.filter { !room.decided.contains($0) }
        for peerId in arriving {
            room.decided.insert(peerId)
            armCapabilityWindow(peerId, generation: mine)
            // A peer that announced before its roster frame arrived is already
            // decidable, and waiting five seconds to notice would be five
            // seconds of nothing on screen.
            pairingPeerAnnounced(peerId, generation: mine)
        }
        // Armed from the ROSTER, and that is the whole correctness of it.
        //
        // The same-network model arms its retries when the socket connects,
        // which works there because that room's roster is already populated. A
        // pairing code is the opposite shape by construction: one side creates a
        // code and waits, and the peer arrives whenever the other person gets
        // round to typing it. Retries armed at room-open would all have fired
        // minutes before that roster frame, leaving the one announcement
        // `rosterChanged` sends as the only one — a single unacknowledged frame,
        // on a relayed socket, deciding whether two capable peers get a unified
        // workspace or a file-only legacy session with no error anywhere.
        //
        // After the loop, so a peer whose hello beat its roster frame has already
        // resolved the room and no retry is armed into it.
        if !arriving.isEmpty { scheduleCapsRetries(generation: mine) }
    }

    /// The bounded retry round `LINK_CAPS_ANNOUNCE_ATTEMPTS` promises, for a
    /// pairing room.
    ///
    /// `LinkCapabilityAnnouncer` counts down per peer and stops on its own, so
    /// these are wake-ups rather than a send loop: the last one finds the peer
    /// already exhausted or already answered and does nothing. What matters is
    /// that they all land inside `pairingCapabilityWait` — three attempts at
    /// `LINK_CAPS_RETRY_INTERVAL` reach 4.5s of a 5s window — because a hello
    /// arriving after the peer has decided this side is legacy is a frame that
    /// changes nothing. `LinkPairingRoomTests` pins that relationship rather
    /// than leaving it to arithmetic nobody re-checks.
    private func scheduleCapsRetries(generation mine: Int) {
        guard let room = pairing, !room.resolved else { return }
        for attempt in 1...LINK_CAPS_ANNOUNCE_ATTEMPTS {
            let timer = scheduler.schedule(after: LINK_CAPS_RETRY_INTERVAL * Double(attempt)) {
                [weak self] in
                Task { @MainActor in
                    guard let self, self.generation == mine,
                          let room = self.pairing, !room.resolved else { return }
                    room.announcer?.retryTick()
                }
            }
            room.capsTimers.append(timer)
        }
    }

    /// One bounded wait per peer. What elapses at the end of it is an ANSWER —
    /// "this peer does not speak link/1" — not a failure.
    private func armCapabilityWindow(_ peerId: String, generation mine: Int) {
        guard let room = pairing else { return }
        let timer = scheduler.schedule(after: Self.pairingCapabilityWait) { [weak self] in
            Task { @MainActor in
                self?.fallBackToLegacy(peerId: peerId, generation: mine)
            }
        }
        room.timers.append(timer)
    }

    private func pairingPeerAnnounced(_ peerId: String, generation mine: Int) {
        guard generation == mine, let room = pairing, !room.resolved else { return }
        // Evidence of a peer that does not depend on a roster frame having
        // arrived first: this runs for a capability hello AND for any `link`
        // generation frame the peer sends (`recordProvenLink`), so an inbound
        // offer on the room's very first frame arms the grace that holds it.
        noteRelayPeerPresent(peerId, generation: mine)
        guard room.capabilities.supports(peerId, LINK_CAPABILITY) else {
            // Announced, and NOT this protocol. The answer is already known, so
            // the window is not worth waiting out.
            //
            // **What counts as "already known" differs by policy, and only the
            // non-default one is widened.** Under `adoptLegacySession` the
            // question is "which lane does this peer get", and only a `text/1`
            // announcement answers it — an empty hello, a `link/2` or a
            // capitalised variant still waits out `pairingCapabilityWait`,
            // because the lane decision also reads the armed batch and a batch
            // can still be armed inside that window. That behaviour is
            // deliberately untouched: iOS and the acceptance hosts run it.
            //
            // Under `terminateUnsupported` there is no lane to choose and no
            // batch that could change the answer. ANY hello without exact
            // `link/1` is the whole decision, so it is made on the spot rather
            // than five seconds later with the same result — which is what turns
            // `link/2`, `LINK/1`, `text/2` and an empty revocation from a silent
            // wait into an immediate, truthful refusal. Only genuine silence
            // still waits, because silence is not yet an announcement.
            let decidable = legacyFallback == .terminateUnsupported
                ? room.spoke.contains(peerId)
                : room.capabilities.supports(peerId, TEXT_CAPABILITY)
            if decidable { fallBackToLegacy(peerId: peerId, generation: mine) }
            return
        }
        room.resolved = true
        room.timers.forEach { $0.cancel() }
        room.timers.removeAll()
        // From here it is the ordinary unified path: the router decides the role
        // from the two room ids, claims the room, and assembles.
        beginLinkAttempt(peerId: peerId, peerLabel: room.code)
        // `beginLinkAttempt` publishes a real link session synchronously before
        // this fires. The pairing-code surface may therefore retire the legacy
        // model that minted or held the code without passing through an all-idle
        // state that would release this room underneath the new link.
        onPairingLinkActivated?()
    }

    /// Which lane a legacy peer gets — `LegacyLane.mode`, asked with this room's
    /// two facts.
    ///
    /// The rule itself lives in `LegacyLane` because the same-network surface
    /// reaches it at a different moment (before a session exists, from the
    /// roster's own announcement) and the two must not be able to disagree. What
    /// belongs here is only the reading of THIS room's evidence.
    private func legacyFallbackMode(peerId: String, room: PairingRoom) -> TransferMode {
        LegacyLane.mode(
            peerAnnouncesText: room.capabilities.supports(peerId, TEXT_CAPABILITY),
            hasArmedBatch: !armedBatches.isEmpty)
    }

    /// **Tell the peer this side has stopped being a `link/1` peer, and what it
    /// became instead.**
    ///
    /// ## The defect this closes
    ///
    /// Giving up was one-sided. This client latches — `room.resolved` is set
    /// once and there is no re-promotion path — while the Web never latches at
    /// all: it re-derives from `announced` on every change and re-sends its link
    /// request every `LINK_REQUEST_RETRY_MS` for `LINK_REQUEST_TIMEOUT_MS`, six
    /// times longer than `pairingCapabilityWait`. So the shape of a lost hello
    /// was not a clean error on either side. It was split-brain: this Mac
    /// running a legacy file lane, the browser still asking a peer that had
    /// stopped listening for a workspace it was never going to get, and neither
    /// user shown anything that said so.
    ///
    /// One frame ends it. The peer already knows how to read this — it is the
    /// same roster hello it was greeted with, and both clients treat an
    /// announcement as a SNAPSHOT that replaces the last one rather than as an
    /// additive grant, expressly so a later, smaller hello revokes. Nothing on
    /// the wire is new.
    ///
    /// ## Why it names the LANE and not merely "not link"
    ///
    /// The honest content of the frame is what the session this side is about to
    /// build can actually carry, and `LegacyLane.mode` has just decided that:
    ///
    ///  - `.text` → `text/1`, which is exactly what `connectInRoom`'s text branch
    ///    is about to announce per connection anyway;
    ///  - `.files` → nothing at all, because the legacy file wire announces no
    ///    capability and claiming `text/1` beside a file lane would invite the
    ///    peer to open a conversation this session has no composer for.
    ///
    /// An empty `caps` array is a hello, deliberately: `record` here and
    /// `recordPeerCaps` on the Web both treat one as "this peer speaks none of
    /// these", which is the statement being made. A frame with no `caps` field
    /// would instead be no hello at all and would leave the stale `link/1`
    /// standing — the exact thing this is sent to withdraw.
    ///
    /// Best-effort by construction, like every other signalling frame: if it is
    /// lost, the outcome is the behaviour that shipped, not a worse one.
    private func announceDowngrade(to peerId: String, lane: TransferMode, room: PairingRoom) {
        let caps = lane == .text ? [TEXT_CAPABILITY] : []
        room.signaling.sendSignal(to: peerId, data: capsField(caps))
    }

    /// Hand this room to the path that ships today. Exactly once per room.
    ///
    /// **The hand-over needs this room's ICE configuration**, which the room now
    /// joins without — so a decision reached during that window is deferred
    /// rather than made against nothing. See `deferredLegacyFallback`. It is not
    /// a longer wait than before: the window this defers inside is the same
    /// fetch the whole room used to wait on before its capability window was
    /// even armed, so the decision lands at or before the moment it used to.
    private func fallBackToLegacy(peerId: String, generation mine: Int) {
        guard generation == mine, let room = pairing, !room.resolved else { return }
        // **The seam, and it is deliberately the FIRST thing here.**
        //
        // Everything below this line prepares a hand-over: it reads the room's
        // ICE answer, announces a downgrade naming the lane the legacy session
        // will run, keeps the socket open for that session to build on, and
        // records the rendezvous so the legacy pane can offer a message session
        // over the same digits. A composition with no legacy transport wants
        // none of it — and, crucially, must not DEFER on `room.config` either:
        // a room whose configuration never arrives would sit resolved-but-silent
        // forever, which is a worse version of the stall the fallback exists to
        // prevent.
        guard legacyFallback == .adoptLegacySession else {
            refuseUnsupportedPairingPeer(peerId: peerId, generation: mine)
            return
        }
        guard let config = room.config else {
            // First decision wins, exactly as `room.decided` makes the live path
            // one-per-peer: a second peer in the room does not get to replace
            // the peer this room already answered for.
            if deferredLegacyFallback == nil {
                deferredLegacyFallback = (peerId: peerId, generation: mine)
            }
            return
        }
        room.resolved = true
        // Read BEFORE `armedBatches` is cleared below: the batch the user staged
        // is the first and strongest input to the decision.
        let mode = legacyFallbackMode(peerId: peerId, room: room)
        room.timers.forEach { $0.cancel() }
        room.timers.removeAll()
        announceDowngrade(to: peerId, lane: mode, room: room)

        // The router stops routing, but the SOCKET stays open and stays this
        // object's: `adoptLegacyRoom` builds its connection on it. Closing it
        // here and letting the legacy path open another is what would strand a
        // creator that had already offered to the id this room joined with.
        router?.detach()
        router = nil
        attached = nil
        socketBox.client = nil
        roomICE = nil
        // Nothing this room decided about relays survives it, including a link
        // that was still waiting to be asked for: the legacy session takes the
        // room from here and resolves its own ICE.
        gatedLinkAttempt = nil
        deferredLegacyFallback = nil
        // The room object is given up but the SOCKET is not: `pairingRoomHandle`
        // holds it, and the legacy connection is built on it. `pairing` is
        // cleared without `endPairingRoom`, whose job is to close a socket
        // nobody took.
        //
        // The peer's announcement goes over with the socket, and it has to be
        // read BEFORE `retire()` resets the registry that holds it. What is
        // handed over is what this room actually heard, not the lane decision
        // made from it: the legacy connection asks its own question of it.
        pairingRoomHandle.peerAnnouncedCaps =
            [peerId: room.capabilities.announcements(for: peerId)]
        room.retire()
        pairing = nil
        pairingTask?.cancel()
        pairingTask = nil
        connection = .idle
        peerLabel = nil
        relayDeadline = nil
        relayExpiringSoon = false
        renewGrantDeadline = nil
        let armed = armedBatches
        armedBatches = []
        // Recorded BEFORE the legacy session starts, so the pane that draws that
        // session can already answer "which code is this, and which side am I".
        // See `handedOverPairing`: it is what makes the file lane's own note
        // about starting a message session a followable instruction.
        handedOverPairing = HandedOverPairing(code: room.code, role: room.legacyRole)
        // Handed back to the caller, which staged it: the legacy models have
        // their own staging and this object must not enqueue into one.
        onLegacyFallbackBatch?(armed.flatMap(\.files), armed.flatMap(\.sources))
        adoptLegacyRoom?(peerId, room.legacyRole, config, mode)
    }

    /// **Refuse the room instead of handing it over: the peer is not `link/1`
    /// and this composition has nothing else to offer it.**
    ///
    /// Reached only under `LinkPairingFallbackPolicy.terminateUnsupported`, from
    /// the one place the hand-over was reached from, so a peer decided by the
    /// capability window and a peer decided by its own announcement take exactly
    /// the same path. There is no second entry point for a second rule to hide
    /// in.
    ///
    /// **What it deliberately does NOT do**, item by item, because each of these
    /// is something the hand-over does and each would be a promise this build
    /// cannot keep:
    ///
    ///  - **No `adoptLegacyRoom` and no `onLegacyFallbackBatch`.** There is no
    ///    session to adopt the room and no lane to enqueue a batch into. A
    ///    callback that fired into nothing would leave the socket open with
    ///    nobody closing it.
    ///  - **No `announceDowngrade`.** That frame names the lane the legacy
    ///    session is about to run. This side is not about to run one, and
    ///    announcing an empty or `text/1` hello would revoke a `link/1` this
    ///    build genuinely still speaks — a lie told to the one peer it could
    ///    still matter to.
    ///  - **No offer, no request, no attempt, no SAS.** `beginLinkAttempt` is
    ///    never called on this path, so nothing is claimed, nothing is
    ///    established and no digits are derived. The peer is told nothing and
    ///    asked for nothing.
    ///  - **No `handedOverPairing`.** Nothing was handed over, so the offer to
    ///    start a message session over the same digits — which exists only for a
    ///    legacy fallback that still holds its rendezvous — must stay nil.
    ///
    /// What it DOES do is end the room the way an ordinary room ends:
    /// `endPairingRoom` retires the capability registry, cancels every timer,
    /// detaches the router and CLOSES the socket. The armed batch is dropped
    /// with the attempt that would have carried it, which is the same thing
    /// `leave()` does — it was never sent, and there is no lane left to hold it
    /// for.
    ///
    /// `isCli` only selects the sentence the surface shows. Everything this
    /// function does — and, above, everything it deliberately does NOT do — is
    /// identical for both reasons, because in both cases the peer speaks a
    /// protocol this room cannot complete.
    private func refuseUnsupportedPairingPeer(peerId: String, generation mine: Int, isCli: Bool = false) {
        guard generation == mine, let room = pairing, !room.resolved else { return }
        // Latched before the room is torn down, exactly as `fallBackToLegacy`
        // latches it: a second peer in the same room must not be able to reach a
        // second decision, and `endPairingRoom` is about to make `pairing` nil
        // anyway.
        room.resolved = true
        room.decided.insert(peerId)
        endPairingRoom()
        armedBatches = []
        connection = .idle
        peerLabel = nil
        relayDeadline = nil
        relayExpiringSoon = false
        renewGrantDeadline = nil
        // Set BEFORE the flag below, so a surface that redraws on that flag
        // always reads the reason that belongs to it rather than the previous
        // room's.
        pairingPeerIsCli = isCli
        // Published LAST, after every piece of room state has been cleared, so a
        // surface that redraws on this flag cannot catch the room half torn
        // down — it is the one edge the connect screen switches on.
        unsupportedPairingPeer = true
    }

    /// A batch the user armed before the room resolved, handed back when the
    /// room turns out to be legacy. Nothing is lost and nothing is sent twice.
    public var onLegacyFallbackBatch: (([FileMeta], [PlaintextSource]) -> Void)?

    /// **The code a legacy fallback landed on, and the verb that reached it.**
    ///
    /// Published for exactly one reader: the legacy pane's own offer to start a
    /// MESSAGE session over the same rendezvous. That pane says, in
    /// `workspace.filesOnlyNote`, that a message needs a session of its own and
    /// that leaving this one is how you start it — and on a connect-first
    /// surface that instruction could not be followed, because the code was
    /// consumed by the file lane and nothing on the platform held it any more.
    /// This is the code, kept so the sentence is true.
    ///
    /// It is a fact about the ROOM, not about the link, so it deliberately
    /// outlives `connection` returning to `.idle` in `fallBackToLegacy`. It is
    /// cleared when a new code is watched and when the room the fallback was
    /// built on is finally released — never by the legacy session ending, which
    /// is the exact moment the user is being offered it.
    ///
    /// `role` is the fallback's own `legacyRole`: creating a code offers and
    /// joining one answers, and a message session over the same digits has to
    /// take the same side or both ends answer and neither dials.
    public struct HandedOverPairing: Equatable, Sendable {
        public let code: String
        public let role: Role
        public init(code: String, role: Role) {
            self.code = code
            self.role = role
        }
    }
    @Published public private(set) var handedOverPairing: HandedOverPairing?

    /// The watched pairing room resolved to `link/1`, after `hasSession` became
    /// true. macOS uses this to retire the legacy model that rendered the code;
    /// otherwise that stale `.showingCode` state reappears when the link ends.
    public var onPairingLinkActivated: (() -> Void)?

    /// **The mirror of `onPairingLinkActivated`: a pairing room this object
    /// opened has ended WITHOUT producing a link.**
    ///
    /// A code names a rendezvous, and a rendezvous whose room is gone names
    /// nothing. Only the success half was published, so on every terminal path
    /// — a peer that could not speak `link/1`, a code the hub would not resolve,
    /// a socket that closed before the room ever opened — the digits and their
    /// QR stayed on screen over a closed socket, under a "waiting for the other
    /// device" that would wait forever.
    ///
    /// Fired AFTER the room state is cleared and after any published outcome, so
    /// a surface that redraws on this callback sees the settled answer. It says
    /// only that the room is over; whatever the surface should now be showing —
    /// a refusal to read, an ending to dismiss — is published separately and is
    /// deliberately NOT cleared by it.
    public var onPairingRoomRetired: (() -> Void)?

    /// Close a room that was handed to the legacy path once nothing is using it.
    ///
    /// The hand-over deliberately leaves the socket open — the connection built
    /// on it needs it — so something has to close it afterwards, and the only
    /// honest signal is the Workspace returning to its connect phase. The app
    /// calls this from the same ownership fact that drives inbound availability.
    public func releaseHandedOverPairingRoom() {
        guard pairing == nil, !connection.isActive else { return }
        pairingRoomHandle.release()
        // The rendezvous is over, so the offer built on it goes with it. This is
        // the surface returning to its connect phase — where the ordinary Create
        // and Connect controls are already on screen — and not the legacy
        // session ending, which is the moment the offer exists FOR.
        handedOverPairing = nil
    }

    private func pairingRoomClosed(generation mine: Int) {
        guard generation == mine, let room = pairing else { return }
        guard !holdsLiveLink else {
            signalingLost = true
            return
        }
        // A socket that closes before this room's `/api/ice` answer arrived is
        // the code failing to resolve, not a room being lost: a hub that refuses
        // an unknown, expired or full code closes it exactly here, and the fetch
        // for the same code is about to fail for the same reason. `.roomLost`
        // would tell the user a room they never joined went away — and it is the
        // ending the socket-first order would otherwise have introduced, because
        // this close can now beat the fetch that used to run ahead of it.
        // `.roomUnavailable` is already documented as covering both halves: "no
        // ICE configuration, or a socket that never opened".
        let ending: LinkWorkspaceEnding = room.config == nil ? .roomUnavailable : .roomLost
        endPairingRoom()
        if connection.isActive { finish(ending) }
    }

    /// Close the code's socket and forget everything scoped to it.
    ///
    /// **`onPairingRoomRetired` fires from HERE**, which is the one function
    /// that ends a pairing room — so every terminal path is covered by
    /// construction rather than by each of them remembering to call it. The
    /// alternative was a call at each site, and the sites are exactly where the
    /// omission happened: the success path published, and the refusal and the
    /// unresolvable-code path did not.
    ///
    /// It is safe on the success path too. There, `onPairingLinkActivated` has
    /// already retired the code, and `PairingCodeModel.cancel()` is idempotent —
    /// so a link that ends normally fires this against a code that is already
    /// idle.
    private func endPairingRoom() {
        guard let room = pairing else { return }
        defer { onPairingRoomRetired?() }
        pairing = nil
        pairingTask?.cancel()
        pairingTask = nil
        room.retire()
        router?.detach()
        router = nil
        attached = nil
        socketBox.client = nil
        roomICE = nil
        gatedLinkAttempt = nil
        deferredLegacyFallback = nil
        room.signaling.onPeers = nil
        room.signaling.onClose = nil
        room.signaling.onPeerLeft = nil
        // Closed here because this object still owns it: the legacy fallback
        // does NOT come through here — it clears `pairing` itself and leaves the
        // socket in the handle for the connection being built on it.
        if pairingRoomHandle.signaling === room.signaling { pairingRoomHandle.signaling = nil }
        room.signaling.close()
        relayDeadline = nil
        relayExpiringSoon = false
        renewGrantDeadline = nil
    }

    // MARK: - the relayed link's bound

    /// Arm the warning and the terminal deadline the issued credential states.
    ///
    /// Derived ONCE, here, from the configuration this room was handed — see
    /// `relayDeadline(for:now:)` for why re-deriving it later against a stepped
    /// clock would move the boundary under a live link. Nothing is armed when
    /// nothing relays, which is every same-network room and a STUN-only code.
    private func armRelayDeadline(_ config: ICEConfig) {
        // ONE reading, used as both the derivation clock and the margin's
        // anchor. Two would let the boundary be derived against one instant and
        // the margin measured from another, which is the whole defect
        // `relayRenewAttemptAt` documents.
        let armedAt = now()
        guard let deadline = RelayiumKit.relayDeadline(for: config, now: armedAt) else { return }
        relayDeadline = deadline
        relayExpiringSoon = false
        renewGrantDeadline = deadline.deadlineAt
        // A new boundary has a new margin, and it has not opened yet.
        pairing?.renewMarginOpen = false
        let mine = generation
        // The renewal margin for THIS deadline. Scheduled beside the warning
        // and the terminal wake-up because it belongs to the same credential
        // and dies with the same room — and consulted once, which is what keeps
        // the attempt bounded. See `relayRenewAttemptAt`.
        if let attemptAt = relayRenewAttemptAt(deadline, armedAt: armedAt) {
            let renewIn = max(0, attemptAt.timeIntervalSince(now()))
            pairing?.relayTimers.append(scheduler.schedule(after: renewIn) { [weak self] in
                Task { @MainActor in
                    guard let self, self.generation == mine, let room = self.pairing else {
                        return
                    }
                    // Recorded FIRST, whether or not a controller exists yet —
                    // see `renewMarginOpen`. The instant itself was fixed when
                    // the boundary was armed; nothing here recomputes it from
                    // the time that happens to remain.
                    room.renewMarginOpen = true
                    room.renewController?.marginOpened()
                }
            })
        }
        let warnIn = max(0, deadline.warnAt.timeIntervalSince(now()))
        let endIn = max(0, deadline.deadlineAt.timeIntervalSince(now()))
        pairing?.relayTimers.append(scheduler.schedule(after: warnIn) { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == mine else { return }
                self.relayExpiringSoon = true
            }
        })
        pairing?.relayTimers.append(scheduler.schedule(after: endIn) { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == mine else { return }
                // Terminal at the point the grant ends. The allocation is NOT
                // known to end here — it can outlive its REST credential — but
                // a link left running past it is relaying without a grant, and
                // when that allocation does go it goes silently, which is the
                // one outcome a user cannot diagnose.
                self.leave(ending: .relayExpired)
            }
        })
    }

    // MARK: - active-transfer renewal (`relay-renew/1`)

    /// The terminal deadline currently armed, readable from ANY thread.
    ///
    /// A locked box beside the `@Published` property rather than a second
    /// source of truth: `armRelayDeadline` writes both in the same step. It
    /// exists because `RelayRenewEngine` asks "does this side still hold a live
    /// grant?" from its own serial queue, synchronously, while deciding whether
    /// to consent to a peer's `prepare` — and a closure on that queue must not
    /// read main-actor state. The closure captures THIS OBJECT, never `self`.
    private let renewDeadlineBox = LockedValue<Date?>(nil)
    private var renewGrantDeadline: Date? {
        get { renewDeadlineBox.get() }
        set { renewDeadlineBox.set(newValue) }
    }

    /// The ICE servers a `link:§8` rebuild must be built with RIGHT NOW.
    ///
    /// The replacement factory is composed once, when the link is assembled,
    /// and used minutes or hours later from the recovery coordinator's thread.
    /// Handing it the servers of that moment would rebuild a renewed link on
    /// the credential it started with — which has since lapsed, so the rebuild
    /// would gather no relay candidate and fail looking like a network problem.
    /// It reads this box instead, and a commit refreshes it (reconcile-2 R7).
    private let renewICEBox = LockedValue<[RTCIceServer]>([])

    /// The renewal seam this room hands to every link it assembles.
    ///
    /// Built once per room and captured by the session factory, so a link that
    /// publishes minutes later still reports to the room that admitted it. The
    /// three callbacks are deliberately isolated differently — see
    /// `LinkRenewalSeam` — and the split is visible here rather than hidden in
    /// a conformance:
    ///
    ///  - `published` and `ended` hop to the main actor, because they touch
    ///    this model's room state.
    ///  - `userData` does NOT hop. It goes straight to the room's sink, which
    ///    is thread-safe, because it runs on the transfer's hot path and a hop
    ///    per progress notice would be both slower and out of order with the
    ///    timestamp it is moving.
    private func renewalSeam(for room: PairingRoom, generation mine: Int) -> LinkRenewalSeam {
        LinkRenewalSeam(
            published: { [weak self] transport, lanes, identity in
                Task { @MainActor in
                    self?.attachRenewal(transport: transport, lanes: lanes,
                                        identity: identity, generation: mine)
                }
            },
            userData: { [weak room] kind in room?.renewSink.record(kind) },
            ended: { [weak self] identity in
                Task { @MainActor in
                    self?.detachRenewal(identity: identity, generation: mine)
                }
            },
            // The box, not `self`: this is called off the main actor.
            currentICEServers: { [renewICEBox] in renewICEBox.get() })
    }

    /// Take a published transport over for renewal — either by starting a
    /// controller for a new authentication, or by handing an existing one its
    /// rebuilt transport.
    ///
    /// ## Why the two cases must not be collapsed
    ///
    /// A `link:§8` rebuild and a brand-new link both arrive here as "a
    /// transport published for this peer". They are not the same thing. A
    /// rebuild carries the SAME authentication — the same `LinkCodecs`, the
    /// same `resumeAuthKey`, the same role, the same SAS — and the renewal
    /// epoch counter is defined to survive it, precisely so an aborted epoch's
    /// signed messages can never be replayed into a later attempt. Building a
    /// second controller would reset that counter to zero and reopen exactly
    /// that replay. So the authentication is compared, and only a genuinely
    /// different one gets a new controller.
    ///
    /// ## Why a same-authentication rebuild still re-pins
    ///
    /// The connection is new even though the authentication is not, so the
    /// fingerprint baseline is taken again from the new transport and any epoch
    /// that belonged to the dead connection is voided with the old deadline
    /// intact. `RelayRenewController.transportRebuilt` does both.
    ///
    /// Returns without doing anything for a room with no relayed bound at all:
    /// a same-network link has no credential to renew, and renewal makes no LAN
    /// or backend call of its own.
    func attachRenewal(transport: RelayRenewLinkTransport,
                       lanes: RelayRenewLanes,
                       identity: LinkIdentity,
                       generation mine: Int) {
        guard generation == mine, let room = pairing, let signaling = attached else { return }
        guard relayDeadline != nil else { return }

        if let controller = room.renewController,
           let held = room.renewIdentity,
           isSameAuthentication(held, identity) {
            // The SAME link on a new transport. One controller, one epoch
            // counter, one round.
            room.renewIdentity = identity
            controller.transportRebuilt(transport, lanes: lanes)
            return
        }

        // A different authentication: whatever the old controller was for is
        // over, so it is closed rather than left holding timers on a transport
        // nobody owns.
        room.renewController?.close()

        // ACTOR-SAFE SNAPSHOTS. Every closure below runs on the controller's
        // serial queue, not on the main actor, so none of them may read this
        // model's mutable state. Each value it needs is captured here, on the
        // actor, as an immutable — or is a thread-safe object in its own right.
        //
        //  - The relay the two peers converged on cannot change while this link
        //    lives: the relay gate settles it before a link is assembled, and a
        //    commit deliberately preserves it.
        //  - The clock is the model's injected one, so a test that moves time
        //    moves the activity window and the grant check together.
        //  - The capability registry is documented thread-safe and is asked
        //    live, because the peer's hello can land after publication.
        let chosenRelayID = roomICE?.chosenRelayID
        let clock = now
        let capabilities = room.capabilities
        let peerId = identity.peerId
        let deadlineBox = renewDeadlineBox

        let controller = RelayRenewController(
            selfId: signaling.selfId ?? "",
            peerId: identity.peerId,
            role: identity.role,
            // The link's EXISTING key. Renewal introduces no new secret and no
            // new key agreement.
            resumeAuthKey: identity.codecs.resumeAuthKey,
            transport: transport,
            lanes: lanes,
            rounds: signaling,
            scheduler: scheduler,
            activity: room.renewActivity,
            resolveServers: { config in
                // The SAME resolution the link was built with, against the
                // relay the two peers already converged on.
                RelaySelection.resolve(config, chosen: chosenRelayID).servers.map(rtcServer)
            },
            grantIsLive: {
                guard let deadline = deadlineBox.get() else { return false }
                return deadline > clock()
            },
            peerAnnouncedRenewal: {
                capabilities.supports(peerId, RELAY_RENEW_CAPABILITY)
            },
            now: { clock().timeIntervalSince1970 },
            onCommit: { [weak self] round, config in
                Task { @MainActor in
                    self?.commitRenewal(round: round, config: config, generation: mine)
                }
            },
            onRecommit: { round in
                // nonlocalized: an os_log diagnostic, never shown to a user.
                Self.relayLog.notice("link repaired round \(round, privacy: .public); deadline unchanged")
            })
        room.renewController = controller
        room.renewIdentity = identity
        room.renewSink.attach(controller)
        // The margin may ALREADY be open: its timer is armed with the room's
        // credential, long before a link exists. Tell the new controller now,
        // or it would wait for a wake-up that has already happened.
        if room.renewMarginOpen { controller.marginOpened() }

        // The grant is a ROOM-level reply, not a peer signal, so it is routed
        // from the socket rather than through the per-connection slot.
        signaling.onICEGrant = { [weak controller] data in
            guard let grant = parsedRelayRenewGrant(data) else { return }
            controller?.receive(grant: grant)
        }
        transport.setRenewalEpochInFlight(false)
    }

    /// One authenticated link ended. Its controller goes with it.
    ///
    /// Identity-checked for the same reason `attachRenewal` is: a late `ended`
    /// for a link that has already been replaced must not close the controller
    /// the CURRENT link is using.
    func detachRenewal(identity: LinkIdentity, generation mine: Int) {
        guard generation == mine, let room = pairing else { return }
        guard let held = room.renewIdentity, isSameAuthentication(held, identity) else { return }
        room.renewSink.attach(nil)
        room.renewController?.close()
        room.renewController = nil
        room.renewIdentity = nil
        attached?.onICEGrant = nil
    }

    /// Whether two identities are the same AUTHENTICATION, as opposed to two
    /// links to the same peer.
    ///
    /// The `LinkCodecs` object identity is the load-bearing comparison, and it
    /// is the one `LinkIdentity` itself documents: a rebuild publishes a new
    /// transport carrying the same keys, SAS and codecs, and that one object is
    /// what a test can point at and say "still the same one". The peer id and
    /// the authentication generation are compared too, so a later link whose
    /// six displayed digits happen to collide cannot be mistaken for this one.
    private func isSameAuthentication(_ a: LinkIdentity, _ b: LinkIdentity) -> Bool {
        a.peerId == b.peerId
            && a.authenticationGeneration == b.authenticationGeneration
            && a.codecs === b.codecs
    }

    /// The renewal committed (`relay-renew/1` §6.5): this side observed the
    /// selected local candidate belongs to the new ICE generation, and the peer
    /// acknowledged this side's own fresh nonce afterwards.
    ///
    /// This is the ONLY path that moves a relayed link's deadline, and the new
    /// one is derived from the configuration that round ACTUALLY issued —
    /// never from the old one extended, and never from the mere fact that a
    /// reply arrived. The old timers are cancelled first so the credential that
    /// has been replaced cannot still end the link it no longer bounds.
    ///
    /// Everything else about the link is untouched: same SAS, same consent,
    /// same keys, same AEAD sequences, same files, same conversation.
    private func commitRenewal(round: UInt32, config: ICEConfig, generation mine: Int) {
        guard generation == mine, let room = pairing else { return }
        // A grant that would move the boundary EARLIER, or not at all, is
        // refused (spec §7.2): retiring a live allocation in favour of a
        // shorter-lived one is strictly worse than doing nothing, and it is the
        // one case where renewal would SHORTEN a link. The old deadline stands
        // and its timers are left exactly as they are.
        guard let fresh = RelayiumKit.relayDeadline(for: config, now: now()),
              relayRenewAdvancesDeadline(fresh, beyond: relayDeadline) else {
            // nonlocalized: an os_log diagnostic, never shown to a user.
            Self.relayLog.notice("link refused a renewal grant that would not extend it")
            return
        }
        room.relayTimers.forEach { $0.cancel() }
        room.relayTimers.removeAll()
        // Re-resolve against the relay this link converged on, so the servers
        // the room reports and a later `link:§8` rebuild uses are the renewed
        // ones rather than the credentials that just lapsed.
        let resolved = RelaySelection.resolve(config, chosen: roomICE?.chosenRelayID)
        roomICE = RoomICE(config: config, servers: resolved.servers,
                          relayOnly: resolved.relayOnly,
                          chosenRelayID: roomICE?.chosenRelayID)
        // Re-runs the existing derivation and arms the warning, the terminal
        // wake-up and the next renewal margin from the new credential. A
        // configuration that states no relay expiry arms nothing, which is the
        // same answer it has always given.
        armRelayDeadline(config)
        // nonlocalized: an os_log diagnostic, never shown to a user.
        Self.relayLog.notice("link renewed its relay credential at round \(round, privacy: .public)")
    }

    // MARK: - ICE

    /// One fetch per process, at the first room join.
    ///
    /// STUN only, credentials dropped, exactly as `connectNearby` does it: a
    /// code-less `/api/ice` is STUN-only by construction today, and this keeps
    /// that a property of the client rather than a promise about the server. A
    /// link assembled before it lands uses host candidates alone, which is what
    /// actually carries a same-network connection.
    private func loadICEIfNeeded() {
        guard !localDiscoveryOnly, iceSnapshot.isEmpty, iceTask == nil, let iceClient else { return }
        iceTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let config = try? await iceClient.fetch(code: "")
            await MainActor.run {
                guard !Task.isCancelled, let self, !self.localDiscoveryOnly else { return }
                self.iceTask = nil
                guard let config else { return }
                self.iceSnapshot = RealtimeConnectionFactory.nearbyICEServers(config.iceServers)
            }
        }
    }

    // MARK: - starting one

    /// Whether this peer has announced exact `link/1` in a room that allows it.
    ///
    /// The whole downgrade boundary. A false answer is not a degraded link — it
    /// means this peer is not part of this feature and the Workspace's existing
    /// legacy paths own it.
    public func canLink(peerId: String) -> Bool {
        capabilities.supports(peerId, LINK_CAPABILITY)
    }

    /// Open the Workspace's link to one peer.
    ///
    /// Refuses rather than queues while an attempt is live: one link at a time
    /// is `LinkAdmission`'s rule, and this is the surface obeying it.
    ///
    /// `files` is the batch the user had staged when they pressed. It is ARMED,
    /// not sent — see invariant 3.
    @discardableResult
    public func connect(peerId: String,
                        peerLabel: String,
                        files: [FileMeta] = [],
                        sources: [PlaintextSource] = []) -> Bool {
        guard !connection.isActive else { return false }
        guard canLink(peerId: peerId) else { return false }
        guard attached != nil, !signalingLost else {
            beginAttempt(peerLabel: peerLabel)
            finish(.roomLost)
            return false
        }
        // A pending prompt is answered by this Connect: to the device that is
        // asking it is Accept (`router.ensure` takes the held ask rather than
        // asking back), and to any other device it is Decline.
        if let pending = inboundAsk {
            inboundAsk = nil
            if pending.peerId != peerId { router?.declineAsk(promptId: pending.id) }
        }

        beginAttempt(peerLabel: peerLabel)
        if !files.isEmpty { armBatch(files: files, sources: sources) }
        beginLinkAttempt(peerId: peerId, peerLabel: peerLabel)
        return true
    }

    /// Ask the room for a link to one peer.
    ///
    /// Shared by the same-network path, where the user picked the device off a
    /// roster, and the pairing-code path, where the room resolved which peer is
    /// link-capable. Both arrive here having already claimed the attempt; what
    /// this adds is the one `ensure` and the observer on its outcome.
    private func beginLinkAttempt(peerId: String, peerLabel: String) {
        self.peerLabel = peerLabel
        let mine = generation
        // The room is still deciding which relay this link will be built on.
        // Held rather than asked: `ensure` is what puts the first legal `link/1`
        // request or offer on the wire, and its thirty-second request timeout
        // starts with it. The screen already says `requesting`, which is the
        // truth — this side has decided to ask.
        let held = !relayGateOpen
        // **Parked BEFORE the line below, and the order is the point.**
        // Publishing `requesting` is what claims this module's surface, and the
        // app's availability observer answers that claim synchronously by
        // shutting the acceptance gate. Inbound frames are routed on the
        // socket's own delivery queue, so a reservation written after the claim
        // leaves a window in which the gate refuses the very peer this intent
        // names. Writing it first closes that window: the gate is never shut
        // against this peer at any instant an inbound frame could observe.
        if held { gatedLinkAttempt = (peerId: peerId, peerLabel: peerLabel, generation: mine) }
        if !connection.hasPeer { connection = .requesting }
        guard !held else {
            // Naming a peer in a link intent is the strongest evidence this room
            // has that the peer is there, and on the initiating side it can
            // precede every frame the peer sends. It also RETARGETS the grace
            // rather than merely starting one: whatever the room was waiting for
            // before, this is the peer the link is now going to be built with.
            armRelayGrace(for: peerId, generation: mine)
            return
        }
        startLinkRequest(peerId: peerId, peerLabel: peerLabel, generation: mine)
    }

    /// The half of `beginLinkAttempt` that actually reaches the wire, split out
    /// so the relay gate can run it later without re-entering the attempt setup
    /// above (which would bump the generation the held attempt belongs to).
    private func startLinkRequest(peerId: String, peerLabel: String, generation mine: Int) {
        guard mine == generation else { return }
        guard let router else {
            // No room is routed, so nothing can be asked. Refusing here is the
            // same answer `connect`'s own guard gives, one layer in.
            finish(.roomLost)
            return
        }
        let operation = router.ensure(peerId: peerId)
        // Settlement can already have happened — `ensure` answers synchronously
        // for an unsupported or busy room — and `observe` then calls back inline,
        // which is why the hop below reads the generation rather than the state.
        requestObserver = operation.observe { [weak self] outcome in
            Task { @MainActor in self?.requestSettled(outcome, generation: mine) }
        }
    }

    /// Arm one batch, replacing nothing. See `armedBatches`.
    private func armBatch(files: [FileMeta], sources: [PlaintextSource]) {
        armedBatches.append(ArmedBatch(files: files, sources: sources))
    }

    private func beginAttempt(peerLabel: String) {
        generation += 1
        authenticationGeneration += 1
        // A new attempt supersedes one that was waiting for the relay gate, and
        // one that was waiting for a configuration to hand the legacy path. The
        // generation stamp already makes both inert; clearing them as well keeps
        // a dead peer id out of this object's state.
        gatedLinkAttempt = nil
        deferredLegacyFallback = nil
        projectionObservers.removeAll()
        self.peerLabel = peerLabel
        actionError = nil
        verification = .notRequired
        pendingMessage = nil
        // **The composer's text belongs to the peer it was written for.** A new
        // attempt is a new peer — the user connecting to someone else, or a
        // device reaching this one unsolicited from an ended page — and the
        // transcript above is already dropped for exactly that reason. A draft
        // or a handed-back message left here would sit in the next peer's
        // composer one tap from being sent to somebody it was never meant for.
        replaceDraft(with: "")
        returnedDraft = nil
        armedBatches = []
        textModel = nil
        fileModel = nil
        attemptBinding = nil
        connection = .requesting
    }

    private func requestSettled(_ outcome: LinkRequestOperation.Outcome, generation mine: Int) {
        guard mine == generation else { return }
        switch outcome {
        case .establishing:
            // The room is building something. Whether that is an establishment
            // this side offered or one the peer answered is not this layer's
            // business; the attempt's own projection says what happened.
            if case .requesting = connection { connection = .establishing(sas: nil) }
        case .refused:
            finishUnestablished(.refused)
        case .timedOut:
            finishUnestablished(.timedOut)
        case .cancelled:
            // A room epoch ended, or the peer left the roster. Both already have
            // a truthful ending on the path that caused them; this settlement is
            // the echo, and re-finishing would overwrite the better reason.
            finishUnestablished(.closed)
        }
    }

    /// A request outcome may only end an attempt that never reached a link. Once
    /// an attempt has a projection, that projection's `ended` is the reason, and
    /// the request's echo must not overwrite it.
    private func finishUnestablished(_ reason: LinkWorkspaceEnding) {
        guard connection.isActive, attemptBinding == nil else { return }
        session.end()
        finish(reason)
    }

    // MARK: - assembling one

    /// Build the link the router admitted, and take the app's authoritative
    /// answer about whether it may have the Workspace.
    private func buildAssembly(peerId: String,
                               role: Role,
                               initialSignal: JSONValue?) -> LinkSessionAssembly {
        // UNSOLICITED means nothing on this side had an attempt yet: the peer's
        // offer, or its request, is what created this one.
        let unsolicited = !connection.isActive
        if unsolicited {
            beginAttempt(peerLabel: peerLabelResolver?(peerId) ?? peerId)
        }
        connection = .establishing(sas: nil)
        let mine = generation

        // Non-nil by construction: `LinkRoomSession.begin` is reached only from
        // the router, and the router routes only while it is attached — a socket
        // this object cleared has already had `router.detach()` called on it. The
        // fallback is a socket that is already closed rather than a crash or an
        // assembly nobody can produce: an establishment on it sends nothing,
        // hears nothing, and reaches the same truthful `establishmentFailed` its
        // own deadlines would have produced on a dead room.
        let signaling = attached ?? LinkWorkspaceModel.detachedSignaling()
        // The room's renewal seam travels with the composition. Nil for a
        // same-network room, which has no relayed bound to renew and must make
        // no backend call of its own.
        let renewal = pairing.map { renewalSeam(for: $0, generation: mine) }
        let assembly = assemble(signaling,
                                peerId,
                                role,
                                (roomICE?.servers ?? iceSnapshot).map(rtcServer),
                                roomICE?.relayOnly ?? false,
                                authenticationGeneration,
                                receiveDirectory(),
                                admission,
                                initialSignal,
                                renewal)

        attemptBinding = assembly.attempt
        textModel = assembly.attempt.model
        fileModel = assembly.attempt.fileModel
        observe(assembly.attempt.model, generation: mine)

        // Invariant 5: the advisory gate answered on the socket's queue; this is
        // the authoritative answer. It runs on the NEXT main-actor turn because
        // `LinkRoomSession.begin` still owns this one and must be allowed to
        // finish installing the establishment it is about to hold.
        if unsolicited, let shouldAcceptLink, !shouldAcceptLink(peerId) {
            Task { @MainActor [weak self] in
                guard let self, self.generation == mine else { return }
                self.leave(ending: .unavailable)
            }
        }
        return assembly
    }

    /// Follow the attempt's own projection rather than its event stream.
    ///
    /// `LinkSessionAttempt.onLifecycle` belongs to `LinkRoomSession` — it is
    /// installed immediately after `assemble` returns, and a second claimant
    /// would silently take the room's own two facts away from it. The projection
    /// is fed from the SAME ordered delivery, one hop earlier, so following it is
    /// the same information without a second owner.
    private func observe(_ model: LinkSessionPresentationModel, generation mine: Int) {
        model.$phase
            .sink { [weak self] phase in
                Task { @MainActor in self?.phaseChanged(phase, generation: mine) }
            }
            .store(in: &projectionObservers)
        model.$textStatus
            .sink { [weak self] status in
                Task { @MainActor in self?.textStatusChanged(status, generation: mine) }
            }
            .store(in: &projectionObservers)
    }

    private func phaseChanged(_ phase: LinkSessionConnectionPhase, generation mine: Int) {
        guard mine == generation else { return }
        switch phase {
        case let .establishing(sas):
            if case .open = connection { return }
            connection = .establishing(sas: sas)
            if let sas { armVerificationIfNeeded(sas) }
        case let .open(_, sas):
            connection = .open(sas: sas)
            armVerificationIfNeeded(sas)
            releaseHeldWork()
        case let .ended(reason):
            finish(ending(for: reason))
        }
    }

    private func textStatusChanged(_ status: LinkTextStatus, generation mine: Int) {
        guard mine == generation else { return }
        switch status {
        case .open:
            flushPendingMessage()
        case .refused, .ended, .failed:
            // The draft the user typed is theirs and is handed back rather than
            // discarded; nothing here has claimed it was delivered.
            if let held = pendingMessage {
                actionError = L10n.t(.linkMessagesDeclined)
                returnedDraft = held
                pendingMessage = nil
            }
        case .incomingRequest:
            // The peer asked to talk on a link this side already consented to.
            // See `admitConversation` — the answer is not a question.
            admitConversation()
        case .idle, .waitingAccept:
            break
        }
    }

    /// The preference is read ONCE per link, at the first digits this link
    /// produced. Reading it again on `opened` would let a preference flipped
    /// mid-handshake decide the gate, which is exactly the timing dependency the
    /// legacy models avoid.
    private func armVerificationIfNeeded(_ digits: String) {
        guard verification == .notRequired, !digits.isEmpty else { return }
        guard requiresVerification() else { return }
        verification = .pending(sas: digits)
    }

    private func ending(for reason: LinkSessionRuntimeEnd) -> LinkWorkspaceEnding {
        switch reason {
        case .establishmentFailed, .wiringFailed: return .failed
        case .establishmentClosed, .stopped: return .closed
        case .linkEnded:
            // An open link that ended on its own. `LinkSessionRuntimeEnd` cannot
            // say WHY — the cause is a `LinkRecoveryError` the lane owner
            // consumed — but the room can: `LinkRecoveryCoordinator` releases a
            // clean close as `.closed` and a failure as `.failed`, and this
            // object owns the `LinkAdmission` both land on. Read here rather
            // than guessed, and read after the projection's own `ended`, which
            // the bridge delivers on a later main-actor turn than the release.
            return admission.phase == .failed ? .failed : .closed
        }
    }

    // MARK: - the verification boundary

    public var isVerificationPending: Bool {
        if case .pending = verification { return true }
        return false
    }

    /// The digits the user is being asked to compare, or nil.
    public var sasToCompare: String? {
        guard case let .pending(sas) = verification else { return nil }
        return sas
    }

    /// The user compared the digits and they matched. Idempotent, and the only
    /// way held work is released.
    public func confirmSAS() {
        guard case .pending = verification else { return }
        verification = .confirmed
        actionError = nil
        releaseHeldWork()
    }

    /// They did not match. Terminal, and named as its own ending so the screen
    /// can say why rather than reporting an ordinary hangup.
    public func rejectSAS() {
        guard case .pending = verification else { return }
        leave(ending: .verificationRejected)
    }

    /// Whether the link will take work right now.
    public var acceptsWork: Bool { connection.isOpen && !isVerificationPending }

    /// **Which attempt this object is currently running**, as an opaque value
    /// that changes exactly when the attempt does and never returns to an
    /// earlier one.
    ///
    /// Read-only and compared, never rendered: it names nothing about the peer
    /// and carries no meaning outside one process. It exists because
    /// `acceptsWork` cannot distinguish "still the link you were looking at"
    /// from "a different link, in the same place, that is also open" — the two
    /// have the same state and different peers. A view that survives an attempt
    /// ending, which `TransferLinkPane` does, has to ask this as well before it
    /// acts on something the user started under the previous one.
    ///
    /// `beginAttempt` is the sole writer and it is on every path into a new
    /// attempt, solicited or not, so no substitution can leave this unchanged.
    public var attemptGeneration: Int { generation }

    /// Everything held behind the boundary, released once and in one order: the
    /// armed batch first, because it is what the user asked for before they were
    /// asked anything, then a message they typed while waiting.
    private func releaseHeldWork() {
        guard acceptsWork else { return }
        releaseArmedBatches()
        // A request that arrived while the digits were on screen was held, not
        // refused. It is admitted here rather than by the status observer,
        // because the status has not changed — the BOUNDARY has.
        admitConversation()
        if pendingMessage != nil { flushOrOpenConversation() }
    }

    /// Every armed batch, in the order the user chose them, and each cleared
    /// from the queue BEFORE it is handed over — so a lane that refuses one
    /// leaves an `actionError` rather than a batch that is both armed and
    /// enqueued.
    private func releaseArmedBatches() {
        guard !armedBatches.isEmpty, let attempt = attemptBinding else { return }
        let waiting = armedBatches
        armedBatches = []
        for batch in waiting {
            enqueue(files: batch.files, sources: batch.sources, on: attempt)
        }
    }

    // MARK: - the conversation

    /// Whether the composer may accept typing.
    ///
    /// Deliberately true before a conversation exists: pressing Send is what
    /// OPENS one, so a composer disabled until the peer had consented would be a
    /// composer nobody could ever use. What it is NOT true for is a link that is
    /// not open, or one whose digits have not been compared.
    public var canCompose: Bool { acceptsWork }

    /// Whether the peer is being asked, right now, to accept a conversation this
    /// side opened. What the composer's "waiting" note renders on.
    public var isWaitingForConversation: Bool {
        textModel?.textStatus == .waitingAccept || pendingMessage != nil
    }

    /// Send one message, opening the conversation if this is the first.
    ///
    /// The lane's consent step is preserved exactly: the peer sees a request and
    /// answers it. What this removes is the user having to know that — the draft
    /// is held for the one round trip and sent the instant the lane says open.
    /// **One message may be waiting for a conversation at a time.**
    ///
    /// A second Send while the first is still waiting for the peer to accept
    /// used to overwrite `pendingMessage` — the first message was gone, with no
    /// error and no trace, and the composer had already been cleared for it.
    /// Refusing says so instead, and leaves the words where the user can still
    /// see them.
    ///
    /// `canSendMessage` is the same answer, published so the button can be
    /// disabled rather than only refusing after the press.
    /// **Reports whether it TOOK the message**, so a composer cannot infer
    /// acceptance from having called it.
    ///
    /// The view used to clear its draft unconditionally after calling this. Every
    /// refusal above therefore erased the words it was refusing: a ⌘Return while
    /// a first message was still waiting for the peer was declined by the model
    /// AND wiped by the view, in the same turn, leaving an error about a message
    /// the user could no longer see.
    ///
    /// `@discardableResult` for the callers that genuinely do not care — a
    /// headless host driving a scripted send — while the composer must care and
    /// is guarded by a source rule that says so.
    @discardableResult
    public func send(message body: String) -> Bool {
        guard !body.isEmpty else { return false }
        guard acceptsWork else {
            actionError = L10n.t(.linkNotReady)
            return false
        }
        guard pendingMessages == .replaceWaiting || pendingMessage == nil else {
            actionError = L10n.t(.linkNotReady)
            return false
        }
        pendingMessage = body
        flushOrOpenConversation()
        return true
    }

    /// Whether a Send would be taken right now. False while one message is
    /// already waiting for the conversation to open.
    public var canSendMessage: Bool {
        guard acceptsWork else { return false }
        return pendingMessages == .replaceWaiting || pendingMessage == nil
    }

    /// **Send the model-owned `draft`, clearing it only if the lane took it.**
    ///
    /// The composer transaction in one place, so a surface cannot re-derive it
    /// wrongly: trim, ask `send(message:)`, and empty the draft ONLY on
    /// acceptance. A refusal — a message already waiting under
    /// `.refuseWhileWaiting`, a link that is not open or not verified — leaves
    /// every character where the user typed it. A second tap after an accepted
    /// send finds an empty draft and does nothing, so a double tap cannot send
    /// twice or replace the first.
    @discardableResult
    public func submitDraft() -> Bool {
        let body = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return false }
        guard send(message: body) else { return false }
        replaceDraft(with: "")
        return true
    }

    /// Whether the composer's Send would do anything right now: the same answer
    /// `submitDraft` gives, asked before the press.
    public var canSubmitDraft: Bool {
        canSendMessage && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func flushOrOpenConversation() {
        guard let attempt = attemptBinding, let status = textModel?.textStatus else { return }
        switch status {
        case .open:
            flushPendingMessage()
        case .idle, .ended, .refused, .failed:
            do {
                try attempt.openTextConversation()
                actionError = nil
            } catch {
                returnedDraft = pendingMessage
                pendingMessage = nil
                actionError = ErrorCopy.message(for: error)
            }
        case .waitingAccept, .incomingRequest:
            // Already asked, or being asked. The draft waits for the answer.
            break
        }
    }

    private func flushPendingMessage() {
        guard acceptsWork, let body = pendingMessage, let attempt = attemptBinding else { return }
        do {
            try attempt.sendText(body)
            pendingMessage = nil
            actionError = nil
        } catch {
            returnedDraft = pendingMessage
            pendingMessage = nil
            actionError = ErrorCopy.message(for: error)
        }
    }

    /// **Take the peer's conversation request, because it was already answered.**
    ///
    /// A link is entered on purpose. One side minted a pairing code and passed it
    /// on, or typed a code they were given, or picked a named device off a roster
    /// — and then both sides compared six digits out loud. Asking again, in a
    /// two-button strip three lines high, was asking a user to consent to talking
    /// to the person they had just verified they were talking to. Every real
    /// answer was yes, and the one thing the prompt reliably did was leave the
    /// peer's `waitingAccept` spinner running until somebody noticed it.
    ///
    /// What did NOT move is the boundary that matters. This is admission, not
    /// authorisation, and it is bounded by exactly three facts, each of which is
    /// re-read here rather than assumed by whoever called:
    ///
    ///  - **`acceptsWork`** — the link is open AND the digits are answered. While
    ///    `verification` is `pending` nothing is admitted, and `releaseHeldWork`
    ///    is the only thing that revisits it. So a request that arrives during
    ///    the SAS is held, exactly as an armed batch is, and a link the user
    ///    rejects is torn down having admitted nothing.
    ///  - **an attempt** — `attemptBinding` is nil before a link is assembled and
    ///    again the instant `finish` runs, so a request settling after the
    ///    session ended reaches no lane.
    ///  - **the lane's own state** — `incomingRequest` and nothing else, so this
    ///    is idempotent and cannot re-answer a conversation that is already open.
    ///
    /// It stays deliberately narrow: the file lane's `acceptInboundBatch` is
    /// untouched, because accepting a manifest releases a write to this user's
    /// disk and is a decision about content rather than about the connection.
    private func admitConversation() {
        guard acceptsWork,
              let attempt = attemptBinding,
              textModel?.textStatus == .incomingRequest else { return }
        do { try attempt.acceptTextConversation(); actionError = nil }
        catch { actionError = ErrorCopy.message(for: error) }
    }

    // MARK: - the transfer

    /// Queue one more batch on the SAME link. No new code, no new digits.
    ///
    /// Held behind the verification boundary while it is pending, and ARMED
    /// rather than dropped — the user asked for this batch and is owed it once
    /// they have answered.
    public func send(files: [FileMeta], sources: [PlaintextSource]) {
        guard !files.isEmpty else { return }
        // ARMED for every state that is not ready YET, and refused only for one
        // that never will be. A batch chosen while the link is still
        // establishing, or while the digits are unanswered, is an intent the
        // user is owed once the link can take it — dropping it there would lose
        // work silently, and sending it would be the leak this gate exists to
        // prevent.
        guard let attempt = attemptBinding, acceptsWork else {
            guard connection.isActive else {
                actionError = L10n.t(.linkNotReady)
                return
            }
            armedBatches.append(ArmedBatch(files: files, sources: sources))
            actionError = nil
            return
        }
        enqueue(files: files, sources: sources, on: attempt)
    }

    private func enqueue(files: [FileMeta],
                         sources: [PlaintextSource],
                         on attempt: LinkSessionAttempt) {
        do {
            // `stage` must answer with PRISTINE sources for every attempt the
            // driver makes, including a resumed one. `PlaintextSource` is a
            // value type over a class-held descriptor, so returning the captured
            // array hands back copies whose read offset is zero while the pinned
            // descriptor — the thing that stops the bytes being swapped between
            // consent and transmission — is the same one staging opened.
            try attempt.enqueueFiles(files: files) { sources }
            attempt.pumpFiles()
            actionError = nil
        } catch {
            actionError = ErrorCopy.message(for: error)
        }
    }

    /// Consent to the peer's manifest. Held behind the verification boundary:
    /// accepting a batch is releasing a write to this user's disk.
    public func acceptInboundBatch() {
        guard acceptsWork, let attempt = attemptBinding else { return }
        attempt.acceptInboundBatch()
    }

    public func rejectInboundBatch() { attemptBinding?.rejectInboundBatch() }

    public func cancelOutboundBatch() { attemptBinding?.cancelOutboundBatch() }

    public func cancelQueuedBatch(_ batch: Int) { attemptBinding?.cancelQueuedBatch(batch) }

    /// Drop a batch the user armed before the digits were compared. The one
    /// cancel with no lane behind it, because the lane never saw it.
    public func cancelArmedBatch() {
        armedBatches = []
    }

    // MARK: - the exit

    /// End the link, whatever state it is in. Idempotent.
    public func leave() { leave(ending: .closed) }

    /// **End the link AND discard the local text the user was warned about.**
    ///
    /// The confirmation on the exit says the transcript and the unsent draft are
    /// permanently discarded. `leave()` alone does not do that: `finish` keeps
    /// the projections on purpose, so the ended page still held the conversation
    /// — the warning was untrue, and the Done on that page then met the same
    /// predicate and asked a second time.
    ///
    /// So the confirmed path is its own operation and it does what it said,
    /// once. The FILE projection is deliberately kept: a terminal batch's
    /// result, its Reveal in Finder and its drag-out promise are not the local
    /// text anybody was warned about, and discarding them would be a second
    /// unannounced loss in the other direction.
    public func leaveDiscardingLocalText() {
        leaveDiscardingLocalText(dismissIfEnded: true)
    }

    /// A Leave confirmation can outlive the connection. Only an explicit
    /// Done confirmation authorizes dismissing the terminal file results.
    public func leaveDiscardingLocalText(dismissIfEnded: Bool) {
        // **All three holders, in one place.** The view used to clear the draft
        // itself and then dismiss, which missed `returnedDraft` — a message the
        // lane handed back after a refusal survived a user-CONFIRMED destructive
        // Done and rode into the next session, invisible and unasked for. Every
        // piece of model-owned local text goes through this operation now, so a
        // fourth holder would be added here rather than in a view.
        replaceDraft(with: "")
        returnedDraft = nil
        pendingMessage = nil
        if dismissIfEnded, case .ended = connection {
            // Already terminal: there is nothing left to end, and the confirmed
            // action on that page is Done — the user is finished looking. So
            // this dismisses, exactly as an ordinary Done does, including the
            // file results it has always cleared.
            dismiss()
            return
        }
        leave()
        // After `finish`, so the ending is published with the transcript already
        // gone rather than in a frame that still shows it. The FILE projection is
        // deliberately kept: a terminal batch's result is not the local text
        // anybody was warned about.
        textModel = nil
    }

    private func leave(ending reason: LinkWorkspaceEnding) {
        guard connection.isActive else { return }
        // Retires the attempt and releases the room. The attempt's bridge is
        // silenced first, so the teardown produces no projection change and this
        // reason is the one the screen keeps.
        session.end()
        finish(reason)
    }

    /// Return to idle and keep the terminal reason on screen.
    ///
    /// The projections are deliberately KEPT: a committed batch's Reveal in
    /// Finder, a failed batch's manifest and the transcript the user was reading
    /// all outlive the link, exactly as the legacy models' terminal states do.
    /// `dismiss()` is what clears them.
    private func finish(_ reason: LinkWorkspaceEnding) {
        requestObserver?.cancel()
        requestObserver = nil
        projectionObservers.removeAll()
        // A message the lane never took goes back to the user, not into the
        // ending. The link is over; the words are still theirs.
        if let held = pendingMessage { returnedDraft = held }
        pendingMessage = nil
        attemptBinding = nil
        armedBatches = []
        if case .pending = verification { verification = .notRequired }
        // The code's socket goes with the attempt it existed for. A room left
        // open would keep this device in a pairing room nobody is looking at,
        // and its TURN credential would keep counting down against nothing.
        endPairingRoom()
        connection = .ended(reason)
        attachPending()
    }

    /// The user is done looking at the finished session.
    public func dismiss() {
        guard case .ended = connection else { return }
        connection = .idle
        textModel = nil
        fileModel = nil
        peerLabel = nil
        actionError = nil
        verification = .notRequired
        // `signalingLost` is deliberately NOT cleared. It is a fact about the
        // ROOM, not about the session the user just dismissed, and clearing it
        // here would let the next `connect` pass its own guard and send a
        // request into a socket that is gone — a thirty-second timeout instead
        // of an immediate, truthful refusal. Only attaching a live socket
        // clears it.
        attachPending()
    }

    /// **The user has read the refusal.**
    ///
    /// Its own entry point rather than a clause inside `dismiss()`, because
    /// `dismiss()` guards on `case .ended` and this state is `.idle`: no attempt
    /// was ever claimed, so there is no ended connection to clear. Folding the
    /// two together would either loosen that guard — which is what keeps a live
    /// link from being dismissed out from under itself — or leave this flag
    /// permanently set on a surface whose Cancel appeared to do nothing.
    public func dismissUnsupportedPairingPeer() {
        unsupportedPairingPeer = false
        pairingPeerIsCli = false
    }

    /// Whether the Workspace should be rendering this object at all: a live
    /// attempt, or a terminal one whose result the user has not dismissed.
    ///
    /// **`watching` is deliberately false.** A joined code with no peer yet is
    /// not a link session — it is the pairing surface the user is already
    /// looking at, with its code, its QR and its expiry — and taking the screen
    /// there would replace that with an empty link pane and then, if the peer
    /// turned out to be legacy, replace it back. The link pane appears when
    /// there is a peer to name.
    public var hasSession: Bool {
        switch connection {
        case .idle, .watching: return false
        case .requesting, .establishing, .open, .ended: return true
        }
    }
}

/// A signalling client on a channel that is already closed.
///
/// The unreachable branch of `buildAssembly`, given a value instead of a crash.
/// It is deliberately a real `SignalingClient` rather than an optional threaded
/// through `LinkRoomSession`: making assembly failable would give the room a
/// refusal path whose admission release nothing currently performs, which is a
/// worse failure than an establishment that times out.
extension LinkWorkspaceModel {
    static func detachedSignaling() -> SignalingClient {
        SignalingClient(channel: ClosedWebSocketChannel(), name: "")
    }
}

/// Open nothing, send nothing, deliver nothing. `isOpen` is false from the
/// first instant, so `SignalingClient` never reports a join and nothing built on
/// it can mistake it for a room.
final class ClosedWebSocketChannel: WebSocketChannel {
    var onOpen: (() -> Void)?
    var onText: ((String) -> Void)?
    var onClose: (() -> Void)?
    var isOpen: Bool { false }
    func send(_ text: String) {}
    func close() {}
}

/// **Where a pairing room's relay-RTT exchange lives before it has a pool.**
///
/// A code room now joins in the same turn its `/api/ice` fetch starts, so for
/// one round trip the socket is delivering frames into a room that has no
/// `RelayNegotiator` — a negotiator is built FROM the pool that answer carries,
/// and there is no pool yet.
///
/// Dropping what lands in that window is not free, and it is not self-healing.
/// A peer broadcasts its map when it sees this side join and then once more per
/// probe that answers; a peer that finished probing before we arrived sends the
/// greet and nothing after it. So a map lost here is lost for the ROOM, the
/// choice is made from one side's measurements, and the link is built on the
/// capped fallback instead of the relay the two peers actually agree is
/// closest — which is the exact defect the exchange exists to remove.
///
/// So the frames are held, in order, and replayed into the negotiator the
/// instant it exists. Only frames that parse as a map are held: everything else
/// on this socket — every SDP, candidate, capability hello and rename — is the
/// negotiator's no-op, and buffering those would let ordinary traffic evict the
/// two or three frames this is for.
///
/// Lock-guarded and `@unchecked Sendable` for the same reason every other box in
/// this file is: the socket's delivery queue writes it and the main actor
/// installs the negotiator. The negotiator is READ at call time rather than
/// captured by the listener, because it does not exist when that listener is
/// registered.
final class LinkRelayInbox: @unchecked Sendable {
    private let lock = NSLock()
    private var negotiator: RelayNegotiator?
    private var held: [(from: String, data: JSONValue)] = []

    /// A peer's whole exchange is one greet plus one frame per relay it
    /// measured, and a pool is single digits — so this is a backstop against a
    /// peer that never stops talking, not a working limit. Over it the newest
    /// frames are dropped rather than the oldest: within one room a peer's map
    /// only grows, so what is already held is a prefix of what is coming, and
    /// the peer's next cumulative send supersedes anything missed.
    private static let limit = 32

    /// Route one inbound frame, whether or not the pool has arrived yet.
    func handleSignal(from: String, data: JSONValue) {
        lock.lock()
        if let negotiator {
            lock.unlock()
            negotiator.handleSignal(from: from, data: data)
            return
        }
        // Parsed here so only real maps are held. `RelayNegotiator.handleSignal`
        // applies the same decoder, so a frame this accepts is a frame it will
        // merge, and one this rejects is one it would have ignored.
        guard RelayRttMessage.decode(data) != nil, held.count < Self.limit else {
            lock.unlock()
            return
        }
        held.append((from: from, data: data))
        lock.unlock()
    }

    /// This room's pool arrived. Install the negotiator and give it everything
    /// that got here first, in arrival order.
    ///
    /// The negotiator is published BEFORE the replay, so a frame arriving on the
    /// delivery queue mid-replay goes straight to it rather than into a buffer
    /// nothing will drain again. That can reorder one frame against the replay,
    /// which merging makes harmless: `handleSignal` merges rather than assigns,
    /// and within a room a peer's map only grows.
    func adopt(_ negotiator: RelayNegotiator) {
        lock.lock()
        self.negotiator = negotiator
        let pending = held
        held = []
        lock.unlock()
        for frame in pending { negotiator.handleSignal(from: frame.from, data: frame.data) }
    }

    /// A peer left before the pool arrived. Its map goes with it, exactly as
    /// `RelayNegotiator.peerLeft` drops one that had already been merged: a
    /// grace that a departed peer's measurements satisfy instantly is not a
    /// grace at all.
    func peerLeft(_ peerId: String) {
        lock.lock()
        held.removeAll { $0.from == peerId }
        lock.unlock()
    }

    /// Nothing will ever merge these: the room ended, or its answer named no
    /// pool at all.
    func retire() {
        lock.lock()
        held = []
        lock.unlock()
    }
}

/// The active room's capability registry, readable from the socket's delivery
/// queue.
///
/// `LinkAdmission.supportsLink` is consulted while routing an inbound frame,
/// off the main actor, and the answer depends on WHICH room is attached: a
/// pairing code's announcements live in its own registry, which is discarded
/// with the code. `PeerCapabilityRegistry` is itself lock-guarded; what this
/// adds is a lock-guarded reference to whichever one is current.
final class LinkCapabilityBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _registry: PeerCapabilityRegistry?

    var registry: PeerCapabilityRegistry? {
        get { lock.lock(); defer { lock.unlock() }; return _registry }
        set { lock.lock(); _registry = newValue; lock.unlock() }
    }

    func supportsLink(_ peerId: String) -> Bool {
        registry?.supports(peerId, LINK_CAPABILITY) ?? false
    }
}

/// The advisory half of inbound link admission: one boolean, readable from the
/// socket's delivery queue.
///
/// It exists for the reason `InboundGate` records — the decision has to be made
/// in the same instant the signal is seen, and hopping to the main actor first
/// would let two offers in one burst both find the room open. It is deliberately
/// nothing more than a mirror; the authoritative answer is asked again on the
/// main actor.
final class LinkAcceptanceGate: @unchecked Sendable {
    private let lock = NSLock()
    private var available = true
    private var reserved: String?

    var isAvailable: Bool {
        lock.lock(); defer { lock.unlock() }
        return available
    }

    /// **The general answer, OR the one peer this side is already building with.**
    ///
    /// `available` speaks for the SURFACE — "may an unsolicited link take it" —
    /// and the app writes it false the instant a module claims one. That is the
    /// right answer for a stranger and the wrong one for the peer this side has
    /// itself chosen, and the gap between those two is a real window rather than
    /// a theoretical one: a link attempt parked behind the room's relay gate has
    /// claimed the surface and published `requesting`, but has NOT yet reached
    /// `router.ensure`, so `LinkAdmission` is still `.idle` and its own
    /// `.requesting(peer)` exemption does not apply. A request arriving from
    /// that exact peer inside the hold was answered `busy`, and the peer settled
    /// `.refused` — measured against a built app in the macOS acceptance run.
    ///
    /// A remote peer cannot manufacture the exemption: the reservation is
    /// written only by this side's own parked intent and compared exactly, so a
    /// SECOND peer is still refused for the whole hold.
    func accepts(_ peerId: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if available { return true }
        guard let reserved else { return false }
        return reserved == peerId
    }

    func setAvailable(_ value: Bool) {
        lock.lock()
        available = value
        lock.unlock()
    }

    /// Bind, or release, the exact peer the exemption above is for.
    func reserve(_ peerId: String?) {
        lock.lock()
        reserved = peerId
        lock.unlock()
    }
}

/// Whether the ROUTED room requires consent for an unrequested link, readable
/// from the socket's delivery queue where `LinkAdmission` asks it.
///
/// Two facts, both owned on the main actor: which room is attached (only the
/// same-network one prompts) and what the composition declared. Starts at
/// "prompt, same-network room" — the fail-closed answer — so nothing is
/// admitted unasked before a composition or `attach` has said otherwise.
final class LinkConsentBox: @unchecked Sendable {
    private let lock = NSLock()
    private var prompts = true
    private var sameNetworkRoom = true

    var required: Bool {
        lock.lock(); defer { lock.unlock() }
        return prompts && sameNetworkRoom
    }

    func setPrompts(_ value: Bool) {
        lock.lock(); prompts = value; lock.unlock()
    }

    func setSameNetworkRoom(_ value: Bool) {
        lock.lock(); sameNetworkRoom = value; lock.unlock()
    }
}

/// The room socket, readable from the socket's own delivery queue.
///
/// `LinkAdmission.selfId` is consulted while routing an inbound frame, which
/// happens off the main actor, so the model's `attached` property — which is
/// main-actor isolated — cannot answer it. This holds the same reference behind
/// a lock. `SignalingClient.selfId` has a lock of its own, so reading through
/// this is safe from any thread.
final class LinkSocketBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _client: SignalingClient?

    var client: SignalingClient? {
        get { lock.lock(); defer { lock.unlock() }; return _client }
        set { lock.lock(); _client = newValue; lock.unlock() }
    }

    var selfId: String { client?.selfId ?? "" }
}
