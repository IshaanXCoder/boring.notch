//
//  NotchUIEventTests.swift
//  boringNotch
//
//  SPDX-License-Identifier: GPL-3.0-only
//
//  Smoke tests for the seams introduced during the architecture remediation.
//

import XCTest
import Combine
import Defaults
import SwiftUI
@testable import boringNotch

final class NotchUIEventTests: XCTestCase {

    private var cancellables: Set<AnyCancellable> = []

    override func tearDown() {
        cancellables.removeAll()
        super.tearDown()
    }

    /// Managers publish; the presenter subscribes — the seam that replaced
    /// direct manager->coordinator calls. This is the contract.
    func testSneakPeekEventDeliversPayload() {
        let expectation = expectation(description: "event delivered")
        NotchUIEventBus.events
            .sink { event in
                guard case .sneakPeek(let type, let value, let icon, _, let uuid, _) = event else {
                    XCTFail("unexpected event")
                    return
                }
                XCTAssertEqual(type, .volume)
                XCTAssertEqual(value, 0.5, accuracy: 0.0001)
                XCTAssertEqual(icon, "speaker.wave.2")
                XCTAssertNil(uuid)
                expectation.fulfill()
            }
            .store(in: &cancellables)

        NotchUIEventBus.events.send(.sneakPeek(type: .volume, value: 0.5, icon: "speaker.wave.2"))
        waitForExpectations(timeout: 1.0)
    }

    func testExpandingViewEventDeliversType() {
        let expectation = expectation(description: "expanding event delivered")
        NotchUIEventBus.events
            .sink { event in
                guard case .expandingView(let type) = event else {
                    XCTFail("unexpected event")
                    return
                }
                XCTAssertEqual(type, .battery)
                expectation.fulfill()
            }
            .store(in: &cancellables)

        NotchUIEventBus.events.send(.expandingView(type: .battery))
        waitForExpectations(timeout: 1.0)
    }
}

final class MediaAppBundleIDTests: XCTestCase {
    func testBundleIDsAreDistinctAndWellFormed() {
        let ids = [
            MediaAppBundleID.appleMusic,
            MediaAppBundleID.spotify,
            MediaAppBundleID.youTubeMusic,
        ]
        XCTAssertEqual(ids.count, Set(ids).count, "bundle IDs must be unique")
        for id in ids {
            XCTAssertFalse(id.isEmpty)
            XCTAssertTrue(id.contains("."), "malformed bundle id: \(id)")
        }
    }
}

final class PlaybackStateTests: XCTestCase {
    func testEquatableIgnoresVolatileFields() {
        var a = PlaybackState(bundleIdentifier: MediaAppBundleID.spotify, isPlaying: true)
        a.title = "Track"
        a.currentTime = 42

        var b = a
        // Volatile/monitor-side fields that must not defeat `==`:
        // volume, playbackRate and lastUpdated are intentionally excluded.
        b.volume = 0.9
        b.playbackRate = 0.75
        b.lastUpdated = Date()

        XCTAssertEqual(a, b)
    }

    func testEquatableTracksUserVisibleFields() {
        var a = PlaybackState(bundleIdentifier: MediaAppBundleID.spotify, isPlaying: true)
        a.title = "Track"

        var b = a
        b.isFavorite = true
        XCTAssertNotEqual(a, b, "isFavorite is user-visible and must be compared")

        b = a
        b.currentTime += 1
        XCTAssertNotEqual(a, b, "position changes must be visible to == to drive UI updates")
    }
}

@MainActor final class ShortcutTimeoutTests: XCTestCase {
    /// Deliberately ignores cancellation to exercise queued/stale wakeups.
    private final class Sleeper {
        var waits: [(Duration, CheckedContinuation<Void, Never>)] = []
        func sleep(_ duration: Duration) async {
            await withCheckedContinuation { waits.append((duration, $0)) }
        }
        func wake(_ index: Int) { waits[index].1.resume() }
    }

