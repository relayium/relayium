import SwiftUI
import UserNotifications
import RelayiumAppKit
import RelayiumKit

/// Keep existing device transfers and stored uploads alive
/// during a short system grant. Never restart a paused job or a direct link.
@MainActor
final class TransferGrace: ObservableObject {
    private var grant: UIBackgroundTaskIdentifier = .invalid
    private var timer: Task<Void, Never>?
    private var generation = 0

    func transition(background: Bool, inbox: InboxController, upload: CloudUploadModel, sending: Bool) {
        generation += 1
        end()
        guard background else {
            inbox.foreground(true)
            return
        }
        let receive = inbox.activeAccountID != nil && inbox.policy != .off && !inbox.isPaused
        guard receive || upload.isBusy || sending else {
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

    @MainActor private var wasUploading = false

    @MainActor func uploadChanged(_ state: UploadState) {
        let active = wasUploading
        wasUploading = false
        switch state {
        case .uploading: wasUploading = true
        case .interrupted(_, _, let message) where active && message != nil:
            post(L10n.t(.notifyTransferStopped))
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

import BackgroundTasks

/// A system-visible continuation of one running upload, never a scheduler for
/// restarting a paused upload, polling the inbox or creating a second session.
@available(iOS 26.0, *)
@MainActor
final class ContinuedUpload {
    static let shared = ContinuedUpload()
    private let identifier = (Bundle.main.bundleIdentifier ?? "") + ".upload.share"
    private weak var model: CloudUploadModel?
    private var registered = false
    private var requested = false
    private var task: BGContinuedProcessingTask?

    func register() {
        guard !registered else { return }
        registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { job in
            MainActor.assumeIsolated { self.accept(job) }
        }
    }

    private func accept(_ job: BGTask) {
        guard let job = job as? BGContinuedProcessingTask, task == nil, requested,
              let model, case .uploading = model.state else {
            job.setTaskCompleted(success: false)
            return
        }
        task = job
        job.expirationHandler = { [weak self, weak job] in
            Task { @MainActor in
                guard let self, let job, self.task === job else { return }
                if let model = self.model, case .uploading = model.state { model.cancel() }
                self.finish(false)
            }
        }
        changed(model.state, upload: model)
    }

    func changed(_ state: UploadState, upload: CloudUploadModel) {
        guard registered else { return }
        guard case let .uploading(sent, total) = state else {
            if case .done = state { finish(true) } else { finish(false) }
            return
        }
        if !requested {
            guard UIApplication.shared.applicationState == .active else { return }
            requested = true
            model = upload
            let request = BGContinuedProcessingTaskRequest(identifier: identifier,
                title: L10n.t(.uploadHeading), subtitle: L10n.t(.uploadActivitySending))
            request.strategy = .fail
            // A refused grant falls back to TransferGrace. Do not queue a
            // launch after the user has left, or retry on every progress tick.
            try? BGTaskScheduler.shared.submit(request)
        }
        if let task {
            task.progress.totalUnitCount = Int64(max(total, 1))
            task.progress.completedUnitCount = Int64(max(0, min(sent, total)))
        }
    }

    private func finish(_ success: Bool) {
        guard requested else { return }
        requested = false
        model = nil
        if let job = task {
            task = nil
            job.expirationHandler = nil
            job.setTaskCompleted(success: success)
        } else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
        }
    }
}
