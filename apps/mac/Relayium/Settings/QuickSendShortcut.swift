import Carbon.HIToolbox
import SwiftUI
import RelayiumAppKit

/// Register only the chosen chord. No global event tap, clipboard read or automatic send.
@MainActor
final class QuickSendShortcut: ObservableObject {
    static let modifiers = [("⌥⌘", UInt32(optionKey | cmdKey)),
                            ("⌃⌥", UInt32(controlKey | optionKey)),
                            ("⇧⌥⌘", UInt32(shiftKey | optionKey | cmdKey)),
                            ("⌃⇧⌘", UInt32(controlKey | shiftKey | cmdKey))]
    static let keys: [(String, Int)] = [
        ("S", kVK_ANSI_S), ("D", kVK_ANSI_D), ("T", kVK_ANSI_T), ("R", kVK_ANSI_R),
        ("1", kVK_ANSI_1), ("2", kVK_ANSI_2), ("3", kVK_ANSI_3), ("4", kVK_ANSI_4),
        ("F5", kVK_F5), ("F6", kVK_F6), ("F7", kVK_F7), ("F8", kVK_F8),
        ("F9", kVK_F9), ("F10", kVK_F10), ("F11", kVK_F11), ("F12", kVK_F12)
    ]
    @Published private(set) var combination = -1
    @Published private(set) var key = 0
    @Published private(set) var conflict = false
    private var registration: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var generation: UInt32 = 0
    private var action: (() -> Void)?
    private let signature: OSType = 0x524c5951
    private let settings = "Inbox.QuickSendShortcut.v1"

    func connect(_ callback: @escaping () -> Void) {
        action = callback
        if handler == nil {
            var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, data in
                guard let event, let data else { return OSStatus(eventNotHandledErr) }
                var value = EventHotKeyID()
                let result = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &value)
                guard result == noErr else { return OSStatus(eventNotHandledErr) }
                let shortcut = Unmanaged<QuickSendShortcut>.fromOpaque(data).takeUnretainedValue()
                return MainActor.assumeIsolated {
                    guard value.signature == shortcut.signature, value.id == shortcut.generation,
                          shortcut.registration != nil else { return OSStatus(eventNotHandledErr) }
                    shortcut.action?()
                    return noErr
                }
            }, 1, &event, Unmanaged.passUnretained(self).toOpaque(), &handler)
            guard status == noErr else { conflict = true; return }
        }
        guard let saved = UserDefaults.standard.array(forKey: settings) as? [Int], saved.count == 2,
              Self.modifiers.indices.contains(saved[0]), Self.keys.indices.contains(saved[1]) else { return }
        if registration == nil {
            combination = saved[0]
            key = saved[1]
        }
        select(saved[0], saved[1])
    }

    func select(_ modifiers: Int, _ keyIndex: Int) {
        guard (modifiers == -1 || Self.modifiers.indices.contains(modifiers)),
              Self.keys.indices.contains(keyIndex) else { return }
        if registration != nil && combination == modifiers && key == keyIndex {
            conflict = false
            return
        }
        // Acquire a replacement before releasing a working chord. A transient
        // conflict at launch must not erase the saved preference either.
        var replacement: EventHotKeyRef?
        if modifiers >= 0 {
            let id = EventHotKeyID(signature: signature, id: generation &+ 1)
            guard handler != nil,
                  RegisterEventHotKey(UInt32(Self.keys[keyIndex].1), Self.modifiers[modifiers].1, id,
                                      GetApplicationEventTarget(), 0, &replacement) == noErr,
                  replacement != nil else {
                conflict = true
                return
            }
        }
        if let registration, UnregisterEventHotKey(registration) != noErr {
            if let replacement { UnregisterEventHotKey(replacement) }
            conflict = true
            return
        }
        registration = replacement
        generation &+= 1
        combination = modifiers
        key = keyIndex
        conflict = false
        if modifiers < 0 {
            UserDefaults.standard.removeObject(forKey: settings)
            return
        }
        UserDefaults.standard.set([modifiers, keyIndex], forKey: settings)
    }

    deinit {
        if let registration { UnregisterEventHotKey(registration) }
        if let handler { RemoveEventHandler(handler) }
    }
}

struct QuickShortcutSettings: View {
    @EnvironmentObject private var shortcut: QuickSendShortcut
    var body: some View {
        HStack {
            Picker(L10n.t(.inboxShortcutModifiers), selection: Binding(
                get: { shortcut.combination }, set: { shortcut.select($0, shortcut.key) })) {
                Text(L10n.t(.inboxShortcutOff)).tag(-1)
                ForEach(QuickSendShortcut.modifiers.indices, id: \.self) { i in
                    Text(verbatim: QuickSendShortcut.modifiers[i].0).tag(i)
                }
            }
            Picker(L10n.t(.inboxShortcutKey), selection: Binding(
                get: { shortcut.key }, set: { shortcut.select(shortcut.combination, $0) })) {
                ForEach(QuickSendShortcut.keys.indices, id: \.self) { i in
                    Text(verbatim: QuickSendShortcut.keys[i].0).tag(i)
                }
            }
        }
        if shortcut.conflict {
            Text(L10n.t(.inboxShortcutConflict)).foregroundStyle(.red)
        }
    }
}
