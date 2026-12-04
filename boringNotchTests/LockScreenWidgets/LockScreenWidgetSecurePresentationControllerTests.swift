// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Harsh Vardhan Goswami (@theboringhumane).
// Attribution applies to the extension platform contributions.

import AppKit
import Combine
import XCTest
@testable import boringNotch

@MainActor
final class LockScreenWidgetSecurePresentationControllerTests: XCTestCase {
    #if !SWIFT_PACKAGE
    func testRealPanelMousePolicyNeverGrantsFocusOrDragging() throws {
        for interactive in [false, true] {
            let host = LockScreenWidgetPanelHost()
            let container = LockScreenWidgetContainer(size: .init(width: 400, height: 168), preview: false)
            container.authorizeMouseButtons(interactive)
            let controller = NSViewController()
            let button = NSButton(frame: NSRect(x: 0, y: 0, width: 44, height: 36))
            controller.view = button
            container.install(controller)
            host.install(container)
            let panel = try XCTUnwrap(container.view.window as? NSPanel)
            XCTAssertEqual(panel.ignoresMouseEvents, !interactive)
            XCTAssertFalse(panel.canBecomeKey)
            XCTAssertFalse(panel.canBecomeMain)
            XCTAssertFalse(panel.isMovable)
            XCTAssertFalse(panel.isMovableByWindowBackground)
            XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
            XCTAssertTrue(panel.styleMask.contains(.borderless))
            container.unmount()
            host.close()
            XCTAssertNil(button.superview)
            XCTAssertNil(panel.contentViewController)
        }
    }
    #endif

    private final class Provider: LockScreenWidgetProvider {
        var calls = 0
        var onCreate: (() -> Void)?
        var returnsNull = false
        func lockScreenWidgetController(id: String, context: LockScreenWidgetContext,
                                        expected: LockScreenWidgetDescriptor) -> NSViewController? {
            calls += 1
            onCreate?()
            guard !returnsNull else { return nil }
            let controller = NSViewController()
            controller.view = NSView()
            return controller
        }
    }

    private final class Host: LockScreenWidgetSecureHost {
        var container: LockScreenWidgetContainer?
        var frames: [CGRect] = []
        var shown = false
        var closed = false
        var detachedBeforeClose = false
        var onInstall: (() -> Void)?
        var onClose: (() -> Void)?
        func install(_ container: LockScreenWidgetContainer) {
            self.container = container
            onInstall?()
        }
        func setFrame(_ frame: CGRect) { frames.append(frame) }
        var showDuration: TimeInterval?
        var fadeDuration: TimeInterval?
        var inputDisabled = false
        var completion: (@MainActor () -> Void)?
        var closeCount = 0
        func show(duration: TimeInterval) { shown = true; showDuration = duration }
        func disableInput() { inputDisabled = true }
        func fadeOut(duration: TimeInterval, completion: @escaping @MainActor () -> Void) {
            fadeDuration = duration
            self.completion = completion
        }
        func close() {
            detachedBeforeClose = container?.content == nil
            container = nil
            closed = true
            closeCount += 1
            onClose?()
        }
    }

    @MainActor
    private final class Fixture {
        let registry = LockScreenWidgetRegistry()
        let center = LiveActivityCenter()
        let provider = Provider()
        let changes = PassthroughSubject<Void, Never>()
        let id = LockScreenWidgetIdentity(providerID: "test.provider", widgetID: "test")
        let widgetIDs: [String]
        var enabled = true
        var appearance = LockScreenWidgetAppearance.default
        var frame = CGRect(x: -1000, y: 200, width: 200, height: 80)
        var display = UUID().uuidString
        var hosts: [Host] = []
        var onInstall: (() -> Void)?
        var reduceMotion = false
        lazy var controller = LockScreenWidgetSecurePresentationController(
            registry: registry, center: center, snapshot: { [unowned self] in self.snapshot() },
            makeHost: { [unowned self] in
                let host = Host()
                host.onInstall = self.onInstall
                self.hosts.append(host)
                return host
            }, reduceMotion: { [unowned self] in self.reduceMotion })

