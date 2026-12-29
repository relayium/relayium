import SwiftUI
import RelayiumKit

extension CollectionPage {
    func link(for entry: Entry) -> Address? { links.first { $0.id == entry.link } }

    func filteredEntries(_ query: String) -> [Entry] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return entries.filter {
            term.isEmpty || $0.reference.localizedCaseInsensitiveContains(term) ||
                link(for: $0)?.title.localizedCaseInsensitiveContains(term) == true
        }
    }

    static func addressState(_ address: Address, now: Date) -> L10nKey? {
        if address.state == "closed" { return .collectClosed }
        if address.fixed == false, let expiry = address.expires, expiry > 0,
           TimeInterval(expiry) <= now.timeIntervalSince1970 { return .collectExpired }
        switch address.state {
        case "paused": return .collectPaused
        case "open": return .collectActive
        default: return nil
        }
    }
}

struct CollectionBrowser: View {
    let page: CollectionPage
    let review: CollectionClient.Review?
    let hasCode: Bool
    let busy: Bool
    let previous: Bool
    let savedIDs: Set<String>
    let localIDs: Set<String>
    let share: (String) -> Void
    let edit: (CollectionPage.Address, Bool) -> Void
    let change: (CollectionPage.Address, CollectionAction) -> Void
    let filter: CollectionPage.Filter
    let selectFilter: (CollectionPage.Filter) -> Void
    @Binding var links: Bool
    @Binding var query: String
    @Binding var settings: Bool
    let inspect: (CollectionPage.Entry) -> Void
    let save: (CollectionClient.Review) -> Void
    let compare: (CollectionClient.Review) -> Void
    let navigate: (Bool) -> Void
    private var accent: Color {
        #if os(macOS)
        Color("RelayiumAccentLabel")
        #else
        Color.accentColor
        #endif
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Picker(L10n.t(.collectTitle), selection: $links) {
                    Text(L10n.t(.collectInbox)).tag(false)
                    Text(L10n.t(.collectLinks) + "  " + String(page.links.count)).tag(true)
                }
                .labelsHidden().pickerStyle(.segmented)
                .accessibilityIdentifier("collection-tabs")
                .disabled(busy)
            }
            if links {
                addresses
            } else {
                submissions
            }
        }
        #if os(macOS)
        .padding(16)
        .background(Color("RelayiumCard"), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color("RelayiumCardBorder")))
        #endif
    }

    private func empty(_ symbol: String, _ title: L10nKey, _ detail: L10nKey) -> some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.largeTitle).foregroundStyle(Color.indigo)
                .padding(.bottom, 4).accessibilityHidden(true)
            Text(L10n.t(title)).font(.headline)
            Text(L10n.t(detail)).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity).padding(20)
    }

    @ViewBuilder private var addresses: some View {
        if page.links.isEmpty {
            empty("link.badge.plus", .collectStart, .collectFirst)
        } else {
            ForEach(page.links) { address in
                Divider()
                addressRow(address)
            }
        }
    }

    private func addressRow(_ address: CollectionPage.Address) -> some View {
        let state = CollectionPage.addressState(address, now: Date())
        let fixed = address.fixed == true
        let local = localIDs.contains(address.id)
        let unlocked = local || (address.copied && hasCode && !page.profile.syncId.isEmpty)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                symbol(fixed ? "pin.fill" : "link")
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(verbatim: safeDisplayName(address.title)).font(.headline).lineLimit(2)
                        if let state { badge(state, active: state == .collectActive) }
                    }
                    HStack {
                        Text(L10n.t(fixed ? (address.personal == true ? .collectFixed : .collectLegacy) : .collectTemp))
                        if !fixed { expiry(address.expires) }
                        if address.protected == true && !fixed {
                            Image(systemName: "lock.fill").accessibilityLabel(L10n.t(.collectProtected))
                        }
                    }.font(.callout).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if state == .collectActive {
                    if unlocked {
                        Button { share(address.id) } label: {
                            Label(L10n.t(.commonShare), systemImage: "qrcode")
                        }
                    } else {
                        Button(L10n.t(.collectSettings)) { settings = true }
                    }
                }
                if state == .collectActive || state == .collectPaused {
                    Menu {
                        Button(L10n.t(address.personal == true ? .collectEditPassword : .collectEdit)) { edit(address, false) }
                        if !fixed { Button(L10n.t(.collectLimits)) { edit(address, true) } }
                        if fixed && address.personal != true {
                            Button(L10n.t(.collectReset)) { change(address, .reset) }
                            Button(L10n.t((address.pinUntil ?? 0) > 0 ? .collectManual : .collectWeekly)) {
                                change(address, .weekly)
                            }
                        }
                        Divider()
                        if state == .collectPaused {
                            Button(L10n.t(.collectResume)) { change(address, .resume) }
                        } else {
                            Button(L10n.t(.collectPause)) { change(address, .pause) }
                        }
                        Button(L10n.t(.collectClose), role: .destructive) { change(address, .close) }
                    } label: {
                        Image(systemName: "ellipsis.circle").accessibilityLabel(L10n.t(.collectMore))
                    }.fixedSize()
                }
            }
            if let total = address.bytes, total > 0, let used = address.usedBytes,
               let count = address.usedCount, let submissions = address.submissions {
                VStack(spacing: 6) {
                    ProgressView(value: Double(max(0, min(used, total))), total: Double(total))
                        .accessibilityLabel(L10n.t(.collectSize))
                    HStack {
                        Text(L10n.t(.collectSubmissions) + " " + String(count) + " / " + String(submissions))
                        Spacer()
                        Text(L10n.t(.collectRemaining) + " " + ByteCountFormatter.string(
                            fromByteCount: Int64(total - max(0, min(used, total))), countStyle: .file))
                    }.font(.callout).foregroundStyle(.secondary)
                }
                .padding(.leading, 48)
            }
            HStack(spacing: 6) {
                if address.copied {
                    Label(L10n.t(.collectSynced), systemImage: "checkmark.icloud")
                } else if local {
                    Label(L10n.t(.collectLocal), systemImage: "key")
                    if !settings {
                        Button(L10n.t(.collectSetup)) { settings = true }.buttonStyle(.borderless)
                    }
                } else {
                    Text(L10n.t(.collectNeedCopy))
                }
            }.font(.callout).foregroundStyle(.secondary).padding(.leading, 48)
        }.disabled(busy)
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name).font(.title3).foregroundStyle(accent)
            .frame(width: 36, height: 36)
            .background(accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 9))
            .accessibilityHidden(true)
    }

    private func badge(_ key: L10nKey, active: Bool) -> some View {
        Text(L10n.t(key)).font(.caption.weight(.semibold))
            .foregroundStyle(active ? accent : Color.secondary)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background((active ? accent : Color.secondary).opacity(0.10), in: Capsule())
    }

    @ViewBuilder private func expiry(_ seconds: Int64?) -> some View {
        if let seconds, (1...253402300799).contains(seconds) {
            Text(L10n.t(.collectUntil) + " " + Date(timeIntervalSince1970: TimeInterval(seconds))
                .formatted(date: .abbreviated, time: .shortened))
        }
    }

    @ViewBuilder private var submissions: some View {
        if let stats = page.overview, filter != .all || !page.entries.isEmpty {
            Picker(L10n.t(.collectInbox), selection: Binding(get: { filter }, set: selectFilter)) {
                Text(L10n.t(.collectAllRows)).tag(CollectionPage.Filter.all)
                Text(L10n.t(.collectPending) + " " + String(stats.pending)).tag(CollectionPage.Filter.pending)
                Text(L10n.t(.collectSoon) + " " + String(stats.soon)).tag(CollectionPage.Filter.soon)
            }
            .labelsHidden().pickerStyle(.menu).disabled(busy)
            .accessibilityIdentifier("collection-filter")
        }
        if page.entries.isEmpty {
            if filter != .all {
                Text(L10n.t(.collectNoResults)).foregroundStyle(.secondary)
                Button(L10n.t(.collectAllRows)) { selectFilter(.all) }.disabled(busy)
            } else {
                empty("tray", .collectNone, .collectWaiting)
            }
        } else {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(L10n.t(.collectSearch), text: $query).textFieldStyle(.plain)
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).accessibilityLabel(L10n.t(.collectClear))
                }
            }
            .padding(8).background(Color.secondary.opacity(0.09), in: RoundedRectangle(cornerRadius: 7))
            .disabled(busy)
            if !settings && !hasCode && page.entries.contains(where: { !localIDs.contains($0.link) }) {
                Button { settings = true } label: {
                    Label(L10n.t(page.profile.syncId.isEmpty ? .collectSetup : .collectLocked),
                          systemImage: "key.fill")
                }.buttonStyle(.borderless)
            }
            let matches = page.filteredEntries(query)
            if matches.isEmpty {
                Text(L10n.t(.collectNoResults)).foregroundStyle(.secondary).padding(.vertical, 12)
            }
            ForEach(matches) { entry in
                Divider()
                submission(entry)
            }
        }
        if previous || !page.next.isEmpty {
            HStack {
                if previous { Button(L10n.t(.collectPrevious)) { navigate(false) } }
                Spacer()
                if !page.next.isEmpty { Button(L10n.t(.collectNext)) { navigate(true) } }
            }.disabled(busy)
        }
    }

    private func submission(_ entry: CollectionPage.Entry) -> some View {
        let address = page.link(for: entry)
        let saved = entry.status == "saved" || savedIDs.contains(entry.id)
        let status: L10nKey = entry.status == "done" ? .collectHandled : saved ? .collectComplete : .collectPending
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                symbol(status == .collectPending ? "tray.and.arrow.down" : "checkmark.circle")
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(verbatim: safeDisplayName(address?.title ?? entry.reference))
                            .font(.headline).lineLimit(2)
                        badge(status, active: status == .collectPending)
                    }
                    Text(verbatim: safeDisplayName(entry.reference) + "  ·  " +
                         L10n.t(.accountCollectFiles) + " " + String(entry.files) + "  ·  " +
                         ByteCountFormatter.string(fromByteCount: Int64(entry.plain), countStyle: .file))
                        .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                    expiry(entry.fileExpires).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if review?.entry.id != entry.id {
                    if localIDs.contains(entry.link) || (address?.copied == true && !page.profile.syncId.isEmpty && hasCode) {
                        Button(L10n.t(.collectReview)) { inspect(entry) }.disabled(busy)
                    } else {
                        Button(L10n.t(.collectSettings)) { settings = true }
                    }
                }
            }
            if !localIDs.contains(entry.link) && address?.copied != true {
                Text(L10n.t(.collectNeedCopy)).font(.callout).foregroundStyle(.secondary)
            }
            if let review, review.entry.id == entry.id {
                manifest(review)
            }
        }
    }

    private func manifest(_ selected: CollectionClient.Review) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.t(.collectManifest)).font(.headline)
            ForEach(selected.manifest.files.indices, id: \.self) { index in
                let file = selected.manifest.files[index]
                HStack {
                    Image(systemName: "doc").foregroundStyle(.secondary)
                    Text(verbatim: safeDisplayName(file.name)).textSelection(.enabled)
                    Spacer()
                    Text(ByteCountFormatter.string(fromByteCount: Int64(file.size), countStyle: .file))
                        .foregroundStyle(.secondary)
                }
            }
            HStack {
                Button(L10n.t(.collectCheck)) { compare(selected) }
                Spacer()
                Button(L10n.t(.collectSave)) { save(selected) }.buttonStyle(.borderedProminent)
            }.disabled(busy)
        }
        .padding(12).background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
    }
}