    private func settle() async {
        for _ in 0..<30 { await Task.yield() }
    }

    private func withPreferences(_ body: () async -> Void) async {
        let oldPreference = Defaults[.notchShortcutNoTimeout]
        let oldFirstLaunch = BoringViewCoordinator.shared.firstLaunch
        let oldSharing = SharingStateManager.shared.preventNotchClose
        defer {
            Defaults[.notchShortcutNoTimeout] = oldPreference
            BoringViewCoordinator.shared.firstLaunch = oldFirstLaunch
            SharingStateManager.shared.preventNotchClose = oldSharing
        }
        Defaults[.notchShortcutNoTimeout] = false
        BoringViewCoordinator.shared.firstLaunch = false
        SharingStateManager.shared.preventNotchClose = false
        await body()
    }

    func testDefaultDeadlineAndPreferenceAppliesOnlyToNextOpening() async {
        await withPreferences {
            XCTAssertFalse(Defaults.Keys.notchShortcutNoTimeout.defaultValue)
            let model = BoringViewModel(camera: CameraModel())
            let host = NSWindow()
            let sleeper = Sleeper()
            defer { model.destroy() }
            model.toggleFromShortcut(host: host, isCurrentHost: { _, _ in true }, sleep: sleeper.sleep)
            await settle()
            XCTAssertEqual(sleeper.waits.count, 1)
            guard sleeper.waits.count == 1 else { return }
            XCTAssertEqual(sleeper.waits[0].0, .seconds(3))
            Defaults[.notchShortcutNoTimeout] = true
            sleeper.wake(0)
            await settle()
            XCTAssertEqual(model.notchState, .closed)
            model.toggleFromShortcut(host: host, isCurrentHost: { _, _ in true }, sleep: sleeper.sleep)
            await settle()
            XCTAssertEqual(model.notchState, .open)
            XCTAssertEqual(sleeper.waits.count, 1)
            Defaults[.notchShortcutNoTimeout] = false
            await settle()
            XCTAssertEqual(sleeper.waits.count, 1)
            model.toggleFromShortcut(host: host, isCurrentHost: { _, _ in true }, sleep: sleeper.sleep)
            XCTAssertEqual(model.notchState, .closed)
        }
    }

    func testIndependentTargetsAndStaleCompletionCannotClearNewTimer() async {
        await withPreferences {
            let a = BoringViewModel(camera: CameraModel())
            let b = BoringViewModel(camera: CameraModel())
            let hostA = NSWindow(), hostB = NSWindow()
            let sleeper = Sleeper()
            defer { a.destroy(); b.destroy() }
            a.toggleFromShortcut(host: hostA, isCurrentHost: { _, _ in true }, sleep: sleeper.sleep)
            await settle()
            b.toggleFromShortcut(host: hostB, isCurrentHost: { _, _ in true }, sleep: sleeper.sleep)
            await settle()
            guard sleeper.waits.count == 2 else { XCTFail("missing independent timers"); return }
            a.close()
            a.toggleFromShortcut(host: hostA, isCurrentHost: { _, _ in true }, sleep: sleeper.sleep)
            await settle()
            guard sleeper.waits.count == 3 else { XCTFail("missing replacement timer"); return }
            sleeper.wake(0)
            await settle()
            XCTAssertEqual(a.notchState, .open)
            sleeper.wake(1)
            await settle()
            XCTAssertEqual(b.notchState, .closed)
            XCTAssertEqual(a.notchState, .open)
            sleeper.wake(2)
            await settle()
            XCTAssertEqual(a.notchState, .closed)
        }
    }