        init(widgetIDs: [String] = ["test"]) {
            self.widgetIDs = widgetIDs
            publish()
        }
        func publish() {
            registry.replace(providerID: id.providerID, snapshot: .init(lockScreenWidgets: widgetIDs.map {
                .init(id: $0, title: "Test", variants: [
                    .init(id: "small", title: "Small", width: 200, height: 80)
                ])
            }), source: provider)
        }
        func snapshot() -> LockScreenWidgetPresentationSnapshot {
            .init(display: nil, placements: widgetIDs.map { widgetID in
                let identity = LockScreenWidgetIdentity(providerID: id.providerID, widgetID: widgetID)
                let placement = LockScreenWidgetPlacement(providerID: id.providerID, widgetID: widgetID,
                    variantID: "small", center: .init(x: 0.2, y: 0.5))
                let presentation = registry.offerings.first(where: { $0.id == identity })?.generations["small"].map {
                    LockScreenWidgetResolvedPresentation(identity: identity, variantID: "small", sourceGeneration: $0,
                        displayUUID: display, contentSize: .init(width: 200, height: 80), globalFrame: frame,
                        resolvedAppearance: appearance)
                }
                return .init(placement: placement, presentation: presentation,
                             reasons: enabled ? [] : [.disabled])
            })
        }
        func lock() {
            controller.start(changes: changes.eraseToAnyPublisher())
            center.updateSession(locked: true)
            controller.activateAfterDesktopCleanup()
        }
    }

    func testExplicitLockActivationAndUnlockRestoreBoundary() {
        let f = Fixture()
        f.controller.start()
        f.center.updateSession(locked: true)
        f.controller.refresh()
        XCTAssertTrue(f.hosts.isEmpty, "Session publication precedes desktop cleanup")
        f.controller.activateAfterDesktopCleanup()
        XCTAssertTrue(f.hosts[0].shown)
        // Models ExtensionManager's unlock callback, then restoreDesktop closure.
        XCTAssertNotNil(f.hosts[0].container?.content, "Unlock callback still sees secure content")
        var desktopRestored = false
        let restoreDesktop = {
            f.controller.withdrawBeforeDesktopRestore()
            desktopRestored = true
        }
        restoreDesktop()
        XCTAssertTrue(desktopRestored)
        XCTAssertFalse(f.hosts[0].closed)
        XCTAssertTrue(f.hosts[0].inputDisabled)
        XCTAssertNotNil(f.hosts[0].container?.content)
        XCTAssertEqual(f.hosts[0].showDuration, 0.15)
        XCTAssertEqual(f.hosts[0].fadeDuration, 0.1)
        f.center.updateSession(locked: false)
        f.controller.refresh()
        XCTAssertFalse(f.hosts[0].closed, "Normal unlock publication must not cancel the fade")
        f.hosts[0].completion?()
        XCTAssertTrue(f.hosts[0].closed)
        XCTAssertTrue(f.hosts[0].detachedBeforeClose)
        f.hosts[0].completion?()
        XCTAssertEqual(f.hosts[0].closeCount, 1)
        XCTAssertEqual(f.hosts.count, 1)
        f.controller.stop()
    }

    func testRetiringHostsAreDrainedByTerminalGatesAndStaleCompletionsAreHarmless() {
        for gate in ["stop", "sleep", "inactive", "remove", "relock", "activate"] {
            let f = Fixture(widgetIDs: ["first", "second"])
            f.lock()
            let old = f.hosts
            f.controller.withdrawBeforeDesktopRestore()
            f.center.updateSession(locked: false)
            XCTAssertTrue(old.allSatisfy { !$0.closed && $0.inputDisabled })
            switch gate {
            case "stop": f.controller.stop()
            case "sleep": f.center.updateSession(awake: false)
            case "inactive": f.center.updateSession(active: false)
            case "remove": f.registry.remove(providerID: f.id.providerID)
            case "relock":
                f.center.updateSession(locked: true)
                f.controller.activateAfterDesktopCleanup()
            default: f.controller.activateAfterDesktopCleanup()
            }
            XCTAssertTrue(old.allSatisfy { $0.closed && $0.detachedBeforeClose }, gate)
            for host in old { host.completion?(); host.completion?() }
            XCTAssertTrue(old.allSatisfy { $0.closeCount == 1 }, gate)
            if gate == "relock" {
                XCTAssertEqual(f.hosts.count, 4)
                XCTAssertTrue(f.hosts.suffix(2).allSatisfy { !$0.closed && $0.shown })
            }
            f.controller.stop()
        }
    }

