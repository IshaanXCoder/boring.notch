// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Harsh Vardhan Goswami (@theboringhumane).
// Attribution applies to the extension platform contributions.

import AppKit
import XCTest
@testable import boringNotch

@MainActor
final class NotchHoverRegionTests: XCTestCase {
    @MainActor
    private final class Fixture {
        let window: NSWindow
        let view = NotchHoverRegionView.TrackingView()
        var pointer = NSPoint.zero
        var changes: [Bool] = []
        var movement: (() -> Void)?
        var starts = 0
        var stops = 0
        var presented = true
        var presentationChecks = 0
        private let useActualPresentation: Bool
        lazy var region = NotchHoverRegion(pointerLocation: { [unowned self] in self.pointer },
                                           monitorMovement: { [unowned self] changed in
            self.starts += 1
            self.movement = changed
            return { [unowned self] in
                self.stops += 1
                self.movement = nil
            }
        }, isWindowPresented: useActualPresentation ? nil : { [unowned self] _ in
            self.presentationChecks += 1
            return self.presented
        })

        init(width: CGFloat = 440, height: CGFloat = 260, origin: NSPoint = .init(x: 100, y: 100),
             useActualPresentation: Bool = false) {
            self.useActualPresentation = useActualPresentation
            window = NSWindow(contentRect: NSRect(origin: origin, size: .init(width: 900, height: 600)),
                              styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.acceptsMouseMovedEvents = false
            view.frame = NSRect(x: 200, y: 300, width: width, height: height)
            window.contentView!.addSubview(view)
            view.region = region
            region.attach(view) { [unowned self] in self.changes.append($0) }
        }

        func point(_ x: CGFloat, _ y: CGFloat) {
            pointer = window.convertPoint(toScreen: view.convert(.init(x: x, y: y), to: nil))
        }

        func flush() { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }

        func exitHint() {
            let event = NSEvent.enterExitEvent(with: .mouseExited, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, trackingNumber: 0, userData: nil)!
            view.mouseExited(with: event)
        }

        func close() {
            region.detach()
            view.region = nil
            view.removeFromSuperview()
            window.close()
        }
    }

    func testDefaultPresentationRejectsHiddenAttachedWindow() {
        let f = Fixture(useActualPresentation: true)
        defer { f.close() }
        f.point(20, 20)
        f.flush()
        XCTAssertNotNil(f.view.window)
        XCTAssertFalse(f.window.isVisible)
        XCTAssertFalse(f.region.containsPointer)
        XCTAssertEqual(f.changes, [])
        XCTAssertEqual(f.starts, 0)
    }

