import SwiftUI
import CryptoKit
import QuickLook
import UserNotifications
import RelayiumKit
#if os(macOS)
import AppKit
#endif

@MainActor
public struct CollectionPanel: View {
    private let owner, bearer: String
    @State private var code = ""
    @State private var page: CollectionPage?
    @State private var review: CollectionClient.Review?
    @State private var note: L10nKey?
    @State private var task: Task<Void, Never>?
    @State private var generation = 0
    @EnvironmentObject private var session: AccountSession
    @State private var trust = false
    @State private var remembered = false
    @State private var query = ""
    @State private var files: [URL] = []
    @State private var preview: URL?
    @State private var unsynced: [CollectionClient.SaveReceipt] = []

    private var store: KeychainStoredLinkKeyStore {
        KeychainStoredLinkKeyStore(service: AppEnvironment.keychainConfiguration.service,
                                   accountPrefix: "collection-sync-v1:")
    }

    private var storageID: String {
        SHA256.hash(data: Data((AppEnvironment.transferBaseURL.absoluteString + "/" + owner).utf8))
            .prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    @State private var settings = false
    @State private var filter = CollectionPage.Filter.all
    @State private var cursors: [String] = [""]
    @State private var savedIDs: Set<String> = []
    private let copyInvitation: (String) -> Void

    public init(owner: String, bearer: String, copyInvitation: @escaping (String) -> Void) {
        self.owner = owner
        self.bearer = bearer
        self.copyInvitation = copyInvitation
    }

    @State private var showLinks = false
    @State private var localIDs = Set<String>()
    @State private var editor: CollectionFormRequest?
    @State private var invite: CollectionInvitation?
    @State private var firstPassword = ""
    @State private var confirmation: CollectionAction?
    @State private var target: CollectionPage.Address?
    @State private var pendingCode = ""
    @State private var confirmed = false
    @State private var needsRefresh = false

    private func presentEditor(_ link: CollectionPage.Address?, limits: Bool, fixed: Bool = false, protected: Bool = true) {
        guard let page, let policy = page.policy, !needsRefresh else { note = .collectRetry; return }
        note = nil
        editor = CollectionFormRequest(page: page, policy: policy, address: link, limits: limits, fixed: fixed, protected: protected)
    }

    private func share(_ id: String) {
        run { client in
            let result = try await client.invitation(linkID: id, code: code)
            try Task.checkCancellation()
            guard session.bearerToken == bearer, session.collectionOwner == owner else { return nil }
            invite = result
            return nil
        }
    }

    private func submit(_ form: CollectionFormRequest, draft: CollectionDraft, remove: Bool, expiry: Date?) {
        run { client in
            do {
                if let address = form.address {
                    if form.limits { try await client.limits(address, draft: draft) }
                    else { try await client.edit(address, draft: draft, removePassword: remove, expiry: expiry) }
                } else {
                    let result = try await client.create(draft)
                    try Task.checkCancellation()
                    guard session.bearerToken == bearer, session.collectionOwner == owner else { return nil }
                    firstPassword = draft.fixed ? "" : draft.password
                    invite = result
                }
            } catch let failure as CollectionFailure {
                try Task.checkCancellation()
                if failure == .uncertain || failure == .conflict {
                    editor = nil
                    needsRefresh = true
                }
                throw failure
            } catch {
                try Task.checkCancellation()
                editor = nil
                needsRefresh = true
                return .collectRetry
            }
            try Task.checkCancellation()
            editor = nil
            showLinks = true
            return await refreshAfterChange(client)
        }
    }

    private func change(_ link: CollectionPage.Address, _ action: CollectionAction) {
        if action == .resume { apply(link, action); return }
        target = link
        confirmation = action
    }

    private func apply(_ link: CollectionPage.Address, _ action: CollectionAction) {
        run { client in
            do { try await client.modify(link, action: action) }
            catch {
                try Task.checkCancellation()
                needsRefresh = true
                return .collectRetry
            }
            return await refreshAfterChange(client)
        }
    }

    private func refreshAfterChange(_ client: CollectionClient, success: L10nKey = .collectSettingsSaved) async -> L10nKey? {
        do {
            let next = try await client.page(filter: filter)
            try await update(next, client: client, path: [""])
            return success
        } catch CollectionFailure.localKey {
            return .collectKeyError
        } catch {
            if Task.isCancelled { return nil }
            needsRefresh = true
            return .collectFailed
        }
    }

    private func update(_ next: CollectionPage, client: CollectionClient, path: [String]) async throws {
        let ids = try? await client.localIDs(next)
        try Task.checkCancellation()
        guard session.collectionOwner == owner, session.bearerToken == bearer else { return }
        localIDs = ids ?? []
        review = nil
        query = ""
        cursors = path
        needsRefresh = false
        page = next
        if ids == nil { throw CollectionFailure.localKey }
    }

    private func sync(_ value: String, enable: Bool) {
        run { client in
            do {
                try await client.synchronize(code: value, enable: enable)
            } catch CollectionFailure.sync {
                throw CollectionFailure.sync
            } catch {
                try Task.checkCancellation()
                // The server may have enabled sync before a later key upload failed.
                code = value
                return await refreshAfterChange(client, success: .collectRetry)
            }
            try Task.checkCancellation()
            code = value
            pendingCode = ""
            confirmed = false
            if trust {
                do { try await store.save(id: storageID, keyB64url: value) }
                catch { return await refreshAfterChange(client, success: .collectKeyError) }
                try Task.checkCancellation()
                remembered = true
            }
            return await refreshAfterChange(client, success: .collectSynced)
        }
    }

    @ViewBuilder private var syncControls: some View {
        Text(L10n.t(.collectSetup)).font(.headline)
        Text(L10n.t(.collectSetupInfo)).fixedSize(horizontal: false, vertical: true)
        if page?.profile.syncId.isEmpty == true {
            if pendingCode.isEmpty {
                Button(L10n.t(.collectSetup)) { pendingCode = InboxKeyMaterial.encode(generateStoreKey()) }
            } else {
                Text(L10n.t(.collectSyncWarning)).font(.callout).fixedSize(horizontal: false, vertical: true)
                Text(verbatim: pendingCode).font(.body.monospaced()).textSelection(.enabled)
                Toggle(L10n.t(.collectSyncSaved), isOn: $confirmed)
                HStack {
                    Button(L10n.t(.commonCancel)) { pendingCode = ""; confirmed = false }
                    Button(L10n.t(.collectSyncNow)) { sync(pendingCode, enable: true) }.disabled(!confirmed)
                }
            }
        } else {
            HStack {
                SecureField(L10n.t(.collectCodeLabel), text: $code)
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: code) { _ in review = nil }
                Button(L10n.t(.collectSyncNow)) { sync(code, enable: false) }.disabled(code.utf8.count != 43)
            }
        }
    }

