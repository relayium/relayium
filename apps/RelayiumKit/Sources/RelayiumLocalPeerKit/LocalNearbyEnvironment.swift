import Foundation
import RelayiumAppKit
import RelayiumKit
import RelayiumShareKit

/// Apple local discovery. Both platforms use the same framing and service.
public enum LocalNearbyEnvironment {
    /// What this build advertises on the local link, read from the SAME function
    /// that composes the roster hello and the SDP confirmation
    /// (`advertisedLinkCapabilities`). One source, so the TXT record cannot
    /// promise a wire the routing predicate would then refuse — the drift the
    /// shared announcer exists to prevent, one transport further out.
    ///
    /// The local link is the code-less room by construction: there is no pairing
    /// code on this path, so the room half of the predicate is constant here.
    public static var advertisedCapabilities: [String] {
        advertisedLinkCapabilities(linkRoomActive: linkRoomActive(isCodelessRoom: true))
    }

    @MainActor
    public static func makeDiscoveryModel(
        transport: @escaping () -> LocalPeerTransport = { NetworkLocalPeerTransport() }
    ) -> LanDiscoveryModel {
        LanDiscoveryModel(prepare: {
            prepareLocal(transport: transport(), capabilities: advertisedCapabilities)
        }, mode: .localNetwork, reconnectingCopy: .nearbyIOSReconnecting)
    }

    /// The Mac only accepts link sessions. Its TXT record must agree with
    /// its link-only hello, including when the user switches back and forth.
    @MainActor
    public static func installMacOption(
        on discovery: LanDiscoveryModel, defaults: UserDefaults,
        transport: @escaping () -> LocalPeerTransport = { NetworkLocalPeerTransport() }
    ) {
        discovery.configureLocalAlternative(defaults: defaults) {
            prepareLocal(transport: transport(),
                         capabilities: linkOnlyCapabilities(linkRoomActive: linkRoomActive(isCodelessRoom: true)))
        }
    }

    /// The Android and Apple TXT parsers reject names above 64 UTF-8 bytes.
    /// Keep complete characters and show exactly what went into the record.
    static func announcementName(_ raw: String) -> String {
        var name = ""
        for character in safeDisplayName(raw).trimmingCharacters(in: .whitespacesAndNewlines) {
            guard name.utf8.count + character.utf8.count <= LocalPeerAdvertisement.maximumNameBytes else {
                break
            }
            name.append(character)
        }
        return name.isEmpty ? "Relayium" : name
    }

    @MainActor
    private static func prepareLocal(transport: LocalPeerTransport,
                                     capabilities: [String]) -> PreparedNearbyConnection {
        let advertisement = LocalPeerAdvertisement(
            identity: LocalPeerAdvertisement.mintIdentity(),
            name: announcementName(AppEnvironment.deviceName()),
            capabilities: capabilities)
        let channel = LocalPeerSignalingChannel(advertisement: advertisement,
                                                transport: transport)
        // Nothing is armed here. `SignalingClient` installs the channel's
        // `onOpen`/`onText`/`onClose`, but the DISCOVERY MODEL's own
        // callbacks and capability listener go onto the client after this
        // closure returns — so `begin()` is handed back as the activation
        // and runs only once that installation is complete. A transport
        // that is ready synchronously (a peer already on the link) would
        // otherwise announce the roster into handlers not yet installed.
        let client = SignalingClient(channel: channel, name: advertisement.name)
        return PreparedNearbyConnection(client: client,
                                        activate: { channel.begin() })
    }
}
