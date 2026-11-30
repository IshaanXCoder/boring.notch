import Combine
import SwiftUI
import XCTest
@testable import boringNotch

@MainActor
private final class ActiveNotificationModel {
    @Published var activeNotification: SystemNotification?
    var subscriptions = 0
    var cancellations = 0

    var publisher: AnyPublisher<SystemNotification?, Never> {
        $activeNotification.handleEvents(
            receiveSubscription: { [weak self] _ in self?.subscriptions += 1 },
            receiveCancel: { [weak self] in self?.cancellations += 1 }
        ).eraseToAnyPublisher()
    }
}

@MainActor
private final class NotificationReads {
    var work: [@MainActor () -> Void] = []
    var cancellations = 0

    func enqueue(_ action: @escaping @MainActor () -> Void) -> AnyCancellable {
        work.append(action)
        return AnyCancellable { [weak self] in self?.cancellations += 1 }
    }

    func flush() {
        let pending = work
        work.removeAll()
        pending.forEach { $0() }
    }
}

@MainActor
final class NotificationActivitySourceTests: XCTestCase {
    private func notification(_ id: String = "first", appName: String? = "App",
                              bundleID: String? = "test.app", title: String? = "Title",
                              subtitle: String? = "Subtitle", body: String? = "Body",
                              receivedAt: Date = Date(timeIntervalSince1970: 1)) -> SystemNotification {
        SystemNotification(id: id, appName: appName, bundleID: bundleID, title: title,
                           subtitle: subtitle, body: body, receivedAt: receivedAt)
    }

    private func id(_ name: String) -> LiveActivityID {
        LiveActivityID(namespace: "boringnotch", name: "notification.\(name)")
    }

    private func source(_ model: ActiveNotificationModel, center: LiveActivityCenter,
                        reads: NotificationReads,
                        rendered: @escaping (SystemNotification) -> Void = { _ in }) -> NotificationActivitySource {
        NotificationActivitySource(center: center, notifications: model.publisher, content: { notification, descriptor in
            AnyNotchLiveActivity(descriptor: descriptor, leading: { _ in
                rendered(notification)
                return Text(notification.appName ?? "Notification")
            }, trailing: { _ in EmptyView() })
        }, enqueue: reads.enqueue)
    }

    func testInitialReplacementAndDismissalPreserveDescriptorDefaults() throws {
        let model = ActiveNotificationModel()
        model.activeNotification = notification()
        let center = LiveActivityCenter()
        let reads = NotificationReads()
        let source = source(model, center: center, reads: reads)
        source.start()
        defer { source.stop() }
        XCTAssertEqual(center.service.registeredIDs, [id("first")])
        XCTAssertEqual(center.activity(for: id("first"))?.descriptor,
                       LiveActivityDescriptor(id: id("first"), priority: 100))
        model.activeNotification = notification("replacement")
        XCTAssertEqual(center.service.registeredIDs, [id("first")], "Updates are deferred")
        reads.flush()
        XCTAssertEqual(center.service.registeredIDs, [id("replacement")])
        model.activeNotification = nil
        reads.flush()
        XCTAssertTrue(center.service.registeredIDs.isEmpty)
    }

    func testSameIDFullPayloadUpdatesContentWithoutReactivation() throws {
        let model = ActiveNotificationModel()
        let original = notification()
        model.activeNotification = original
        let center = LiveActivityCenter()
        let reads = NotificationReads()
        var rendered: [SystemNotification] = []
        let source = source(model, center: center, reads: reads) { rendered.append($0) }
        source.start()
        let otherID = LiveActivityID(namespace: "test", name: "other")
        let other = try center.register(AnyNotchLiveActivity(
            descriptor: LiveActivityDescriptor(id: otherID),
            leading: { _ in EmptyView() }, trailing: { _ in EmptyView() }
        ))
        defer { source.stop(); other.unregister() }
        let context = LiveActivityContext(displayID: "display")
        XCTAssertTrue(center.service.select(otherID, in: context))
        let before = center.service.snapshot(in: context)
        var revision = center.service.revision
        model.activeNotification = original
        reads.flush()
        XCTAssertEqual(center.service.revision, revision, "Equal values must not churn")
        // Every field matters, even fields not currently rendered by collapsed UI.
        let updates = [
            notification(appName: nil), notification(bundleID: "test.changed"),
            notification(title: "Changed"), notification(subtitle: nil),
            notification(body: "Changed"), notification(receivedAt: Date(timeIntervalSince1970: 2))
        ]
        for updated in updates {
            // Return to the baseline so each assertion isolates exactly one field.
            model.activeNotification = original
            reads.flush()
            revision = center.service.revision
            model.activeNotification = updated
            reads.flush()
            revision += 1
            XCTAssertEqual(center.service.revision, revision)
            XCTAssertEqual(center.service.snapshot(in: context), before, "No reactivation or reordering")
            let registered = try XCTUnwrap(center.activity(for: id("first")))
            _ = registered.leading(context: LiveActivityViewContext(displayID: nil, height: 30, maximumSideWidth: 100))
            XCTAssertEqual(rendered.last, updated, "Registered SwiftUI content captures the full new value")
            model.activeNotification = updated
            reads.flush()
            XCTAssertEqual(center.service.revision, revision)
        }
    }

    func testIdempotentStartStopRestartAndSubscriptionCleanup() {
        let model = ActiveNotificationModel()
        let center = LiveActivityCenter()
        let reads = NotificationReads()
        let source = source(model, center: center, reads: reads)
        source.start()
        source.start()
        XCTAssertEqual(model.subscriptions, 1)
        XCTAssertTrue(center.service.registeredIDs.isEmpty)
        model.activeNotification = notification()
        model.activeNotification = notification("settled")
        XCTAssertEqual(reads.work.count, 1, "Bursts coalesce")
        source.stop()
        source.stop()
        XCTAssertEqual(model.cancellations, 1)
        XCTAssertEqual(reads.cancellations, 1)
        model.activeNotification = notification("stopped")
        XCTAssertEqual(reads.work.count, 1, "Stopped source no longer observes the publisher")
        source.start()
        XCTAssertEqual(model.subscriptions, 2)
        XCTAssertEqual(center.service.registeredIDs, [id("stopped")], "Restart reads current published value")
        model.activeNotification = notification("restarted")
        reads.flush() // Includes cancelled work from the previous generation.
        XCTAssertEqual(center.service.registeredIDs, [id("restarted")])
        source.stop()
        XCTAssertEqual(model.cancellations, 2)
        XCTAssertTrue(center.service.registeredIDs.isEmpty)
    }

    func testReleasingStartedSourceCancelsSubscriptionAndReleasesRegistrations() async {
        let model = ActiveNotificationModel()
        model.activeNotification = notification()
        let center = LiveActivityCenter()
        let reads = NotificationReads()
        var owner: NotificationActivitySource? = source(model, center: center, reads: reads)
        let releasedSource = { [weak source = owner] in source }
        owner?.start()
        model.activeNotification = notification("pending")
        owner = nil
        XCTAssertNil(releasedSource(), "Neither subscriptions nor deferred reconciliation retain the source")
        XCTAssertEqual(model.cancellations, 1)
        reads.flush()
        // Registration tokens perform their defensive deinit cleanup on the main actor.
        for _ in 0..<10 where !center.service.registeredIDs.isEmpty { await Task.yield() }
        XCTAssertTrue(center.service.registeredIDs.isEmpty)
    }
}