    private var dashboard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Button { settings.toggle() } label: {
                    Label(L10n.t(.collectRequestSettings), systemImage: "slider.horizontal.3")
                }.accessibilityIdentifier("collection-settings")
                Spacer()
                Button { load("") } label: {
                    Label(L10n.t(.collectRefresh), systemImage: "arrow.clockwise")
                }.disabled(task != nil)
            }
            if case let .ready(user, _) = session.state, user.id == owner {
                Text(verbatim: L10n.t(.collectSignedIn) + " · " + user.email)
                    .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Link(L10n.t(.collectHelp), destination: AppEnvironment.collectionWebURL)
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            if settings {
                if let mailbox = page?.mailbox, case let .ready(user, _) = session.state, user.id == owner {
                    GroupBox(L10n.t(.mailboxTitle)) {
                        CollectionMailboxPanel(owner: owner, loginEmail: user.email, initial: mailbox) { load("") }
                            .id(mailbox).disabled(task != nil)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                preferences.disabled(task != nil)
            }
            activity
            if let page {
                if page.policy?.enabled != true {
                    Text(L10n.t(.collectUnavailable)).font(.callout).foregroundStyle(.secondary)
                }
                if let policy = page.policy, policy.enabled {
                    CollectionStartControls(
                        form: CollectionFormRequest(page: page, policy: policy, address: nil, limits: false),
                        create: { presentEditor(nil, limits: false, fixed: $0, protected: $1) },
                        settings: { settings = true }
                    ).disabled(task != nil || needsRefresh)
                }
                CollectionBrowser(page: page, review: review, hasCode: code.utf8.count == 43,
                    busy: task != nil || needsRefresh, previous: cursors.count > 1, savedIDs: savedIDs,
                    localIDs: localIDs, share: share, edit: { presentEditor($0, limits: $1) }, change: change,
                    filter: filter, selectFilter: { load("", selecting: $0) },
                    links: $showLinks, query: $query, settings: $settings, inspect: { inspect($0, page: page) },
                    save: save, compare: checkFiles, navigate: { forward in
                        let path = forward ? cursors + [page.next] : Array(cursors.dropLast())
                        if let cursor = path.last { load(cursor, path: path) }
                    })
            }
        }
        .sheet(isPresented: Binding(get: { editor != nil || invite != nil }, set: { visible in
            if !visible { editor = nil; invite = nil; firstPassword = "" }
        })) {
            #if os(iOS)
            ScrollView { editorContent }
            #else
            editorContent
            #endif
        }
        .alert(L10n.t(confirmation == .close ? .collectConfirmClose :
                      confirmation == .pause ? .collectConfirmPause : .collectConfirmPIN),
               isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
               presenting: confirmation) { action in
            Button(L10n.t(.commonCancel), role: .cancel) {}
            Button(L10n.t(action == .close ? .collectClose : action == .pause ? .collectPause :
                          action == .reset ? .collectReset : .collectApply), role: .destructive) {
                if let target { apply(target, action) }
            }
        } message: { _ in Text(verbatim: safeDisplayName(target?.title ?? "")) }
    }
    @ViewBuilder private var editorContent: some View {
        if let item = invite {
            CollectionShareSheet(invite: item, copy: copyInvitation, done: {
                invite = nil
                firstPassword = ""
            }, firstPassword: firstPassword)
        } else if let form = editor {
            CollectionEditor(form: form, busy: task != nil, error: note, cancel: { editor = nil; note = nil },
                             submit: { submit(form, draft: $0, remove: $1, expiry: $2) })
        }
    }

    public var body: some View {
        dashboard
            .quickLookPreview($preview)
            .onAppear { if page == nil && task == nil { load("") } }
            .onChange(of: owner) { _ in reset(); unsynced.removeAll() }
            .onDisappear { if preview == nil && invite == nil && editor == nil { reset() } }
    }

    private var preferences: some View {
        VStack(alignment: .leading, spacing: 10) {
            syncControls
            Toggle(L10n.t(.collectWatch), isOn: Binding(
                get: { session.collectionAlerts }, set: { setAlerts($0) }))
            if session.collectionAlertsDenied { Text(L10n.t(.collectError)).font(.callout) }
            Toggle(L10n.t(.collectTrust), isOn: $trust).disabled(task != nil)
            if remembered {
                Button(L10n.t(.collectForget)) {
                    run { _ in
                        try await store.remove(id: storageID)
                        code = ""
                        trust = false
                        remembered = false
                        return nil
                    }
                }.disabled(task != nil)
            }
            if !code.isEmpty {
                Button(L10n.t(.collectLock)) { code = ""; trust = false; review = nil }
                    .disabled(task != nil)
            }
        }
    }

    @ViewBuilder private var activity: some View {
        ForEach(unsynced) { selected in
            Button(L10n.t(.collectRetryMark) + " · " + safeDisplayName(selected.reference)) {
                run { client in
                    try await client.markSaved(selected)
                    try Task.checkCancellation()
                    unsynced.removeAll { $0.id == selected.id }
                    if filter != .all { return await refreshAfterChange(client, success: .collectSaved) }
                    return .collectSaved
                }
            }.disabled(task != nil)
        }
        if !files.isEmpty {
            #if os(macOS)
            Button(L10n.t(.collectReveal)) { NSWorkspace.shared.activateFileViewerSelecting(files) }
            #endif
            ForEach(files, id: \.self) { url in
                Button { preview = url } label: {
                    Label(safeDisplayName(url.lastPathComponent), systemImage: "eye")
                }
            }
        }
        if let note { Text(L10n.t(note)).font(.callout) }
        if task != nil {
            HStack {
                ProgressView()
                Button(L10n.t(.collectCancel)) { task?.cancel() }
            }
        }
    }

    private func inspect(_ entry: CollectionPage.Entry, page: CollectionPage) {
        run { client in
            let result = try await client.review(entry, page: page, code: code)
            for file in result.manifest.files {
                guard try safePathSegments(file.name).joined(separator: "/") == file.name
                else { throw CloudError.decoding }
            }
            try Task.checkCancellation()
            if trust && result.usedSyncCode {
                try await store.save(id: storageID, keyB64url: code)
                try Task.checkCancellation()
                remembered = true
            }
            review = result
            return nil
        }
    }

    private func setAlerts(_ enabled: Bool) {
        guard enabled else { session.stopCollectionAlerts(); return }
        guard session.bearerToken == bearer else { return }
        let client = CollectionClient(origin: AppEnvironment.transferBaseURL, owner: owner, bearer: bearer)
        let center = UNUserNotificationCenter.current()
        session.startCollectionAlerts(owner: owner, version: page?.version, authorize: {
            (try? await center.requestAuthorization(options: [.alert])) == true
        }, poll: { try await client.arrivalVersion() }, notify: {
            let message = UNMutableNotificationContent()
            message.title = "Relayium"
            message.body = L10n.t(.collectNew)
            try? await center.add(UNNotificationRequest(identifier: "collection-arrival", content: message, trigger: nil))
        })
    }

    private func reset() {
        generation += 1
        task?.cancel()
        task = nil
        review = nil
        page = nil
        note = nil
        code = ""
        files = []
        preview = nil
        remembered = false
        trust = false
        query = ""
        filter = .all
        settings = false
        cursors = [""]
        savedIDs.removeAll()
        localIDs.removeAll()
        editor = nil
        invite = nil
        firstPassword = ""
        pendingCode = ""
        confirmed = false
        target = nil
        confirmation = nil
        needsRefresh = false
        showLinks = false
    }

    private func run(_ action: @escaping @MainActor (CollectionClient) async throws -> L10nKey?) {
        guard task == nil else { return }
        let current = generation
        note = nil
        task = Task {
            let keys = KeychainStoredLinkKeyStore(service: AppEnvironment.keychainConfiguration.service,
                                               accountPrefix: "collection-address-v1:")
            let client = CollectionClient(origin: AppEnvironment.transferBaseURL, owner: owner,
                                          bearer: bearer, localStore: keys)
            do {
                let message = try await action(client)
                if current == generation { note = message }
            } catch let failure as CollectionFailure {
                guard current == generation else { return }
                switch failure {
                case .localKey: note = .collectKeyError
                case .quota: note = .collectQuota
                case .conflict: note = .collectConflict
                case .invalid: note = .collectInvalid
                case .uncertain: note = .collectUncertain
                case .missingKey: note = .collectNeedCopy
                case .sync: note = .collectSyncError
                }
            } catch {
                if current == generation && !Task.isCancelled { note = .collectError }
            }
            if current == generation { task = nil }
        }
    }

    private func load(_ cursor: String, path: [String]? = nil, selecting: CollectionPage.Filter? = nil) {
        review = nil
        run { client in
            let next: CollectionPage
            let requested = selecting ?? filter
            do { next = try await client.page(cursor: cursor, filter: requested) }
            catch { return Task.isCancelled ? nil : .collectFailed }
            try Task.checkCancellation()
            if page == nil, let saved = try? await store.key(for: storageID) {
                try Task.checkCancellation()
                if code.isEmpty { code = saved }
                remembered = true
            }
            try Task.checkCancellation()
            filter = requested
            if page == nil { showLinks = next.entries.isEmpty && !next.links.isEmpty }
            try await update(next, client: client, path: path ?? [""])
            return nil
        }
    }

    private func checkFiles(_ selected: CollectionClient.Review) {
        #if os(macOS)
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        guard picker.runModal() == .OK, let directory = picker.url else { return }
        #else
        guard let parent = try? ReceiveDestination.directory() else { note = .collectError; return }
        let directory = parent.appendingPathComponent("relayium-" + selected.entry.fileId)
        #endif
        run { client in
            let matches = try await Self.compare(selected, client: client, directory: directory)
            return matches ? .collectMatch : .collectMismatch
        }
    }

    nonisolated private static func compare(_ selected: CollectionClient.Review, client: CollectionClient,
                                            directory: URL) async throws -> Bool {
        let check = try CollectionCheck(files: selected.manifest.files.map { WritableFile(name: $0.name, size: $0.size) })
        try await client.download(selected) { try check.consume($0) }
        return try check.matches(directory: directory)
    }

    private func save(_ selected: CollectionClient.Review) {
        #if os(macOS)
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.canCreateDirectories = true
        guard picker.runModal() == .OK, let parent = picker.url else { return }
        #else
        guard let parent = try? ReceiveDestination.directory() else { note = .collectError; return }
        #endif
        run { client in
            let written = try await Self.write(selected, client: client, parent: parent)
            try Task.checkCancellation()
            files = written
            savedIDs.insert(selected.entry.id)
            if !Task.isCancelled { review = nil }
            let receipt = selected.receipt
            if !unsynced.contains(where: { $0.id == receipt.id }) { unsynced.append(receipt) }
            do {
                try await client.markSaved(receipt)
                try Task.checkCancellation()
                unsynced.removeAll { $0.id == receipt.id }
                if filter != .all { return await refreshAfterChange(client, success: .collectSaved) }
                return .collectSaved
            } catch { return .collectNotSynced }
        }
    }

    nonisolated private static func write(_ selected: CollectionClient.Review, client: CollectionClient,
                                          parent: URL) async throws -> [URL] {
        let files = selected.manifest.files.map { WritableFile(name: $0.name, size: $0.size) }
        guard InboxSpace.hasRoom(at: parent, for: Int64(selected.entry.plain), freeBytes: InboxSpace.freeBytes)
        else { throw DownloadDestinationError.systemError(ENOSPC) }
        let dir = try destinationDirectory(parent: parent, id: selected.entry.fileId)
        let writer = try openWriterInOwnedContainer(dir, files: files)
        do {
            try await client.download(selected) { try writer.write($0) }
            try Task.checkCancellation()
            return try writer.finish()
        } catch {
            writer.discard()
            throw error
        }
    }
}

