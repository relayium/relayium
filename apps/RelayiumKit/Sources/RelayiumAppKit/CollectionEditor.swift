import SwiftUI
import RelayiumKit
import CoreImage.CIFilterBuiltins

struct CollectionFormRequest: Identifiable {
    let id = UUID()
    let page: CollectionPage
    let policy: CollectionPage.Policy
    let address: CollectionPage.Address?
    let limits: Bool
    var fixed = false
    var protected = true

    var heading: L10nKey { limits ? .collectLimits : address == nil ? .collectNewLink : .collectEdit }
    var hasFixed: Bool {
        page.links.contains { $0.personal == true && ($0.state == "open" || $0.state == "paused") }
    }
    var canCreateFixed: Bool {
        page.fixedCodeAvailable == true && page.mailbox?.email.isEmpty == false && !hasFixed
    }
    var canCreateTemporary: Bool {
        let now = Date()
        return page.links.filter {
            $0.fixed == false && $0.state != "closed" && CollectionPage.addressState($0, now: now) != .collectExpired
        }.count < policy.links
    }
}

struct CollectionEditor: View {
    let form: CollectionFormRequest
    let busy: Bool
    let error: L10nKey?
    let cancel: () -> Void
    let submit: (CollectionDraft, Bool, Date?) -> Void
    @State private var draft: CollectionDraft
    @State private var requirePassword: Bool
    private var removePassword: Bool { form.address?.protected == true && !draft.fixed && !requirePassword }
    @State private var expiration: Date
    @State private var amount: String
    @State private var fields: [String]
    @FocusState private var editingTitle: Bool

    init(form: CollectionFormRequest, busy: Bool, error: L10nKey?, cancel: @escaping () -> Void,
         submit: @escaping (CollectionDraft, Bool, Date?) -> Void) {
        self.form = form
        self.busy = busy
        self.error = error
        self.cancel = cancel
        self.submit = submit
        var value = CollectionDraft(policy: form.policy, address: form.address)
        if form.address == nil && form.fixed {
            value.fixed = true
            value.title = L10n.t(.collectFixed)
            value.password = CollectionDraft.generateCode()
        }
        value.aliasFor = form.page.mailbox?.email
        _draft = State(initialValue: value)
        _requirePassword = State(initialValue: (form.address?.protected ?? form.protected) && !value.fixed)
        _expiration = State(initialValue: Date(timeIntervalSince1970: Double(form.address?.expires ?? 0)))
        _amount = State(initialValue: (Decimal(value.bytes) / 1_000_000).description)
        _fields = State(initialValue: [String(value.files), String(value.submissions), String(value.hours)])
    }

    private var allowed: Bool {
        if form.address != nil { return true }
        return form.policy.enabled && (draft.fixed ? form.canCreateFixed : form.canCreateTemporary)
    }

    private var validDraft: CollectionDraft? {
        var value = draft
        if value.fixed {
            if form.address == nil || !value.password.isEmpty {
                guard CollectionDraft.validCode(value.password) else { return nil }
            }
        } else if !requirePassword {
            value.password = ""
        } else if form.address?.protected != true && value.password.isEmpty { return nil }
        if !draft.fixed && (form.address == nil || form.limits) {
            guard let files = Int(fields[0]), let submissions = Int(fields[1]), let hours = Int(fields[2]),
                  let size = Self.bytes(amount), size > 0 else { return nil }
            value.files = files
            value.submissions = submissions
            value.hours = hours
            value.bytes = size
        }
        if form.address != nil && !form.limits {
            guard !value.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  value.title.unicodeScalars.count <= 80, value.description.unicodeScalars.count <= 500,
                  value.password.isEmpty || (6...72).contains(value.password.utf8.count) else { return nil }
        } else if !value.valid(form.policy) { return nil }
        return allowed ? value : nil
    }

    static func bytes(_ text: String) -> Int? {
        let parts = text.replacingOccurrences(of: ",", with: ".").split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 1 || parts.count == 2, !parts[0].isEmpty, parts[0].count <= 7,
              parts.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let whole = Int(parts[0]) else { return nil }
        let fraction = parts.count == 2 ? String(parts[1]) : ""
        guard fraction.count <= 6 else { return nil }
        return whole * 1_000_000 + (Int(fraction.padding(toLength: 6, withPad: "0", startingAt: 0)) ?? 0)
    }