    func testStationaryPresentationNotificationsReconcileWithoutSynchronousCallbacks() {
        let f = Fixture()
        defer { f.close() }
        f.point(20, 20)
        f.flush()
        for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didUpdateNotification,
                     NSWindow.willCloseNotification] {
            f.presented = false
            XCTAssertFalse(f.region.containsPointer, "Deadlines reject hidden/occluded presentation immediately")
            NotificationCenter.default.post(name: name, object: f.window)
            XCTAssertEqual(f.changes.last, true, "Notification must not synchronously mutate SwiftUI")
            f.flush()
            XCTAssertEqual(f.changes.last, false)
            XCTAssertNil(f.movement)
            XCTAssertFalse(f.window.acceptsMouseMovedEvents)

            f.presented = true
            NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: f.window)
            f.flush()
            XCTAssertEqual(f.changes.last, true)
        }
        XCTAssertEqual(f.changes, [true, false, true, false, true, false, true])
        XCTAssertEqual(f.starts, 4)
        XCTAssertEqual(f.stops, 3)
    }

    func testWindowObserversRebindAndAreRemovedOnDetach() {
        let f = Fixture()
        defer { f.close() }
        f.point(20, 20)
        f.flush()
        let other = NSWindow(contentRect: f.window.frame, styleMask: [.borderless],
                             backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        defer { other.close() }
        other.contentView!.addSubview(f.view)
        f.flush()
        XCTAssertEqual(f.starts, 2)
        XCTAssertEqual(f.stops, 1)
        XCTAssertFalse(f.window.acceptsMouseMovedEvents)

        f.presented = false
        let checks = f.presentationChecks
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: f.window)
        f.flush()
        XCTAssertEqual(f.presentationChecks, checks, "Old window no longer observed")
        XCTAssertEqual(f.changes, [true])
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: other)
        f.flush()
        XCTAssertEqual(f.changes, [true, false])
        XCTAssertEqual(f.stops, 2)

        f.region.detach()
        // Reattach to the same view: stale observers would duplicate these
        // notifications after teardown, while missing observers would miss them.
        f.region.attach(f.view) { f.changes.append($0) }
        f.presented = true
        f.flush()
        XCTAssertEqual(f.changes, [true, false, true])
        f.presented = false
        NotificationCenter.default.post(name: NSWindow.didUpdateNotification, object: other)
        f.region.detach()
        f.flush()
        XCTAssertEqual(f.changes, [true, false, true], "Teardown cancels queued window callbacks")
        XCTAssertEqual(f.starts, 3)
        XCTAssertEqual(f.stops, 3)
        XCTAssertFalse(other.acceptsMouseMovedEvents)
    }

    func testStationaryPointerSurvivesLayoutAndFalseExitThenRealDeparture() {
        let f = Fixture()
        defer { f.close() }
        f.point(120, 100)
        f.flush()
        XCTAssertEqual(f.changes, [true])
        XCTAssertEqual(f.starts, 1)
        XCTAssertTrue(f.window.acceptsMouseMovedEvents)

        // Opening and subsequent invalidations retain the same content sensor.
        for _ in 0..<4 {
            f.view.frame.size = .init(width: 600, height: 280)
            f.view.updateTrackingAreas()
            f.exitHint()
            f.flush()
        }
        XCTAssertEqual(f.changes, [true])
        XCTAssertEqual(f.starts, 1, "No duplicate local/global monitor pair")
        XCTAssertEqual(f.stops, 0)

        // No further tracking exit is required: the bounded movement fallback
        // observes a real departure into the invisible reserved window area.
        f.point(650, 100)
        XCTAssertTrue(f.window.contentView!.bounds.contains(f.window.convertPoint(fromScreen: f.pointer)))
        XCTAssertFalse(f.region.containsPointer)
        f.movement?()
        f.flush()
        XCTAssertEqual(f.changes, [true, false])
        XCTAssertEqual(f.stops, 1)
        XCTAssertNil(f.movement)
        XCTAssertFalse(f.window.acceptsMouseMovedEvents)
    }

    func testDeadlineContainmentIsFreshEvenBeforeQueuedReentryCallback() {
        let f = Fixture()
        defer { f.close() }
        f.point(20, 20)
        f.flush()
        f.point(-10, 20)
        f.exitHint()
        f.flush()
        XCTAssertEqual(f.changes, [true, false])
        XCTAssertFalse(f.region.containsPointer, "An open deadline must reject a departed pointer")

        f.point(20, 20)
        f.region.requestUpdate()
        XCTAssertEqual(f.changes, [true, false], "No synchronous SwiftUI state mutation")
        // Both close paths read this property, not a possibly stale hover flag.
        XCTAssertTrue(f.region.containsPointer, "A close deadline must reject a reentered pointer")
        f.flush()
        XCTAssertEqual(f.changes, [true, false, true])
        XCTAssertEqual(f.starts, 2)
    }

    func testCompactStandardFloatingGapChinAndNegativeScreenCoordinates() {
        for size in [NSSize(width: 440, height: 232), NSSize(width: 640, height: 320)] {
            let f = Fixture(width: size.width, height: size.height, origin: .init(x: -1600, y: -900))
            defer { f.close() }
            // The sensor covers one bounding rectangle: notch, floating gap,
            // tabs, and chin. None of these points are full-window whitespace.
            for y in [CGFloat(1), 20, 28, size.height - 1] {
                f.point(size.width / 2, y)
                XCTAssertTrue(f.region.containsPointer)
                f.region.requestUpdate()
                f.flush()
            }
            XCTAssertEqual(f.changes, [true])
            XCTAssertLessThan(f.pointer.x, 0)
            XCTAssertLessThan(f.pointer.y, 0)
            for point in [NSPoint(x: -1, y: 10), NSPoint(x: size.width + 1, y: 10),
                          NSPoint(x: 10, y: -1), NSPoint(x: 10, y: size.height + 1)] {
                f.point(point.x, point.y)
                XCTAssertFalse(f.region.containsPointer)
            }
        }
    }

    func testTeardownCancelsQueuedCallbacksAndRemovesMonitorsExactlyOnce() {
        let f = Fixture()
        f.point(10, 10)
        f.flush()
        let lateMovement = f.movement
        f.exitHint()
        NotchHoverRegionView.dismantleNSView(f.view, coordinator: ())
        f.region.detach()
        lateMovement?()
        f.flush()
        XCTAssertEqual(f.changes, [true])
        XCTAssertEqual(f.starts, 1)
        XCTAssertEqual(f.stops, 1)
        XCTAssertFalse(f.region.containsPointer)
        XCTAssertFalse(f.window.acceptsMouseMovedEvents)
        f.close()
    }

    func testWindowRemovalStopsMonitoringAndReattachmentResamples() {
        let f = Fixture()
        defer { f.close() }
        f.point(10, 10)
        f.flush()
        f.view.removeFromSuperview()
        f.flush()
        XCTAssertFalse(f.region.containsPointer)
        XCTAssertEqual(f.stops, 1)
        XCTAssertFalse(f.window.acceptsMouseMovedEvents)
        f.window.contentView!.addSubview(f.view)
        f.flush()
        XCTAssertEqual(f.changes, [true, false, true])
        XCTAssertEqual(f.starts, 2)
    }
}