struct CollectionStartControls: View {
    let form: CollectionFormRequest
    let create: (_ fixed: Bool, _ protected: Bool) -> Void
    let settings: () -> Void

    private func card<Actions: View>(_ name: L10nKey, icon: String, tint: Color,
                                    detail: L10nKey, email: String? = nil,
                                    @ViewBuilder actions: () -> Actions) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: icon)
                    .font(.title3.weight(.medium)).foregroundStyle(tint)
                    .frame(width: 38, height: 38)
                    .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text(L10n.t(name)).font(.headline).accessibilityAddTraits(.isHeader)
                    Text(L10n.t(detail)).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let email { Text(verbatim: email).textSelection(.enabled) }
                }
            }
            actions().controlSize(.large)
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.045), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.secondary.opacity(0.2)))
    }

    var body: some View {
        if !form.hasFixed {
            let missing = form.page.mailbox?.email.isEmpty != false
            card(.collectFixed, icon: "link", tint: .indigo,
                 detail: form.canCreateFixed ? .collectEmailDisclosure : missing ? .mailboxNeeded : .collectServerUpdate,
                 email: missing ? nil : form.page.mailbox?.email) {
                if form.canCreateFixed {
                    Button(L10n.t(.collectActivate)) { create(true, true) }.buttonStyle(.borderedProminent)
                } else if missing { Button(L10n.t(.mailboxManage), action: settings) }
            }
        }
        card(.collectTemp, icon: "clock", tint: .teal,
             detail: form.canCreateTemporary ? .collectTempInfo : .collectTempFull) {
            if form.canCreateTemporary {
                ViewThatFits(in: .horizontal) {
                    HStack { createButtons }
                    VStack(alignment: .leading) { createButtons }
                }
            }
        }
    }

    @ViewBuilder private var createButtons: some View {
        Button { create(false, true) } label: {
            Label(L10n.t(.collectProtectedLink), systemImage: "lock")
        }.buttonStyle(.borderedProminent).accessibilityIdentifier("collection-create")
        Button { create(false, false) } label: {
            Label(L10n.t(.collectOpenLink), systemImage: "link")
        }.buttonStyle(.bordered)
    }
}
