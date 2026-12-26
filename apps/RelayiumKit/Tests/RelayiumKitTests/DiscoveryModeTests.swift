import XCTest
@testable import RelayiumAppKit
@testable import RelayiumKit
@testable import RelayiumLocalPeerKit
import RelayiumShareKit

private final class DiscoveryStream: LocalPeerConnection {
    var onBytes: ((Data) -> Void)?
    var onClosed: (() -> Void)?
    func start() {}
    func send(_ bytes: Data) {}
    func cancel() {}
}

private final class DiscoveryRadio: LocalPeerTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var current: LocalPeerAdvertisement?
    private var sink: LocalPeerTransportDelegate?
    var advertisement: LocalPeerAdvertisement? { lock.withLock { current } }
    var listener: LocalPeerTransportDelegate? { lock.withLock { sink } }

    func start(advertising advertisement: LocalPeerAdvertisement, delegate: LocalPeerTransportDelegate) {
        lock.withLock { current = advertisement; sink = delegate }
        delegate.localPeerTransportDidStart()
    }

    func connect(to peer: LocalPeerAdvertisement) -> LocalPeerConnection { DiscoveryStream() }
    func stop() { lock.withLock { current = nil; sink = nil } }
}

private actor DiscoveryICE: ICEConfigClient {
    private(set) var calls = 0
    private(set) var cancellations = 0
    func fetch(code: String) async throws -> ICEConfig {
        calls += 1
        do {
            try await Task.sleep(nanoseconds: 30_000_000_000)
        } catch {
            cancellations += 1
            throw error
        }
        throw AccountError.network
    }
}

@MainActor
final class DiscoveryModeTests: XCTestCase {
    private let suite = "discovery-test-" + UUID().uuidString
    private var defaults: UserDefaults { UserDefaults(suiteName: suite)! }
    private let sockets = SocketLog()
    private let transport = DiscoveryRadio()
    private let ice = DiscoveryICE()