    private func number(_ label: L10nKey, _ value: Binding<String>, max: String) -> some View {
        HStack {
            Text(L10n.t(label))
            Spacer()
            TextField(L10n.t(label), text: value).labelsHidden().multilineTextAlignment(.trailing).frame(width: 92)
            Text(verbatim: "/ " + max).monospacedDigit().foregroundStyle(.secondary)
                .frame(minWidth: 66, alignment: .leading)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(L10n.t(form.heading), systemImage: form.address == nil ? "folder.badge.plus" : "slider.horizontal.3")
                .font(.title2.weight(.semibold))
            if form.address == nil {
                Text(L10n.t(draft.fixed ? .collectEmailDisclosure : .collectTempInfo))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if !form.limits {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 12) {
                    GridRow {
                        Text(L10n.t(.collectName))
                        TextField(L10n.t(.collectNameHint), text: $draft.title).focused($editingTitle)
                            .accessibilityIdentifier("collection-title")
                    }
                    GridRow {
                        Text(L10n.t(.collectDescription))
                        TextField(L10n.t(.collectOptional), text: $draft.description, axis: .vertical).lineLimit(2...4)
                    }
                    if !draft.fixed {
                        GridRow {
                            Text(L10n.t(.collectPassword))
                            Toggle(L10n.t(.collectRequire), isOn: $requirePassword)
                                .onChange(of: requirePassword) { _ in draft.password = "" }
                        }
                        if requirePassword {
                            GridRow {
                                Color.clear.frame(width: 1, height: 1)
                                SecureField(L10n.t(form.address?.protected == true ? .collectPasswordKeep : .collectPasswordHint),
                                            text: $draft.password)
                            }
                        } else {
                            GridRow {
                                Color.clear.frame(width: 1, height: 1)
                                Text(L10n.t(.collectUnprotected)).font(.callout).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            if draft.fixed {
                if form.address == nil || form.address?.personal == true {
                    if let email = draft.aliasFor {
                        Label(email, systemImage: "envelope").textSelection(.enabled).foregroundStyle(.secondary)
                    }
                    Text(L10n.t(.collectSixDigits)).font(.headline)
                    HStack {
                        TextField(L10n.t(form.address == nil ? .collectSixDigits : .collectPasswordKeep), text: $draft.password)
                            .font(.body.monospacedDigit())
                            #if os(iOS)
                            .keyboardType(.numberPad)
                            #endif
                            .privacySensitive().accessibilityIdentifier("collection-code")
                        Button(L10n.t(.collectGenerate)) {
                            draft.password = CollectionDraft.generateCode(excluding: draft.password)
                        }
                    }
                    if form.address != nil {
                        Text(L10n.t(.collectReplaceWarning)).font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    Text(L10n.t(.collectPinInfo)).foregroundStyle(.secondary)
                }
            } else if form.address == nil || form.limits {
                VStack(spacing: 8) {
                    if !form.limits { number(.collectHours, $fields[2], max: String(form.policy.hours)) }
                    number(.collectPerUpload, $fields[0], max: String(form.policy.files))
                    number(.collectCount, $fields[1], max: String(form.policy.submissions))
                    number(.collectSize, $amount, max: (Decimal(form.policy.bytes) / 1_000_000).description)
                }
                .padding(12).background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
            } else if let created = form.address?.created {
                let end = Date(timeIntervalSince1970: Double(created) + Double(form.policy.hours) * 3600)
                let now = Date()
                if end > now {
                    DatePicker(L10n.t(.collectUntil), selection: $expiration, in: now...end)
                }
            }
            Text(L10n.t(form.address == nil ? .collectKeyInfo : .collectChangeWarning))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let error {
                Text(L10n.t(error)).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            } else if allowed && !draft.title.isEmpty && validDraft == nil {
                Text(L10n.t(.collectInvalid)).font(.callout).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button(L10n.t(.commonCancel), action: cancel).keyboardShortcut(.cancelAction)
                Button(L10n.t(form.address == nil ? .collectCreate : .collectApply)) {
                    guard let value = validDraft else { return }
                    let changed = Int64(expiration.timeIntervalSince1970) != form.address?.expires
                    submit(value, removePassword, changed && !draft.fixed ? expiration : nil)
                }
                .keyboardShortcut(.defaultAction).disabled(validDraft == nil)
                .accessibilityIdentifier("collection-submit")
            }
        }
        .textFieldStyle(.roundedBorder).padding(20)
        #if os(macOS)
        .frame(width: 492)
        #endif
        .disabled(busy).interactiveDismissDisabled(busy)
        .onAppear { editingTitle = !form.limits && !draft.fixed }
    }
}

struct CollectionShareSheet: View {
    let invite: CollectionInvitation
    let copy: (String) -> Void
    let done: () -> Void
    var firstPassword = ""
    @State private var intro = L10n.t(.collectInviteIntro)
    @State private var include = false
    @State private var entered = ""
    @State private var showPIN = false
    @State private var copied: L10nKey?

    private var address: String { invite.url }
    private var secret: String { invite.pin ?? (firstPassword.isEmpty ? entered : firstPassword) }
    private var message: String? {
        Self.invitation(intro, address: address, pin: invite.pin != nil && !invite.personal, protected: invite.protected,
                        include: include, secret: secret)
    }

    static func invitation(_ intro: String, address: String, pin: Bool, protected: Bool,
                           include: Bool, secret: String) -> String? {
        let text = intro.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !address.isEmpty else { return nil }
        var parts = [text, address]
        if pin || protected {
            if include {
                guard pin ? (secret.utf8.count == 6 && secret.utf8.allSatisfy { (48...57).contains($0) })
                    : (6...72).contains(secret.utf8.count) else { return nil }
                parts.append(L10n.t(pin ? .collectPin : .collectPassword) + " " + secret)
            } else {
                parts.append(L10n.t(pin ? .collectSendPIN : .collectSendPassword))
            }
        }
        return parts.joined(separator: "\n")
    }

    private var qr: CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(address.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        return CIContext().createCGImage(output, from: output.extent)
    }

    private var linkControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            if invite.personal {
                Text(L10n.t(.collectEmailDisclosure)).font(.callout).foregroundStyle(.secondary)
            }
            Text(verbatim: address).font(.callout.monospaced()).textSelection(.enabled).privacySensitive()
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(L10n.t(copied == .accountCopyLink ? .commonCopied : .accountCopyLink)) {
                    copy(address)
                    copied = .accountCopyLink
                }
                ShareLink(item: address) { Label(L10n.t(.commonShare), systemImage: "square.and.arrow.up") }
            }
            if let pin = invite.pin {
                HStack {
                    Text(verbatim: showPIN ? pin : "••••••").font(.headline.monospacedDigit())
                    Button(L10n.t(showPIN ? .collectHidePIN : .collectShowPIN)) { showPIN.toggle() }
                    Button(L10n.t(copied == .collectPin ? .commonCopied : .commonCopy)) {
                        copy(pin)
                        copied = .collectPin
                    }
                }
                if invite.personal {
                    Button(L10n.t(copied == .collectCopyBoth ? .commonCopied : .collectCopyBoth)) {
                        copy(address + "\n" + L10n.t(.collectPassword) + " " + pin)
                        copied = .collectCopyBoth
                    }
                }
            }
        }
    }

    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var widthClass
    #endif

    var body: some View {
        #if os(iOS)
        let layout = widthClass == .compact ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 18))
        #else
        let layout = AnyLayout(HStackLayout(spacing: 18))
        #endif
        VStack(alignment: .leading, spacing: 14) {
            Text(verbatim: safeDisplayName(invite.title)).font(.title2.weight(.semibold)).lineLimit(2)
            layout {
                if let qr {
                    Image(decorative: qr, scale: 1).interpolation(.none).resizable().frame(width: 144, height: 144)
                        .padding(14).background(.white, in: RoundedRectangle(cornerRadius: 12))
                        .accessibilityLabel(L10n.t(.collectQr))
                }
                linkControls.frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack {
                Text(L10n.t(.collectInviteLabel)).font(.headline)
                Spacer()
                Button(L10n.t(.collectInviteReset)) {
                    intro = L10n.t(.collectInviteIntro)
                    include = false
                    entered = ""
                    copied = nil
                }.buttonStyle(.borderless)
            }
            TextField(L10n.t(.collectInviteLabel), text: $intro, axis: .vertical)
                .lineLimit(2...4).textFieldStyle(.roundedBorder)
            if invite.protected {
                Toggle(L10n.t(invite.pin == nil || invite.personal ? .collectIncludePassword : .collectIncludePIN), isOn: $include)
                    .onChange(of: include) { _ in entered = ""; copied = nil }
                if include && invite.pin == nil && firstPassword.isEmpty {
                    SecureField(L10n.t(.collectAskPassword), text: $entered).textFieldStyle(.roundedBorder)
                }
                Text(L10n.t(include ? .collectInviteRisk : .collectSeparate))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let message {
                Text(verbatim: message).font(.callout).textSelection(.enabled)
                    .lineLimit(6).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10).background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
            }
            HStack {
                Button(L10n.t(copied == .collectInviteCopy ? .commonCopied : .collectInviteCopy)) {
                    if let message { copy(message); copied = .collectInviteCopy }
                }.buttonStyle(.borderedProminent).disabled(message == nil)
                if let message {
                    ShareLink(item: message) { Label(L10n.t(.collectInviteShare), systemImage: "square.and.arrow.up") }
                }
                Spacer()
                Button(L10n.t(.commonDone), action: done).keyboardShortcut(.defaultAction)
            }
        }.padding(20)
            #if os(macOS)
            .frame(width: 540)
            #endif
            .onChange(of: message) { _ in copied = nil }
    }
}
