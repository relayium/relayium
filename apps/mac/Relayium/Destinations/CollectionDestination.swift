import SwiftUI
import RelayiumAppKit

struct CollectionDestination: View {
    @EnvironmentObject private var navigation: AppNavigationModel
    @EnvironmentObject private var session: AccountSession

    private var gate: AccountGate {
        AccountGate.from(session.state, bearer: session.bearerToken)
    }

    var body: some View {
        DestinationScaffold(title: L10n.t(.collectTitle), surface: .collection,
                            subtitle: L10n.t(.collectLinks)) {
            LinkDirection(collecting: true)
            if case let .allowed(access) = gate, let owner = session.collectionOwner {
                CollectionPanel(owner: owner, bearer: access.token, copyInvitation: copyCapabilityLink)
                    .id(AccountScope(accountId: owner, token: access.token))
            } else {
                SectionCard(title: L10n.t(.collectInbox)) {
                    CapabilityGateView(gate: gate, title: L10n.t(.collectPrompt),
                                       body: L10n.t(.collectPromptBody), isWholeSurface: true,
                                       onAccount: { navigation.selectAccount(intent: $0) })
                }
            }
            HelpCard(surface: .collection)
        }
    }
}

/// The people stay in place while the direction of the files changes.
struct LinkDirection: View {
    let collecting: Bool

    var body: some View {
        HStack(spacing: 16) {
            HStack(spacing: 7) {
                Image(systemName: "desktopcomputer")
                Image(systemName: collecting ? "arrow.left" : "arrow.right")
                    .foregroundStyle(Palette.textSecondary)
                    .font(.body.weight(.semibold))
                Image(systemName: "person.2.fill")
            }
            .font(.title2.weight(.medium))
            .foregroundStyle(Palette.action)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(L10n.t(collecting ? .collectFlow : .collectOutgoing))
                    .font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(L10n.t(collecting ? .collectIntro : .collectOutgoingInfo))
                    .foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(18)
        .background(Palette.heroBackground, in: RoundedRectangle(cornerRadius: Metrics.heroCorner))
        .overlay(RoundedRectangle(cornerRadius: Metrics.heroCorner).strokeBorder(Palette.cardBorder))
        .accessibilityIdentifier(collecting ? "collection-intro" : "download-link-intro")
    }
}