    func testReduceMotionBypassesBothTransitions() {
        let f = Fixture()
        f.reduceMotion = true
        f.lock()
        XCTAssertEqual(f.hosts[0].showDuration, 0)
        f.controller.withdrawBeforeDesktopRestore()
        XCTAssertTrue(f.hosts[0].closed)
        XCTAssertTrue(f.hosts[0].inputDisabled)
        XCTAssertNil(f.hosts[0].fadeDuration)
        XCTAssertTrue(f.hosts[0].detachedBeforeClose)
        f.controller.stop()
    }

    func testDestructionDrainsRetiringHosts() {
        let f = Fixture()
        var controller: LockScreenWidgetSecurePresentationController? = .init(
            registry: f.registry, center: f.center, snapshot: { f.snapshot() },
            makeHost: { let host = Host(); f.hosts.append(host); return host },
            reduceMotion: { false })
        controller?.start()
        f.center.updateSession(locked: true)
        controller?.activateAfterDesktopCleanup()
        controller?.withdrawBeforeDesktopRestore()
        controller = nil
        XCTAssertTrue(f.hosts[0].closed)
        XCTAssertTrue(f.hosts[0].detachedBeforeClose)
        f.hosts[0].completion?()
        XCTAssertEqual(f.hosts[0].closeCount, 1)
    }

    func testRetirementCompletionCanReenterStop() {
        let f = Fixture(widgetIDs: ["first", "second"])
        f.lock()
        f.controller.withdrawBeforeDesktopRestore()
        f.hosts[0].onClose = { f.controller.stop() }
        f.hosts[0].completion?()
        XCTAssertTrue(f.hosts.allSatisfy { $0.closed && $0.closeCount == 1 })
        f.hosts[1].completion?()
        XCTAssertTrue(f.hosts.allSatisfy { $0.closeCount == 1 })
        f.hosts[0].onClose = nil
    }

    func testRetiringProviderReplacementClosesSynchronously() {
        let f = Fixture()
        f.lock()
        f.controller.withdrawBeforeDesktopRestore()
        f.registry.remove(providerID: f.id.providerID)
        XCTAssertTrue(f.hosts[0].closed)
        f.publish()
        f.center.updateSession(locked: false)
        f.center.updateSession(locked: true)
        f.controller.activateAfterDesktopCleanup()
        f.hosts[0].completion?()
        XCTAssertFalse(f.hosts[1].closed)
        f.controller.stop()
    }

    func testAllSessionGatesAndDisabledConfiguration() {
        let f = Fixture()
        f.enabled = false
        f.lock()
        XCTAssertTrue(f.hosts.isEmpty)
        f.enabled = true
        f.controller.refresh()
        XCTAssertEqual(f.hosts.count, 1)
        f.center.updateSession(awake: false)
        XCTAssertTrue(f.hosts[0].closed, "Restrictive gate withdraws synchronously")
        f.controller.refresh()
        XCTAssertEqual(f.hosts.count, 1)
        f.center.updateSession(awake: true, active: false)
        f.controller.refresh()
        XCTAssertEqual(f.hosts.count, 1)
        f.center.updateSession(active: true)
        f.controller.refresh()
        XCTAssertEqual(f.hosts.count, 2)
        f.center.updateSession(active: false)
        XCTAssertTrue(f.hosts[1].closed)
        f.controller.stop()
    }

    func testFrameOnlyPreservesMountButContextAndGenerationRemount() {
        let f = Fixture()
        f.lock()
        let child = f.hosts[0].container?.content
        f.frame.origin.x -= 50
        f.controller.refresh()
        XCTAssertEqual(f.provider.calls, 1)
        XCTAssertTrue(f.hosts[0].container?.content === child)
        XCTAssertEqual(f.hosts[0].frames.last, f.frame)
        f.display = UUID().uuidString
        f.controller.refresh()
        XCTAssertTrue(f.hosts[0].closed)
        XCTAssertEqual(f.provider.calls, 2)
        f.registry.remove(providerID: f.id.providerID)
        XCTAssertNil(f.hosts[1].container?.content, "Withdrawal precedes runtime destruction")
        f.publish()
        f.controller.refresh()
        XCTAssertTrue(f.hosts[1].closed)
        XCTAssertEqual(f.provider.calls, 3)
        f.controller.stop()
    }