    func testHostReplacementAndCancellationAfterWakeRejectExpiry() async {
        await withPreferences {
            let model = BoringViewModel(camera: CameraModel())
            let original = NSWindow(), replacement = NSWindow()
            var current = original
            let sleeper = Sleeper()
            defer { model.destroy() }
            let valid: @MainActor (NSWindow, BoringViewModel) -> Bool = { window, candidate in
                window === current && candidate === model
            }
            model.toggleFromShortcut(host: original, isCurrentHost: valid, sleep: sleeper.sleep)
            await settle()
            guard sleeper.waits.count == 1 else { XCTFail("missing timer"); return }
            current = replacement // Same reusable model, different native host.
            sleeper.wake(0)
            await settle()
            XCTAssertEqual(model.notchState, .open)
            model.close()
            model.toggleFromShortcut(host: replacement, isCurrentHost: valid, sleep: sleeper.sleep)
            await settle()
            guard sleeper.waits.count == 2 else { XCTFail("missing timer"); return }
            sleeper.wake(1)
            // Main actor has not yielded: cancel after wake, before final mutation.
            model.cancelShortcutCloseTimer()
            await settle()
            XCTAssertEqual(model.notchState, .open)
            model.close()
            model.toggleFromShortcut(host: replacement, isCurrentHost: valid, sleep: sleeper.sleep)
            await settle()
            guard sleeper.waits.count == 3 else { XCTFail("missing timer"); return }
            model.destroy()
            sleeper.wake(2)
            await settle()
            XCTAssertEqual(model.notchState, .open)
        }
    }

    func testSharingVetoAndRetirementRemainNormalClosePolicy() async {
        await withPreferences {
            let model = BoringViewModel(camera: CameraModel())
            let host = NSWindow()
            let sleeper = Sleeper()
            defer { model.destroy() }
            model.toggleFromShortcut(host: host, isCurrentHost: { _, _ in true }, sleep: sleeper.sleep)
            await settle()
            guard sleeper.waits.count == 1 else { XCTFail("missing timer"); return }
            SharingStateManager.shared.preventNotchClose = true
            model.close()
            XCTAssertEqual(model.notchState, .open)
            sleeper.wake(0)
            await settle()
            XCTAssertEqual(model.notchState, .open)
            SharingStateManager.shared.preventNotchClose = false
            await settle()
            XCTAssertEqual(model.notchState, .open, "expiry must not retry a vetoed close")
            SharingStateManager.shared.preventNotchClose = true
            model.isRetiringDesktop = true
            model.close()
            XCTAssertEqual(model.notchState, .closed)
            XCTAssertFalse(model.open())
        }
    }
}

@MainActor final class ExpandedViewPixelTests: XCTestCase {

    /// Renders NotificationExpandedView offscreen and counts non-black
    /// pixels. Guards the reported "open notch is empty with a notification"
    /// regression.
    func testNotificationExpandedViewPaintsContent() throws {
        let notification = SystemNotification(
            id: "test-token", appName: "WhatsApp", bundleID: "net.whatsapp.WhatsApp",
            title: "Sender", subtitle: nil, body: "hello",
            receivedAt: Date())

        let view = NotificationExpandedView(notification: notification)
            .environmentObject(BoringViewModel(camera: CameraModel()))
            .frame(width: 380, height: 132)

        let hostingView = NSHostingView(rootView: view)
        hostingView.frame = CGRect(x: 0, y: 0, width: 380, height: 132)
        hostingView.layoutSubtreeIfNeeded()

        guard let rep = hostingView.bitmapImageRepForCachingDisplay(in: hostingView.bounds) else {
            XCTFail("could not create bitmap rep")
            return
        }
        hostingView.cacheDisplay(in: hostingView.bounds, to: rep)

        guard let data = rep.bitmapData else {
            XCTFail("no bitmap data")
            return
        }
        var nonBlack = 0
        let bytes = rep.pixelsWide * rep.pixelsHigh * max(1, rep.samplesPerPixel)
        for i in stride(from: 0, to: bytes, by: 4 * 40) { // sample every ~10th px
            if data[i] > 30 || data[i + 1] > 30 || data[i + 2] > 30 {
                nonBlack += 1
            }
        }
        XCTAssertGreaterThan(nonBlack, 20, "expanded view rendered ~empty")
    }
}
