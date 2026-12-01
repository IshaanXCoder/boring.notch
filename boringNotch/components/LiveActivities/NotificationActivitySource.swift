import Combine
import SwiftUI

/// Only the full notification value participates in equality, not view closures.
@MainActor
private struct NotificationActivity: NotchLiveActivity, Equatable {
    let notification: SystemNotification
    let content: AnyNotchLiveActivity

    var descriptor: LiveActivityDescriptor { content.descriptor }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.notification == rhs.notification
    }

    func leading(context: LiveActivityViewContext) -> some View { content.leading(context: context) }
    func trailing(context: LiveActivityViewContext) -> some View { content.trailing(context: context) }
}

/// Observes only active notifications; queueing, timers and actions stay in the manager.
@MainActor
final class NotificationActivitySource {
    typealias Content = (SystemNotification, LiveActivityDescriptor) -> AnyNotchLiveActivity

    private let notifications: AnyPublisher<SystemNotification?, Never>
    private let content: Content
    private let center: LiveActivityCenter
    private let enqueue: ReconcilingActivitySource<NotificationActivity>.Enqueue
    private var subscription: AnyCancellable?
    private var started = false
    private var activeNotification: SystemNotification?
    private lazy var reconciler = ReconcilingActivitySource<NotificationActivity>(
        center: center,
        activities: { [weak self] in
            guard let self, let notification = self.activeNotification else { return [] }
            let descriptor = LiveActivityDescriptor(
                id: LiveActivityID(namespace: "boringnotch", name: "notification.\(notification.id)"),
                priority: 100
            )
            return [NotificationActivity(notification: notification, content: self.content(notification, descriptor))]
        },
        enqueue: enqueue
    )

    init(
        center: LiveActivityCenter,
        notifications: AnyPublisher<SystemNotification?, Never>,
        content: @escaping Content,
        enqueue: @escaping @MainActor (@escaping @MainActor () -> Void) -> AnyCancellable = { action in
            let task = Task { @MainActor in
                guard !Task.isCancelled else { return }
                action()
            }
            return AnyCancellable { task.cancel() }
        }
    ) {
        self.center = center
        self.notifications = notifications
        self.content = content
        self.enqueue = enqueue
    }

    func start() {
        guard !started else { return }
        started = true
        // @Published delivers the current value synchronously on subscription.
        // Cache emitted values rather than reading its not-yet-updated storage.
        subscription = notifications.sink { [weak self] notification in
            guard let self else { return }
            self.activeNotification = notification
            self.reconciler.invalidate()
        }
        reconciler.start()
    }

    func stop() {
        started = false
        subscription?.cancel()
        subscription = nil
        activeNotification = nil
        reconciler.stop()
    }
}