    func testNamedGlassVariantOnlyRemountsSecureHost() {
        let f = Fixture()
        f.appearance.material = .liquidGlass
        f.appearance.liquidGlassVariant = 5
        f.lock()
        let child = f.hosts[0].container?.content
        f.appearance.liquidGlassVariant = 19
        f.controller.refresh()
        XCTAssertTrue(f.hosts[0].closed)
        XCTAssertTrue(f.hosts[0].detachedBeforeClose)
        XCTAssertEqual(f.provider.calls, 2)
        XCTAssertTrue(f.hosts[1].shown)
        XCTAssertFalse(f.hosts[1].container?.content === child)
        f.controller.stop()
    }

    func testProviderRemovalClosesHostAndRejectsSavedSnapshot() {
        let f = Fixture()
        f.lock()
        f.registry.remove(providerID: f.id.providerID)
        XCTAssertNil(f.hosts[0].container?.content)
        f.controller.refresh()
        XCTAssertTrue(f.hosts[0].closed)
        XCTAssertEqual(f.provider.calls, 1)
        f.controller.stop()
    }

    func testFactoryWithdrawalAndReentrantRefreshDoNotPresentStaleContent() {
        let f = Fixture()
        f.provider.onCreate = {
            f.registry.remove(providerID: f.id.providerID)
            f.controller.refresh()
        }
        f.lock()
        XCTAssertTrue(f.hosts.isEmpty)
        XCTAssertEqual(f.provider.calls, 1)
        f.controller.stop()
        f.provider.onCreate = nil
    }

    func testFactoryCanStopControllerOrChangeContext() {
        let f = Fixture()
        f.provider.onCreate = { f.controller.stop() }
        f.lock()
        XCTAssertTrue(f.hosts.isEmpty)
        f.provider.onCreate = nil

        let other = Fixture()
        other.provider.onCreate = {
            other.provider.onCreate = nil
            other.display = UUID().uuidString
            other.controller.refresh()
        }
        other.lock()
        XCTAssertEqual(other.provider.calls, 2)
        XCTAssertEqual(other.hosts.count, 1)
        other.controller.stop()
    }

    func testFirstFactoryDisablingConfigurationPreventsSecondFactory() {
        let f = Fixture(widgetIDs: ["first", "second"])
        f.provider.onCreate = { f.enabled = false }
        f.lock()
        XCTAssertEqual(f.provider.calls, 1, "The second factory must not use the saved eligible snapshot")
        XCTAssertTrue(f.hosts.isEmpty)
        f.controller.stop()
        f.provider.onCreate = nil
    }

    func testTeardownDisablingConfigurationPreventsReplacementFactory() {
        let f = Fixture()
        f.lock()
        f.hosts[0].onClose = { f.enabled = false }
        f.display = UUID().uuidString
        f.controller.refresh()
        XCTAssertTrue(f.hosts[0].closed)
        XCTAssertTrue(f.hosts[0].detachedBeforeClose)
        XCTAssertEqual(f.provider.calls, 1)
        XCTAssertEqual(f.hosts.count, 1)
        f.hosts[0].onClose = nil
        f.controller.stop()
    }

    func testTeardownChangingContextRejectsSavedMountIdentity() {
        let f = Fixture()
        f.lock()
        f.hosts[0].onClose = { f.display = UUID().uuidString }
        f.display = UUID().uuidString
        f.controller.refresh()
        XCTAssertTrue(f.hosts[0].closed)
        XCTAssertEqual(f.provider.calls, 1)
        XCTAssertEqual(f.hosts.count, 1)
        f.hosts[0].onClose = nil
        f.controller.refresh()
        XCTAssertEqual(f.provider.calls, 2, "A fresh reconciliation may mount the current context")
        XCTAssertTrue(f.hosts[1].shown)
        f.controller.stop()
    }

    func testWithdrawalDuringNativeWindowAttachmentDoesNotShowHost() {
        let f = Fixture()
        f.onInstall = { f.registry.remove(providerID: f.id.providerID) }
        f.lock()
        XCTAssertEqual(f.hosts.count, 1)
        XCTAssertFalse(f.hosts[0].shown)
        XCTAssertTrue(f.hosts[0].closed)
        XCTAssertTrue(f.hosts[0].detachedBeforeClose)
        f.hosts[0].onInstall = nil
        f.onInstall = nil
        f.controller.stop()
    }

