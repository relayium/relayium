import SwiftUI
import UserNotifications
import RelayiumAppKit
import RelayiumKit

/// Keep only the existing account-scoped receiver and stored upload alive
/// during a short system grant. Never restart a paused job or a direct link.
@MainActor
final class TransferGrace: ObservableObject {
    private var grant: UIBackgroundTaskIdentifier = .invalid
    private var timer: Task<Void, Never>?
    private var generation = 0

    func transition(background: Bool, inbox: InboxController, upload: CloudUploadModel) {
        generation += 1
        end()
        guard background else {
            inbox.foreground(true)
            return
        }
        let receive = inbox.activeAccountID != nil && inbox.policy != .off && !inbox.isPaused
        guard receive || upload.isBusy else {
            inbox.foreground(false)
            return
        }
        let token = generation
        grant = UIApplication.shared.beginBackgroundTask(withName: "com.relayium.finish-transfer") { [weak self] in
            Task { @MainActor in self?.expire(token, inbox) }
        }
        guard grant != .invalid else {
            inbox.foreground(false)
            return
        }
        if receive {
            _ = inbox.checkNow()
        } else {
            inbox.foreground(false)
        }
        timer = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 20_000_000_000) }
            catch { return }
            self?.expire(token, inbox)
        }
    }

    private func expire(_ token: Int, _ inbox: InboxController) {
        guard generation == token, grant != .invalid else { return }
        inbox.foreground(false)
        end()
    }

    private func end() {
        timer?.cancel()
        timer = nil
        let old = grant
        grant = .invalid
        if old != .invalid { UIApplication.shared.endBackgroundTask(old) }
    }
}

/// Reuse the receiver's replay suppression and content-free vocabulary.
final class TransferAlerts: InboxNotifying {
    static let shared = TransferAlerts()

    func deliver(_ notification: InboxNotification) {
        switch notification {
        case .saved: post(L10n.t(.inboxNotifyTitleSaved))
        case .savedMessage: post(L10n.t(.inboxSavedMessage))
        case .attention, .failed: post(L10n.t(.inboxNotifyTitleAttention))
        }
    }

    func uploadChanged(_ state: UploadState) {
        switch state {
        case .done: post(L10n.t(.notifyUploadReady))
        case .failed: post(L10n.t(.notifyTransferStopped))
        default: break
        }
    }

    private func post(_ title: String) {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .authorized else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            center.add(UNNotificationRequest(identifier: UUID().uuidString,
                                              content: content, trigger: nil))
        }
    }
}

struct TransferAlertSettings: View {
    @Environment(\.openURL) private var openURL
    var body: some View {
        Button(L10n.t(.inboxNotificationsHeading)) {
            Task {
                let center = UNUserNotificationCenter.current()
                let settings = await center.notificationSettings()
                if settings.authorizationStatus == .notDetermined {
                    _ = try? await center.requestAuthorization(options: [.alert])
                } else if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                    openURL(url)
                }
            }
        }
        .accessibilityIdentifier("inbox-transfer-alerts")
    }
}
