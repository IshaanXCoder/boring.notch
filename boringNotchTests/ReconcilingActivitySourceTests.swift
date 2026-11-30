// Copyright (c) 2026 Harsh Vardhan Goswami (@theboringhumane).
// Attribution applies to the extension platform contributions.

import Combine
import SwiftUI
import XCTest
@testable import boringNotch

@MainActor
private final class DeferredActivityReads {
    final class Work {
        let action: @MainActor () -> Void
        var cancelled = false

        init(_ action: @escaping @MainActor () -> Void) { self.action = action }
    }

    private(set) var work: [Work] = []

    func enqueue(_ action: @escaping @MainActor () -> Void) -> AnyCancellable {
        let item = Work(action)
        work.append(item)
        return AnyCancellable { item.cancelled = true }
    }

    // Intentionally ignores cancellation to exercise generation protection.
    func deliver(_ index: Int) { work[index].action() }
}

@MainActor
private struct ReconciledTestActivity: NotchLiveActivity, Equatable {
    var descriptor: LiveActivityDescriptor
    var payload: String
    var rendered: (String) -> Void = { _ in }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.descriptor == rhs.descriptor && lhs.payload == rhs.payload
    }

    func leading(context: LiveActivityViewContext) -> some View {
        rendered(payload)
        return Text(payload)
    }

    func trailing(context: LiveActivityViewContext) -> some View { EmptyView() }
}

@MainActor
private final class DesiredActivityModel: ObservableObject {
    @Published var payload = "initial"
}

@MainActor
final class ReconcilingActivitySourceTests: XCTestCase {
    private func activity(_ name: String, payload: String = "initial") -> ReconciledTestActivity {
        ReconciledTestActivity(
            descriptor: LiveActivityDescriptor(id: LiveActivityID(namespace: "test.reconcile", name: name)),
            payload: payload
        )
    }

    func testInitialReadIsSynchronousAndStartIsIdempotent() {
        let center = LiveActivityCenter()
        let deferred = DeferredActivityReads()
        let desired = activity("first")
        var reads = 0
        let source = ReconcilingActivitySource(center: center, activities: {
            reads += 1
            return [desired]
        }, enqueue: deferred.enqueue)
        source.invalidate()
        XCTAssertTrue(deferred.work.isEmpty)
        source.start()
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(center.service.registeredIDs, [desired.descriptor.id])
        let revision = center.service.revision
        source.start()
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(center.service.revision, revision)
        XCTAssertTrue(deferred.work.isEmpty)
        source.stop()
    }

    func testPublishedInvalidationsCoalesceAndReadSettledState() {
        let center = LiveActivityCenter()
        let deferred = DeferredActivityReads()
        let model = DesiredActivityModel()
        var reads: [String] = []
        let source = ReconcilingActivitySource(center: center, activities: {
            reads.append(model.payload)
            return [self.activity("first", payload: model.payload)]
        }, enqueue: deferred.enqueue)
        let subscription = model.objectWillChange.sink { source.invalidate() }
        defer { subscription.cancel(); source.stop() }
        source.start()
        model.payload = "intermediate"
        model.payload = "settled"
        XCTAssertEqual(reads, ["initial"])
        XCTAssertEqual(deferred.work.count, 1)
        deferred.deliver(0)
        XCTAssertEqual(reads, ["initial", "settled"])
        model.payload = "next"
        XCTAssertEqual(deferred.work.count, 2)
        deferred.deliver(1)
        XCTAssertEqual(reads, ["initial", "settled", "next"])
    }