    func testNullFactoryDoesNotRetryOnRefreshOrFrameChange() {
        let f = Fixture()
        f.provider.returnsNull = true
        f.provider.onCreate = { f.controller.refresh() }
        f.lock()
        XCTAssertTrue(f.hosts.isEmpty)
        for _ in 0..<10 { f.controller.refresh() }
        f.frame.origin.y += 10
        f.controller.refresh()
        XCTAssertEqual(f.provider.calls, 1)
        XCTAssertTrue(f.hosts.isEmpty, "NULL must not create, install or show a secure host")
        f.provider.onCreate = nil
        f.controller.stop()
    }

    func testNullSuppressionRetriesAfterNewEligibleLifecycle() {
        for boundary in ["unlock", "sleep", "inactive", "stop", "disabled", "activation"] {
            let f = Fixture()
            f.provider.returnsNull = true
            f.lock()
            XCTAssertEqual(f.provider.calls, 1)
            XCTAssertTrue(f.hosts.isEmpty)
            f.provider.returnsNull = false
            switch boundary {
            case "unlock":
                f.controller.withdrawBeforeDesktopRestore()
                f.center.updateSession(locked: false)
                f.center.updateSession(locked: true)
                f.controller.activateAfterDesktopCleanup()
            case "sleep":
                f.center.updateSession(awake: false)
                f.center.updateSession(awake: true)
            case "inactive":
                f.center.updateSession(active: false)
                f.center.updateSession(active: true)
            case "stop":
                f.controller.stop()
                f.lock()
            case "disabled":
                f.enabled = false
                f.controller.refresh()
                f.enabled = true
            default:
                f.controller.activateAfterDesktopCleanup()
            }
            f.controller.refresh()
            XCTAssertEqual(f.provider.calls, 2, boundary)
            XCTAssertEqual(f.hosts.count, 1, boundary)
            XCTAssertTrue(f.hosts.first?.shown == true, boundary)
            f.controller.stop()
        }
    }

    func testNullSuppressionTracksOnlyCurrentContextAndSource() {
        let f = Fixture()
        f.provider.returnsNull = true
        f.lock()
        let originalDisplay = f.display
        f.display = UUID().uuidString
        f.controller.refresh()
        XCTAssertEqual(f.provider.calls, 2)
        f.display = originalDisplay
        f.controller.refresh()
        XCTAssertEqual(f.provider.calls, 3, "Old contexts must not remain persistently cached")
        f.publish()
        f.controller.refresh()
        XCTAssertEqual(f.provider.calls, 3, "Unchanged publication is not a retry")
        let replacement = Provider()
        replacement.returnsNull = true
        f.registry.replace(providerID: f.id.providerID,
            snapshot: .init(lockScreenWidgets: f.registry.offerings.map(\.descriptor)), source: replacement)
        f.controller.refresh()
        XCTAssertEqual(replacement.calls, 1)
        XCTAssertTrue(f.hosts.isEmpty)
        f.registry.remove(providerID: f.id.providerID)
        f.provider.returnsNull = false
        f.publish()
        f.controller.refresh()
        XCTAssertEqual(f.provider.calls, 4)
        XCTAssertEqual(f.hosts.count, 1)
        f.controller.stop()
    }

    func testNullFactoryContextChangeDoesNotSuppressNewIdentity() {
        let f = Fixture()
        f.provider.returnsNull = true
        f.provider.onCreate = {
            f.provider.onCreate = nil
            f.display = UUID().uuidString
            f.controller.refresh()
        }
        f.lock()
        XCTAssertEqual(f.provider.calls, 2)
        XCTAssertTrue(f.hosts.isEmpty)
        f.controller.refresh()
        XCTAssertEqual(f.provider.calls, 2)
        f.provider.returnsNull = false
        f.controller.activateAfterDesktopCleanup()
        XCTAssertEqual(f.provider.calls, 3)
        XCTAssertEqual(f.hosts.count, 1)
        XCTAssertTrue(f.hosts[0].shown)
        f.controller.stop()
    }

    func testQueuedObservationCannotRecreateHostsAfterStop() async {
        let f = Fixture()
        f.lock()
        f.changes.send()
        f.publish()
        f.controller.stop()
        // Drain main-queue observations scheduled before stop.
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        XCTAssertEqual(f.hosts.count, 1)
        XCTAssertTrue(f.hosts[0].closed)
        XCTAssertTrue(f.hosts[0].detachedBeforeClose)
        XCTAssertEqual(f.provider.calls, 1)
    }
}
