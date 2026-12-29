import SwiftUI
import RelayiumKit

@MainActor
public struct CollectionMailboxPanel: View {
    private enum Action { case load, send, verify, remove }
    private let owner, loginEmail: String
    private let changed: () -> Void
    @EnvironmentObject private var session: AccountSession
    @State private var mailbox: CollectionMailbox?
    @State private var task: Task<Void, Never>?
    @State private var editing = false
    @State private var removing = false
    @State private var email = ""
    @State private var ticket = ""
    @State private var code = ""
    @State private var error: L10nKey?

    public init(owner: String, loginEmail: String, initial: CollectionMailbox? = nil,
                changed: @escaping () -> Void = {}) {
        self.owner = owner
        self.loginEmail = loginEmail
        self.changed = changed
        _mailbox = State(initialValue: initial)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let mailbox {
                if !mailbox.email.isEmpty {
                    Text(verbatim: mailbox.email).textSelection(.enabled)
                }
                if editing {
                    editor(mailbox)
                } else if removing {
                    help(.mailboxWarning)
                    HStack {
                        Button(L10n.t(.mailboxConfirm), role: .destructive) { run(.remove) }
                        Button(L10n.t(.commonCancel)) { reset() }
                    }
                } else {
                    help(mailbox.relay ? .mailboxRelay : mailbox.email.isEmpty ? .mailboxNeeded : .mailboxVerified)
                    if !mailbox.canSend { help(.mailboxUnavailable) }
                    HStack {
                        if mailbox.canSend {
                            Button(L10n.t(mailbox.relay ? .mailboxAnother : !mailbox.email.isEmpty ? .mailboxChange :
                                loginEmail.isEmpty ? .mailboxAdd : .mailboxVerify)) {
                                email = mailbox.email.isEmpty ? loginEmail : ""
                                editing = true
                            }
                        }
                        if mailbox.bound {
                            Button(L10n.t(.mailboxRemove)) { removing = true }
                        }
                    }
                }
            } else {
                Button(L10n.t(.mailboxManage)) { run(.load) }
            }
            if task != nil { ProgressView().controlSize(.small) }
            if let error { Text(L10n.t(error)).font(.callout).foregroundStyle(.red) }
        }
        .disabled(task != nil)
        .onDisappear { task?.cancel(); task = nil; reset() }
    }

    private func help(_ key: L10nKey) -> some View {
        Text(L10n.t(key)).font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func editor(_ mailbox: CollectionMailbox) -> some View {
        help(.mailboxPurpose)
        if !mailbox.email.isEmpty { help(.mailboxWarning) }
        if ticket.isEmpty {
            TextField(L10n.t(.mailboxAddress), text: $email)
                .textFieldStyle(.roundedBorder)
                #if os(iOS)
                .keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
                #endif
            HStack {
                Button(L10n.t(.mailboxSend)) { run(.send) }
                    .disabled(address.isEmpty || address.lowercased() == mailbox.email)
                Button(L10n.t(.commonCancel)) { reset() }
            }
        } else {
            Text(verbatim: email)
            help(.mailboxSent)
            TextField(L10n.t(.mailboxCode), text: $code)
                .textFieldStyle(.roundedBorder)
                #if os(iOS)
                .keyboardType(.numberPad).textContentType(.oneTimeCode)
                #endif
            HStack {
                Button(L10n.t(.mailboxBind)) { run(.verify) }.disabled(code.utf8.count != 8)
                Button(L10n.t(.mailboxResend)) { run(.send) }
                Button(L10n.t(.commonCancel)) { reset() }
            }
        }
    }

    private var address: String { email.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func reset() {
        error = nil
        editing = false
        removing = false
        ticket = ""
        code = ""
        email = ""
    }

    private func run(_ action: Action) {
        guard task == nil, session.collectionOwner == owner, let token = session.bearerToken else { return }
        let client = CollectionClient(origin: AppEnvironment.transferBaseURL, owner: owner, bearer: token)
        error = nil
        task = Task { @MainActor in
            defer { if !Task.isCancelled { task = nil } }
            do {
                let result: CollectionMailbox
                switch action {
                case .load: result = try await client.mailbox()
                case .remove:
                    guard let mailbox else { return }
                    result = try await client.removeMailbox(email: mailbox.email)
                case .verify:
                    result = try await client.verifyMailbox(email: email, request: ticket, code: code)
                case .send:
                    email = address
                    let value = try await client.sendMailboxCode(email: email)
                    guard !Task.isCancelled, session.collectionOwner == owner, session.bearerToken == token else { return }
                    ticket = value
                    code = ""
                    return
                }
                guard !Task.isCancelled, session.collectionOwner == owner, session.bearerToken == token else { return }
                mailbox = result
                reset()
                if action != .load { changed() }
            } catch {
                guard !Task.isCancelled, session.collectionOwner == owner, session.bearerToken == token else { return }
                switch error {
                case CollectionFailure.invalid: self.error = action == .verify ? .mailboxInvalid : .mailboxFormat
                case CollectionFailure.quota: self.error = .mailboxRate
                case CollectionFailure.conflict: self.error = .mailboxConflict
                default: self.error = .mailboxFailed
                }
            }
        }
    }
}