    func testFullEqualityAvoidsChurnAndPayloadUpdatesPreserveSelectionAndOrder() throws {
        let center = LiveActivityCenter()
        let deferred = DeferredActivityReads()
        var rendered: [String] = []
        let first = activity("first")
        var second = activity("second")
        second.rendered = { rendered.append($0) }
        var desired = [first, second]
        let source = ReconcilingActivitySource(center: center, activities: { desired }, enqueue: deferred.enqueue)
        source.start()
        defer { source.stop() }
        let context = LiveActivityContext(displayID: "test-display")
        XCTAssertTrue(center.service.select(first.descriptor.id, in: context))
        let before = center.service.snapshot(in: context)
        let revision = center.service.revision
        // Fresh equal values must not update merely because the array was rebuilt.
        desired = [activity("first"), second]
        source.invalidate()
        deferred.deliver(0)
        XCTAssertEqual(center.service.revision, revision)

        second.payload = "updated payload"
        desired = [first, second]
        source.invalidate()
        deferred.deliver(1)
        XCTAssertEqual(center.service.revision, revision + 1)
        XCTAssertEqual(center.service.snapshot(in: context), before)
        let registered = try XCTUnwrap(center.activity(for: second.descriptor.id))
        _ = registered.leading(context: LiveActivityViewContext(displayID: nil, height: 30, maximumSideWidth: 100))
        XCTAssertEqual(rendered, ["updated payload"])

        source.invalidate()
        deferred.deliver(2)
        XCTAssertEqual(center.service.revision, revision + 1)
        desired[1].descriptor.priority = 10
        source.invalidate()
        deferred.deliver(3)
        XCTAssertEqual(center.service.revision, revision + 2)
        XCTAssertEqual(center.activity(for: second.descriptor.id)?.descriptor.priority, 10)
        XCTAssertEqual(center.service.snapshot(in: context).selectedID, first.descriptor.id)
    }

    func testRemovalUnregistersOnlyOwnedActivities() throws {
        let center = LiveActivityCenter()
        let deferred = DeferredActivityReads()
        let first = activity("first")
        let second = activity("second")
        let outside = activity("outside")
        let outsideOwner = try center.register(outside)
        defer { outsideOwner.unregister() }
        var desired = [first, second]
        let source = ReconcilingActivitySource(center: center, activities: { desired }, enqueue: deferred.enqueue)
        source.start()
        desired = [second]
        source.invalidate()
        deferred.deliver(0)
        XCTAssertNil(center.activity(for: first.descriptor.id))
        XCTAssertEqual(center.service.registeredIDs, [second.descriptor.id, outside.descriptor.id])
        source.stop()
        XCTAssertNil(center.activity(for: second.descriptor.id))
        XCTAssertEqual(center.service.registeredIDs, [outside.descriptor.id])
    }

    func testFailedRegistrationRetriesUnchangedDesiredActivityOnLaterInvalidation() throws {
        let center = LiveActivityCenter()
        let deferred = DeferredActivityReads()
        let desired = activity("contested")
        let outsideOwner = try center.register(desired)
        let source = ReconcilingActivitySource(center: center, activities: { [desired] }, enqueue: deferred.enqueue)
        source.start() // Duplicate ID fails; it must not be remembered as applied.
        XCTAssertTrue(deferred.work.isEmpty, "No automatic retry loop")
        source.stop()
        XCTAssertNotNil(center.activity(for: desired.descriptor.id), "Failed registration conveys no ownership")
        source.start()
        outsideOwner.unregister()
        source.invalidate()
        deferred.deliver(0)
        XCTAssertNotNil(center.activity(for: desired.descriptor.id))
        source.stop()
        XCTAssertTrue(center.service.registeredIDs.isEmpty)
    }

    func testFailedUpdateDoesNotReplaceLastSuccessfullyAppliedState() {
        let center = LiveActivityCenter()
        let deferred = DeferredActivityReads()
        var desired = activity("first")
        let original = desired
        let source = ReconcilingActivitySource(center: center, activities: { [desired] }, enqueue: deferred.enqueue)
        source.start()
        defer { source.stop() }
        let revision = center.service.revision
        desired.descriptor.lifetime = .until(Date(timeIntervalSinceReferenceDate: .infinity))
        source.invalidate()
        deferred.deliver(0)
        XCTAssertEqual(center.service.revision, revision)
        XCTAssertEqual(center.activity(for: original.descriptor.id)?.descriptor, original.descriptor)
        desired = original
        source.invalidate()
        deferred.deliver(1)
        XCTAssertEqual(center.service.revision, revision, "Failed state must not displace the successful equality baseline")
        desired.payload = "valid update"
        source.invalidate()
        deferred.deliver(2)
        XCTAssertEqual(center.service.revision, revision + 1)
    }