    private func makeMac() -> (LanDiscoveryModel, TransferModule) {
        let model = LanDiscoveryModel(connect: { [sockets] in
            let socket = sockets.open()
            let client = SignalingClient(channel: socket, name: "Mac")
            socket.fireOpen()
            return client
        })
        LocalNearbyEnvironment.installMacOption(on: model, defaults: defaults) { [transport] in transport }
        let link = LinkWorkspaceModel(capabilities: model.capabilities,
                                      receiveDirectory: { FileManager.default.temporaryDirectory },
                                      requiresVerification: { true }, iceClient: ice,
                                      legacyFallback: .terminateUnsupported)
        model.localHello = linkOnlyCapsHello(linkRoomActive:)
        model.addRoomObserver(link)
        return (model, TransferModule(route: .nearby, link: link, code: AppEnvironment.makePairingCodeModel()))
    }

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<10_000 {
            if condition() { return }
            await Task.yield()
        }
        XCTFail("Expected discovery state was never reached")
    }

    func testChineseAndEmojiComputerNamesFitBothTXTParsers() {
        let long = String(repeating: "中", count: 20) + "🦊末尾"
        let actual = LocalNearbyEnvironment.announcementName(" \u{202e}" + long)
        XCTAssertEqual(actual, String(long.dropLast(2)))
        XCTAssertEqual(actual.utf8.count, 64)
        XCTAssertEqual(LocalNearbyEnvironment.announcementName("\u{0000}\n"), "Relayium")
        let entry = LocalPeerAdvertisement(identity: LocalPeerAdvertisement.mintIdentity(),
                                            name: actual, capabilities: ["link/1"])
        XCTAssertEqual(LocalPeerAdvertisement.parse(instanceName: entry.identity,
                                                     txtRecord: entry.txtRecord)?.name, actual)
    }

    func testServerLookupIsCancelledWhenSwitchingToLocal() async {
        let (model, module) = makeMac()
        defer { model.stop(); defaults.removePersistentDomain(forName: suite) }
        model.startResident()
        for _ in 0..<1_000 {
            if await ice.calls == 1 { break }
            await Task.yield()
        }
        XCTAssertTrue(model.changeDiscoveryMode(to: .localNetwork, owner: module))
        await waitUntil { model.state == .joined }
        for _ in 0..<1_000 {
            if await ice.cancellations == 1 { break }
            await Task.yield()
        }
        let calls = await ice.calls
        let cancelled = await ice.cancellations
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(cancelled, 1)
    }

    func testLocalMacAndIOSCanDiscoverEachOtherWithoutAHubOrICEFetch() async throws {
        let (mac, module) = makeMac()
        let mobile = DiscoveryRadio()
        let phone = LocalNearbyEnvironment.makeDiscoveryModel(transport: { mobile })
        defer { mac.stop(); phone.stop(); defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(mac.discoveryMode, .server)
        XCTAssertNil(transport.advertisement)
        XCTAssertTrue(mac.changeDiscoveryMode(to: .localNetwork, owner: module))
        XCTAssertNil(transport.advertisement, "off must stay off")
        phone.start()
        mac.startResident()
        await waitUntil { self.transport.advertisement != nil && mobile.advertisement != nil }
        let macAd = try XCTUnwrap(transport.advertisement)
        let phoneAd = try XCTUnwrap(mobile.advertisement)
        XCTAssertEqual(macAd.capabilities, linkOnlyCapabilities(linkRoomActive: true))
        XCTAssertEqual(phoneAd.capabilities, LocalNearbyEnvironment.advertisedCapabilities)
        mobile.listener?.localPeerTransport(didDiscover: [macAd])
        transport.listener?.localPeerTransport(didDiscover: [phoneAd])
        await waitUntil { mac.devices.first?.supportsLink == true && phone.devices.first?.supportsLink == true }
        XCTAssertEqual(mac.devices.map(\.id), [phoneAd.identity])
        XCTAssertEqual(phone.devices.map(\.id), [macAd.identity])
        XCTAssertTrue(module.link.canLink(peerId: phoneAd.identity))
        XCTAssertNil(mac.selectedId)
        XCTAssertNil(phone.selectedId)
        XCTAssertTrue(sockets.channels.isEmpty)
        let requests = await ice.calls
        XCTAssertEqual(requests, 0)
        let stale = transport.listener
        mac.select(phoneAd.identity)
        XCTAssertTrue(mac.changeDiscoveryMode(to: .server, owner: module))
        await waitUntil { self.transport.advertisement == nil }
        stale?.localPeerTransport(didDiscover: [phoneAd])
        stale?.localPeerTransportDidFail()
        for _ in 0..<1_000 {
            if await ice.calls == 1 { break }
            await Task.yield()
        }
        XCTAssertNil(mac.selectedId)
        XCTAssertTrue(mac.devices.isEmpty)
        XCTAssertEqual(mac.discoveryMode, .server)
        XCTAssertFalse(module.link.canLink(peerId: phoneAd.identity))
        XCTAssertEqual(sockets.channels.count, 1)
        let hubRequests = await ice.calls
        XCTAssertEqual(hubRequests, 1)
    }

    func testPauseAndSavedScopeNeverFallBackToServerOnFailure() async throws {
        let (model, module) = makeMac()
        defer { model.stop(); defaults.removePersistentDomain(forName: suite) }
        model.startResident()
        let hub = try XCTUnwrap(sockets.channels.first)
        model.pause()
        XCTAssertTrue(hub.closed)
        XCTAssertTrue(model.changeDiscoveryMode(to: .localNetwork, owner: module))
        model.startResident()
        XCTAssertTrue(model.isPaused)
        XCTAssertNil(transport.advertisement)
        let (restored, owner) = makeMac()
        defer { restored.stop() }
        XCTAssertEqual(restored.discoveryMode, .localNetwork)
        restored.startResident()
        await waitUntil { self.transport.listener != nil }
        transport.listener?.localPeerTransportDidFail()
        await waitUntil { if case .reconnecting = restored.state { return true }; return false }
        XCTAssertEqual(restored.state, .reconnecting(L10n.t(.discoveryLocalRetry)))
        XCTAssertEqual(sockets.channels.count, 1)
        XCTAssertTrue(restored.changeDiscoveryMode(to: .server, owner: owner))
        XCTAssertEqual(sockets.channels.count, 2)
        XCTAssertEqual(makeMac().0.discoveryMode, .server)
    }

    func testPendingInvitationBlocksLateModeConfirmation() async throws {
        let (model, module) = makeMac()
        defer { model.stop(); defaults.removePersistentDomain(forName: suite) }
        model.startResident()
        let hub = try XCTUnwrap(sockets.channels.first)
        hub.fireText(#"{"type":"welcome","name":"aaaaaaaaaaaaaaaa","ip":"127.0.0.1"}"#)
        hub.fireText(#"{"type":"peers","peers":[{"id":"bbbbbbbbbbbbbbbb","name":"Peer"}]}"#)
        await waitUntil { !model.devices.isEmpty }
        let peerID = "bbbbbbbbbbbbbbbb"
        hub.fire(Envelope(type: SignalType.signal, from: peerID, data: linkOnlyCapsHello(linkRoomActive: true)))
        await waitUntil { model.devices.first?.supportsLink == true }
        hub.fire(Envelope(type: SignalType.signal, from: peerID, data: linkRequestSignal()))
        await waitUntil { module.link.inboundAsk != nil }
        XCTAssertFalse(model.changeDiscoveryMode(to: .localNetwork, owner: module))
        XCTAssertEqual(module.link.inboundAsk?.peerId, peerID)
        XCTAssertFalse(hub.closed)
        module.link.declineInboundAsk()
        XCTAssertTrue(model.changeDiscoveryMode(to: .localNetwork, owner: module))
    }

    func testBusyAndLateServerFramesCannotChangeOrRepopulateTheList() async throws {
        let (model, module) = makeMac()
        defer { model.stop(); defaults.removePersistentDomain(forName: suite) }
        model.startResident()
        let socket = try XCTUnwrap(sockets.channels.first)
        XCTAssertTrue(module.presence.beginSession(.nearby))
        XCTAssertFalse(model.changeDiscoveryMode(to: .localNetwork, owner: module))
        XCTAssertFalse(socket.closed)
        module.presence.release(.nearby)
        socket.fireText(#"{"type":"welcome","name":"1234567890abcdef","ip":"127.0.0.1"}"#)
        socket.fireText(#"{"type":"peers","peers":[{"id":"old","name":"Old peer"}]}"#)
        XCTAssertTrue(model.changeDiscoveryMode(to: .localNetwork, owner: module))
        XCTAssertTrue(socket.closed)
        socket.fireRemoteClose()
        await waitUntil { model.state == .joined }
        XCTAssertTrue(model.devices.isEmpty)
        XCTAssertNil(model.selectedId)
        XCTAssertEqual(sockets.channels.count, 1)
        XCTAssertFalse(model.changeDiscoveryMode(to: .localNetwork, owner: module))
    }
}