    func testStopRestartAndCancelledCallbacksCannotTouchNewGenerationPendingWork() {
        let center = LiveActivityCenter()
        let deferred = DeferredActivityReads()
        var desired = activity("first")
        var reads = 0
        let source = ReconcilingActivitySource(center: center, activities: {
            reads += 1
            return [desired]
        }, enqueue: deferred.enqueue)
        source.start()
        source.invalidate()
        source.stop()
        XCTAssertTrue(deferred.work[0].cancelled)
        XCTAssertTrue(center.service.registeredIDs.isEmpty)
        deferred.deliver(0)
        source.invalidate()
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(deferred.work.count, 1)

        desired.payload = "restart"
        source.start()
        XCTAssertEqual(reads, 2)
        XCTAssertNotNil(center.activity(for: desired.descriptor.id))
        let revision = center.service.revision
        desired.payload = "new generation pending"
        source.invalidate()
        deferred.deliver(0)
        XCTAssertEqual(reads, 2)
        XCTAssertEqual(center.service.revision, revision)
        XCTAssertFalse(deferred.work[1].cancelled)
        source.invalidate()
        XCTAssertEqual(deferred.work.count, 2, "Stale callback must not clear the new pending handle")
        deferred.deliver(1)
        XCTAssertEqual(reads, 3)
        XCTAssertEqual(center.service.revision, revision + 1)
        source.stop()
        source.stop()
        XCTAssertTrue(center.service.registeredIDs.isEmpty)
    }

    func testStopDuringRegistrationCleansUpReturnedTokenAndAbandonsPass() {
        let center = LiveActivityCenter()
        let deferred = DeferredActivityReads()
        let source = ReconcilingActivitySource(center: center, activities: {
            [self.activity("first"), self.activity("must-not-register")]
        }, enqueue: deferred.enqueue)
        var stopped = false
        let subscription = center.objectWillChange.sink {
            guard !stopped else { return }
            stopped = true
            source.stop()
        }
        defer { subscription.cancel(); source.stop() }

        source.start()

        XCTAssertTrue(stopped)
        XCTAssertTrue(center.service.registeredIDs.isEmpty)
        XCTAssertNil(center.activity(for: activity("first").descriptor.id))
        XCTAssertNil(center.activity(for: activity("must-not-register").descriptor.id))
        XCTAssertEqual(center.service.revision, 2, "Only the in-flight registration and its cleanup may run")
    }

    func testRestartDuringRegistrationPreservesNewGenerationAndPendingRead() {
        let center = LiveActivityCenter()
        let deferred = DeferredActivityReads()
        let old = activity("old")
        let new = activity("new")
        var desired = [old, activity("must-not-register")]
        let source = ReconcilingActivitySource(center: center, activities: { desired }, enqueue: deferred.enqueue)
        var restarted = false
        let subscription = center.objectWillChange.sink {
            guard !restarted else { return }
            restarted = true
            source.stop()
            desired = [new]
            source.start()
            source.invalidate()
        }
        defer { subscription.cancel(); source.stop() }

        source.start()

        XCTAssertEqual(center.service.registeredIDs, [new.descriptor.id])
        XCTAssertNil(center.activity(for: old.descriptor.id))
        XCTAssertNotNil(center.activity(for: new.descriptor.id))
        XCTAssertEqual(deferred.work.count, 1)
        source.invalidate()
        XCTAssertEqual(deferred.work.count, 1)
        let revision = center.service.revision
        deferred.deliver(0)
        XCTAssertEqual(center.service.revision, revision, "Old pass must not replace new ownership or equality state")
        source.stop()
        XCTAssertTrue(center.service.registeredIDs.isEmpty)
    }

    func testRestartDuringUpdateDoesNotOverwriteNewGenerationEqualityState() {
        let center = LiveActivityCenter()
        let deferred = DeferredActivityReads()
        var desired = [activity("first")]
        let source = ReconcilingActivitySource(center: center, activities: { desired }, enqueue: deferred.enqueue)
        source.start()
        desired = [activity("first", payload: "obsolete update"), activity("must-not-register")]
        var restarted = false
        let subscription = center.objectWillChange.sink {
            guard !restarted else { return }
            restarted = true
            source.stop()
            desired = [self.activity("first", payload: "new generation")]
            source.start()
        }
        defer { subscription.cancel(); source.stop() }

        source.invalidate()
        deferred.deliver(0)

        XCTAssertTrue(restarted)
        XCTAssertEqual(center.service.registeredIDs, [desired[0].descriptor.id])
        let revision = center.service.revision
        source.invalidate()
        deferred.deliver(1)
        XCTAssertEqual(center.service.revision, revision, "Obsolete update must not corrupt the new equality baseline")
        source.stop()
        XCTAssertTrue(center.service.registeredIDs.isEmpty)
    }

    func testRestartDuringRemovalAndStopPreservesNewOwnership() {
        for removingDuringStop in [false, true] {
            let center = LiveActivityCenter()
            let deferred = DeferredActivityReads()
            let first = activity("first")
            let second = activity("second")
            var desired = [first, second]
            let source = ReconcilingActivitySource(center: center, activities: { desired }, enqueue: deferred.enqueue)
            source.start()
            desired = []
            var restarted = false
            let subscription = center.objectWillChange.sink {
                guard !restarted else { return }
                restarted = true
                source.stop()
                // During stop, other detached tokens may still reserve their IDs.
                // Reuse the ID already released by the in-flight removal.
                desired = [first, second].filter { !center.service.registeredIDs.contains($0.descriptor.id) }
                source.start()
            }
            defer { subscription.cancel(); source.stop() }

            if removingDuringStop {
                source.stop()
            } else {
                source.invalidate()
                deferred.deliver(0)
            }

            XCTAssertTrue(restarted)
            XCTAssertFalse(desired.isEmpty)
            XCTAssertEqual(center.service.registeredIDs, Set(desired.map(\.descriptor.id)))
            for activity in desired {
                XCTAssertNotNil(center.activity(for: activity.descriptor.id))
            }
            let revision = center.service.revision
            source.invalidate()
            deferred.deliver(deferred.work.count - 1)
            XCTAssertEqual(center.service.revision, revision)
            source.stop()
            XCTAssertTrue(center.service.registeredIDs.isEmpty)
        }
    }

    func testDesiredReadLifecycleReentrancyAbandonsObsoleteResult() {
        for restart in [false, true] {
            let center = LiveActivityCenter()
            let deferred = DeferredActivityReads()
            let old = activity("old")
            let new = activity("new")
            var reads = 0
            var source: ReconcilingActivitySource<ReconciledTestActivity>!
            source = ReconcilingActivitySource(center: center, activities: {
                reads += 1
                if reads == 1 {
                    source.stop()
                    if restart { source.start() }
                    return [old]
                }
                return [new]
            }, enqueue: deferred.enqueue)

            source.start()

            XCTAssertEqual(reads, restart ? 2 : 1)
            XCTAssertEqual(center.service.registeredIDs, restart ? [new.descriptor.id] : [])
            XCTAssertNil(center.activity(for: old.descriptor.id))
            source.stop()
            XCTAssertTrue(center.service.registeredIDs.isEmpty)
            source = nil
        }
    }

    func testInvalidationDuringReconcileSchedulesAnotherPass() {
        let center = LiveActivityCenter()
        let deferred = DeferredActivityReads()
        let desired = activity("first")
        var reads = 0
        var source: ReconcilingActivitySource<ReconciledTestActivity>!
        source = ReconcilingActivitySource(center: center, activities: {
            reads += 1
            if reads == 2 { source.invalidate() }
            return [desired]
        }, enqueue: deferred.enqueue)
        source.start()
        source.invalidate()
        deferred.deliver(0)
        XCTAssertEqual(reads, 2)
        XCTAssertEqual(deferred.work.count, 2)
        deferred.deliver(1)
        XCTAssertEqual(reads, 3)
        XCTAssertEqual(deferred.work.count, 2)
        source.stop()
        source = nil
    }
}
