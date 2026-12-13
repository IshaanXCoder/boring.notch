// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Harsh Vardhan Goswami (@theboringhumane).
// Attribution applies to the extension platform contributions.

import AppKit
import Combine
import SwiftUI
import XCTest
@testable import boringNotch

@MainActor
final class LockedLiveActivityViewTests: XCTestCase {
    func testReverseUnlockWaitsForEachSecureTeardownBeforeNormalDesktopCreation() {
        var handoffs = ReverseNotchHandoffs()
        handoffs.begin(secureDisplays: ["left", "right"])
        XCTAssertFalse(handoffs.canRestoreDesktop(on: "no-secure-host"))
        handoffs.finishPreparation()
        XCTAssertTrue(handoffs.canRestoreDesktop(on: "no-secure-host"))
        XCTAssertFalse(handoffs.canRestoreDesktop(on: "left"))
        XCTAssertFalse(handoffs.canRestoreDesktop(on: "right"))

        // These are the production gates used before constructing ContentView,
        // not readiness/input gates on an already-created desktop provider tree.
        XCTAssertTrue(handoffs.releaseSecure(on: "right"))
        XCTAssertTrue(handoffs.canRestoreDesktop(on: "right"))
        XCTAssertFalse(handoffs.releaseSecure(on: "right"), "duplicate completion restores once")
        XCTAssertFalse(handoffs.canRestoreDesktop(on: "left"))
        XCTAssertTrue(handoffs.isPending)
        XCTAssertTrue(handoffs.releaseSecure(on: "left"))
        XCTAssertTrue(handoffs.canRestoreDesktop(on: "left"))
        XCTAssertFalse(handoffs.isPending)
    }

    func testReverseCancellationDrainsGatesAndRejectsCancelledCompletion() {
        // Stale completions after a relock/unlock ABA are rejected by the
        // manager's transaction and window identity (see the wiring test).
        for reason in ["relock", "Off", "ReduceMotion", "sleep", "inactive", "display", "position", "cleanup"] {
            var handoffs = ReverseNotchHandoffs()
            handoffs.begin(secureDisplays: ["display"])
            handoffs.cancelAll()
            XCTAssertFalse(handoffs.isPending, reason)
            XCTAssertTrue(handoffs.canRestoreDesktop(on: "display"), reason)
            XCTAssertFalse(handoffs.releaseSecure(on: "display"), "cancelled completion cannot restore desktop")
            handoffs.begin(secureDisplays: ["display"])
            handoffs.finishPreparation()
            XCTAssertFalse(handoffs.canRestoreDesktop(on: "display"), reason)
            XCTAssertTrue(handoffs.releaseSecure(on: "display"))
            XCTAssertTrue(handoffs.canRestoreDesktop(on: "display"))
            XCTAssertFalse(handoffs.isPending)
        }
    }

    func testPendingUnlockBlocksQueuedRecoveryIncludingBeforeDesktopMount() {
        var state = LockedNotchPresentationState()
        _ = state.beginTransition(locked: false)
        var handoffs = ReverseNotchHandoffs()
        handoffs.begin(secureDisplays: ["display"])
        XCTAssertFalse(state.needsDesktopRecovery(hostsHaveContent: [false], pendingUnlock: handoffs.isPending))
        handoffs.finishPreparation()
        XCTAssertFalse(state.needsDesktopRecovery(hostsHaveContent: [false, true], pendingUnlock: handoffs.isPending))
        XCTAssertFalse(handoffs.canRestoreDesktop(on: "display"))
        handoffs.releaseSecure(on: "display")
        XCTAssertTrue(state.needsDesktopRecovery(hostsHaveContent: [false], pendingUnlock: handoffs.isPending))
        // No corresponding desktop target must not leave a permanent gate.
        handoffs.begin(secureDisplays: ["disconnected"])
        handoffs.finishPreparation()
        handoffs.releaseSecure(on: "disconnected")
        XCTAssertFalse(handoffs.isPending)
    }

    func testManagerRestoresOnlyAfterSecureCloseUsingDirectDesktopSideEntrance() throws {
        // The package excludes the app manager/ContentView. Check their wiring
        // explicitly alongside the executable retirement and native-render tests.
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let manager = try String(contentsOf: root.appendingPathComponent("boringNotch/managers/NotchWindowManager.swift"))
        func body(_ start: String, until end: String) throws -> String {
            let startRange = try XCTUnwrap(manager.range(of: start))
            let tail = manager[startRange.upperBound...]
            let endRange = try XCTUnwrap(tail.range(of: end))
            return String(tail[..<endRange.lowerBound])
        }
        let unlock = try body("func screenUnlocked()", until: "private func finishSecureRetirement")
        XCTAssertTrue(unlock.contains("withAnimation(StandardAnimations.close, completionCriteria: .removed)"))
        XCTAssertTrue(unlock.contains("finishSecureRetirement(on: displayID, window: entry.window, transaction: transaction)"))
        let finish = try body("private func finishSecureRetirement", until: "private func revokeIneligibleRetirements")
        let close = try XCTUnwrap(finish.range(of: "closeLockedWindow(window)"))
        let release = try XCTUnwrap(finish.range(of: "reverseHandoffs.releaseSecure"))
        let restore = try XCTUnwrap(finish.range(of: "adjustWindowPosition"))
        XCTAssertLessThan(close.lowerBound, release.lowerBound)
        XCTAssertLessThan(release.lowerBound, restore.lowerBound)
        XCTAssertTrue(finish.contains("outgoingSecure[displayID]?.window === window"))
        XCTAssertTrue(finish.contains("lockedPresentationState.isCurrent(transaction)"))
        let teardown = try body("private func closeLockedWindow", until: "private func clearLockedWindows")
        for operation in ["window.disableSkyLight()", "window.orderOut(nil)", "window.contentView = nil", "window.close()"] {
            XCTAssertTrue(teardown.contains(operation))
        }
        let create = try body("private func createBoringNotchWindow", until: "private func positionWindow")
        XCTAssertTrue(create.contains("DesktopNotchHostingView("))
        XCTAssertTrue(create.contains("rootView: ContentView(extensionTabInput: window.extensionTabInput,"))
        XCTAssertTrue(create.contains("screen.displayUUID.map { desktopUnlockEntrances.contains($0) }"))
        XCTAssertTrue(create.contains("desktopEntrance: entrance"))
        XCTAssertTrue(create.contains("hostingView.entrance = entrance"))
        XCTAssertTrue(create.contains("!NSWorkspace.shared.accessibilityDisplayShouldReduceMotion"))
        XCTAssertTrue(create.contains("hostingView.sizingOptions = []"))
        let position = try XCTUnwrap(create.range(of: "positionWindow(window, on: screen)"))
        let reveal = try XCTUnwrap(create.range(of: "window.orderFrontRegardless()"))
        XCTAssertLessThan(position.lowerBound, reveal.lowerBound)
        for orphan in ["withAnimation", "DispatchQueue.main.async", "inputEnabled = false", "isInputSuppressed = true", "onDesktopLayoutReady"] {
            XCTAssertFalse(create.contains(orphan), orphan)
        }
        XCTAssertTrue(manager.contains("reverseHandoffs.canRestoreDesktop(on: uuid)"))
        XCTAssertTrue(manager.contains("reverseHandoffs.canRestoreDesktop(on: selectedUUID)"))
        let content = try String(contentsOf: root.appendingPathComponent("boringNotch/ContentView.swift"))
        for orphan in ["ClosedNotchReveal", "onDesktopLayoutReady"] {
            XCTAssertFalse(content.contains(orphan), orphan)
        }
        XCTAssertTrue(content.contains("isExpanded: desktopEntrance.sidesExpanded"))
        XCTAssertTrue(content.contains("onLayoutReady:"))
        XCTAssertTrue(content.contains("desktopEntrance.allowsHover(inside: hovering)"))
        XCTAssertTrue(content.contains("desktopEntrance.cancel()"))
        XCTAssertTrue(content.contains("withAnimation(StandardAnimations.close, completionCriteria: .removed)"))
        XCTAssertTrue(manager.contains("desktopUnlockEntrances.removeAll()"))
    }

    func testOutgoingRendererRetainsMountedControllerWhileSessionIsAlreadyUnlocked() throws {
        let center = LiveActivityCenter()
        center.updateSession(locked: true)
        let ledger = RetirementMountLedger()
        let id = LiveActivityID(namespace: "test", name: "outgoing")
        let registration = try center.register(AnyNotchLiveActivity(
            descriptor: LiveActivityDescriptor(id: id, surface: .lockScreen),
            leading: { _ in RetirementNativeRegion(ledger: ledger) },
            trailing: { _ in EmptyView() }))
        defer { registration.unregister() }
        let retirement = LockedNotchRetirement()
        let opening = LockedNotchOpening(reduceMotion: true)
        let host = NSHostingView(rootView: LockedNotchOpeningView(opening: opening,
            content: LockedLiveActivityView(center: center, displayID: "display", safeAreaWidth: 185,
                height: 38, maximumWidth: 640, isEnabled: true, retirement: retirement))
            .frame(width: 640, height: 38))
        let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 640, height: 38),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.4))
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(ledger.mounts, 1)
        let mounted = try XCTUnwrap(ledger.controller)
        mounted.view.identifier = NSUserInterfaceItemIdentifier("retained-native-state")
        retirement.begin()
        opening.isRetiring = true
        center.updateSession(locked: false)
        XCTAssertFalse(center.session.isLocked, "session truth must not wait for the spring")
        var desktopConstructions = 0
        let desktop = try center.register(AnyNotchLiveActivity(
            descriptor: LiveActivityDescriptor(id: LiveActivityID(namespace: "test", name: "desktop")),
            leading: { _ in desktopConstructions += 1; return Color.red }, trailing: { _ in EmptyView() }))
        defer { desktop.unregister() }
        let replacementID = LiveActivityID(namespace: "test", name: "new-secure")
        var replacementConstructions = 0
        let replacement = try center.register(AnyNotchLiveActivity(
            descriptor: LiveActivityDescriptor(id: replacementID, surface: .lockScreen),
            leading: { _ in replacementConstructions += 1; return Color.red }, trailing: { _ in EmptyView() }))
        defer { replacement.unregister() }
        XCTAssertTrue(center.service.select(replacementID, in: LiveActivityContext(displayID: "display", surface: .lockScreen)))
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.4))
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(retirement.activity?.descriptor.id, id)
        XCTAssertEqual(ledger.mounts, 1, "retirement must not recreate provider-native controllers")
        XCTAssertTrue(ledger.controller === mounted)
        XCTAssertEqual(mounted.view.identifier?.rawValue, "retained-native-state")
        XCTAssertEqual(desktopConstructions, 0)
        XCTAssertEqual(replacementConstructions, 0, "unlocked outgoing rendering must not select a new activity")
        opening.isOpen = false
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
        XCTAssertEqual(ledger.mounts, 1)
        let revocation = center.observeRetirementEligibility {
            if !retirement.isEligible(center: center, displayID: "display") {
                window.contentView = nil
            }
        }
        registration.end()
        XCTAssertNil(window.contentView, "revocation detaches native content synchronously, not on the next SwiftUI update")
        try registration.update(AnyNotchLiveActivity(
            descriptor: LiveActivityDescriptor(id: id, surface: .lockScreen),
            leading: { _ in RetirementNativeRegion(ledger: ledger) }, trailing: { _ in EmptyView() }))
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
        XCTAssertNil(window.contentView, "same-owner end/reactivate ABA cannot resurrect the outgoing host")
        XCTAssertEqual(ledger.mounts, 1)
        revocation.cancel()
    }

    func testCapturedEligibilityRevokesSynchronouslyForEndSurfaceDisplayAndProviderRemoval() throws {
        for reason in ["end", "surface", "display", "unregister"] {
            let center = LiveActivityCenter()
            let id = LiveActivityID(namespace: "test", name: reason)
            let descriptor = LiveActivityDescriptor(id: id, surface: .lockScreen)
            let activity = AnyNotchLiveActivity(descriptor: descriptor,
                leading: { _ in Color.green }, trailing: { _ in EmptyView() })
            let registration = try center.register(activity)
            let retirement = LockedNotchRetirement()
            retirement.capture(center.activity(for: id), center: center)
            retirement.begin()
            center.updateSession(locked: false)
            XCTAssertTrue(retirement.isEligible(center: center, displayID: "display"))
            var detached = false
            let subscription = center.observeRetirementEligibility {
                if !retirement.isEligible(center: center, displayID: "display") { detached = true }
            }
            switch reason {
            case "end": registration.end()
            case "surface":
                try registration.update(AnyNotchLiveActivity(descriptor: LiveActivityDescriptor(id: id),
                    leading: { _ in Color.red }, trailing: { _ in EmptyView() }))
            case "display":
                var changed = descriptor
                changed.displayScope = .displays(["other"])
                try registration.update(AnyNotchLiveActivity(descriptor: changed,
                    leading: { _ in Color.red }, trailing: { _ in EmptyView() }))
            default: registration.unregister()
            }
            XCTAssertTrue(detached, "native host must detach before revocation returns: \(reason)")
            XCTAssertFalse(retirement.isEligible(center: center, displayID: "display"))
            registration.unregister()
            let replacement = try center.register(activity)
            XCTAssertFalse(retirement.isEligible(center: center, displayID: "display"), "same ID is not the same owner")
            replacement.unregister()
            subscription.cancel()
        }
    }

    func testOutgoingExpirationRevokesBeforeScheduledCallbackReturns() throws {
        let scheduler = RetirementScheduler()
        let center = LiveActivityCenter(service: LiveActivityService(scheduler: scheduler))
        let id = LiveActivityID(namespace: "test", name: "expiring-outgoing")
        let registration = try center.register(AnyNotchLiveActivity(
            descriptor: LiveActivityDescriptor(id: id, lifetime: .until(scheduler.now.addingTimeInterval(1)), surface: .lockScreen),
            leading: { _ in Color.green }, trailing: { _ in EmptyView() }))
        defer { registration.unregister() }
        let retirement = LockedNotchRetirement()
        retirement.capture(center.activity(for: id), center: center)
        retirement.begin()
        center.updateSession(locked: false)
        var detached = false
        let subscription = center.observeRetirementEligibility {
            if !retirement.isEligible(center: center, displayID: "display") { detached = true }
        }
        defer { subscription.cancel() }
        scheduler.now = scheduler.now.addingTimeInterval(2)
        scheduler.action?()
        XCTAssertTrue(detached)
        XCTAssertFalse(retirement.isEligible(center: center, displayID: "display"))
    }

    private final class RetirementScheduler: LiveActivityScheduling {
        var now = Date(timeIntervalSince1970: 1_000)
        var action: (@MainActor () -> Void)?
        func schedule(at deadline: Date, action: @escaping @MainActor () -> Void) -> AnyCancellable {
            self.action = action
            return AnyCancellable {}
        }
    }

    private final class RetirementMountLedger {
        var mounts = 0
        weak var controller: NSViewController?
    }

    private struct RetirementNativeRegion: NSViewControllerRepresentable {
        let ledger: RetirementMountLedger
        func makeNSViewController(context: Context) -> NSViewController {
            ledger.mounts += 1
            let controller = NSViewController()
            controller.view = NSView(frame: NSRect(x: 0, y: 0, width: 44, height: 24))
            controller.preferredContentSize = NSSize(width: 44, height: 24)
            ledger.controller = controller
            return controller
        }
        func updateNSViewController(_ controller: NSViewController, context: Context) {}
    }

    func testSecureEntranceWaitsForOwnDisplayRetirementAndNeverDuplicates() {
        let handoffs = PassiveNotchHandoffs()
        var completions: [String: () -> Void] = [:]
        var events: [String] = []
        var entered = Set<String>()
        func reconcile() {
            for display in ["left", "right", "no-desktop"] {
                guard !handoffs.isRetiring(on: display), entered.insert(display).inserted else { continue }
                events.append("open-\(display)")
            }
        }
        for display in ["left", "right"] {
            handoffs.start(displayID: display, cancel: {},
                schedule: { completions[display] = $0 }, finish: {
                    XCTAssertTrue(handoffs.isRetiring(on: display), "teardown must precede entry")
                    events.append("detach-\(display)")
                    reconcile() // native teardown can reenter
                }, didFinish: { reconcile() })
        }
        reconcile()
        XCTAssertEqual(entered, ["no-desktop"])
        completions["right"]?()
        XCTAssertEqual(entered, ["right", "no-desktop"])
        XCTAssertTrue(handoffs.isRetiring(on: "left"))
        completions["left"]?()
        completions["left"]?()
        completions["right"]?()
        reconcile()
        for display in ["left", "right"] {
            XCTAssertLessThan(events.firstIndex(of: "detach-\(display)")!,
                              events.firstIndex(of: "open-\(display)")!)
            XCTAssertEqual(events.filter { $0 == "open-\(display)" }.count, 1)
        }
    }

    func testCancelledCloseCannotOpenSecureHostOrReleaseReplacementDisplayGate() {
        for restriction in ["unlock", "relock", "Off", "sleep", "inactive", "display", "cleanup"] {
            let handoffs = PassiveNotchHandoffs()
            var stale: (() -> Void)?
            var replacement: (() -> Void)?
            var cancelled = false
            var opens = 0
            handoffs.start(displayID: "display", cancel: {
                cancelled = true
                XCTAssertFalse(handoffs.isRetiring(on: "display"))
            }, schedule: { stale = $0 }, finish: { XCTFail(restriction) },
                didFinish: { XCTFail("cancelled close must not request secure entry") })
            handoffs.cancelAll()
            XCTAssertTrue(cancelled)
            handoffs.start(displayID: "display", cancel: {},
                schedule: { replacement = $0 }, finish: {}, didFinish: { opens += 1 })
            stale?()
            XCTAssertTrue(handoffs.isRetiring(on: "display"))
            XCTAssertEqual(opens, 0)
            replacement?()
            replacement?()
            XCTAssertEqual(opens, 1)
            XCTAssertFalse(handoffs.isRetiring(on: "display"))
        }
    }

    func testReentrantRetirementTeardownDoesNotReleaseNewDisplayGate() {
        let handoffs = PassiveNotchHandoffs()
        var first: (() -> Void)?
        var second: (() -> Void)?
        handoffs.start(displayID: "display", cancel: {},
            schedule: { first = $0 }, finish: {
                handoffs.cancelAll()
                handoffs.start(displayID: "display", cancel: {},
                    schedule: { second = $0 }, finish: {})
            }, didFinish: { XCTAssertTrue(handoffs.isRetiring(on: "display")) })
        first?()
        XCTAssertTrue(handoffs.isRetiring(on: "display"))
        second?()
        XCTAssertFalse(handoffs.isRetiring(on: "display"))
    }

    func testUnlockBeforeWakeOrActivationRecoversMissingDesktopHosts() {
        for asleep in [true, false] {
            var state = LockedNotchPresentationState()
            _ = state.beginTransition(locked: true)
            state.session = LiveActivitySessionState(isLocked: true, isAwake: !asleep,
                                                      isSessionActive: asleep)
            // Lock withdrew all references, then unlock arrived while restricted.
            _ = state.beginTransition(locked: false)
            state.session = LiveActivitySessionState(isLocked: false, isAwake: !asleep,
                                                      isSessionActive: asleep)
            XCTAssertFalse(state.needsDesktopRecovery(hostsHaveContent: [false]))
            state.session = LiveActivitySessionState(isLocked: false)
            XCTAssertTrue(state.needsDesktopRecovery(hostsHaveContent: [false]),
                          "missing primary host must be recreated after wake/activation")
            XCTAssertTrue(state.needsDesktopRecovery(hostsHaveContent: [true, false]),
                          "missing display context or cancelled reveal also needs recovery")
            XCTAssertFalse(state.needsDesktopRecovery(hostsHaveContent: [true, true]),
                           "ordinary emissions must retain healthy hosts and pending passive reveals")
            XCTAssertFalse(state.needsDesktopRecovery(hostsHaveContent: []))
        }
    }

    func testQueuedDesktopRecoveryRejectsRestrictiveOrReentrantSessionChanges() {
        var state = LockedNotchPresentationState()
        let unlock = state.beginTransition(locked: false)
        state.session = LiveActivitySessionState(isLocked: false)
        XCTAssertTrue(state.needsDesktopRecovery(hostsHaveContent: [false]))
        for restriction in [LiveActivitySessionState(isLocked: true),
                            LiveActivitySessionState(isLocked: false, isAwake: false),
                            LiveActivitySessionState(isLocked: false, isSessionActive: false)] {
            state.session = restriction
            XCTAssertFalse(state.needsDesktopRecovery(hostsHaveContent: [false]))
        }
        state.session = LiveActivitySessionState(isLocked: false)
        _ = state.beginTransition(locked: true)
        XCTAssertFalse(state.needsDesktopRecovery(hostsHaveContent: [false]))
        _ = state.beginTransition(locked: false)
        XCTAssertFalse(state.isCurrent(unlock), "queued work cannot survive a relock/unlock ABA")
    }

    func testDesktopHandoffDisablesInputBeforeRetainingContentUntilAnimationFinish() {
        let window = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 400, height: 200),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let content = NSView()
        window.contentView = content
        window.ignoresMouseEvents = false
        let handoffs = PassiveNotchHandoffs()
        var revoked = false
        var queued: (() -> Void)?
        var finished = false
        var cancelled = false
        PassiveNotchHandoffs.disableDesktopInput(in: window) { revoked = true }
        handoffs.start(cancel: {
            cancelled = true
            window.contentView = nil
        }, schedule: { completion in
            XCTAssertTrue(revoked)
            XCTAssertTrue(window.ignoresMouseEvents)
            XCTAssertTrue(window.contentView === content)
            queued = completion
        }, finish: {
            window.contentView = nil
            finished = true
        })
        XCTAssertFalse(finished)
        XCTAssertTrue(window.contentView === content)
        queued?() // actual animation completion, not a guessed deadline
        XCTAssertTrue(finished)
        XCTAssertNil(window.contentView)
        handoffs.cancelAll()
        XCTAssertFalse(cancelled)
        window.close()
    }

    func testRestrictiveCancellationDetachesRetainedContentAndWithdrawsChildWindows() {
        for _ in ["Off", "sleep", "inactive", "unlock", "cleanup", "display replacement"] {
            let window = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
            let child = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            child.isReleasedWhenClosed = false
            window.contentView = NSView()
            child.contentView = NSView()
            window.addChildWindow(child, ordered: .above)
            let handoffs = PassiveNotchHandoffs()
            var queued: (() -> Void)?
            PassiveNotchHandoffs.disableDesktopInput(in: window) {}
            handoffs.start(cancel: {
                window.contentView = nil
                window.close()
            }, schedule: { queued = $0 }, finish: { XCTFail("cancelled animation finished") })
            XCTAssertNotNil(window.contentView)
            XCTAssertTrue(window.ignoresMouseEvents)
            XCTAssertNil(child.parent)
            XCTAssertNil(child.contentView)
            XCTAssertFalse(child.isVisible)
            handoffs.cancelAll()
            XCTAssertNil(window.contentView, "restrictive cleanup is synchronous")
            queued?()
        }
    }

    func testCancelledPassiveDeadlineCannotFinishOrCancelReplacement() {
        let handoffs = PassiveNotchHandoffs()
        var old: (() -> Void)?
        var fresh: (() -> Void)?
        var finishes = 0
        var cancellations = 0
        handoffs.start(cancel: { cancellations += 1 },
                       schedule: { old = $0 }, finish: { XCTFail("stale handoff") })
        handoffs.cancelAll() // relock, Off, sleep, display replacement or cleanup
        handoffs.start(cancel: { cancellations += 1 },
                       schedule: { fresh = $0 }, finish: { finishes += 1 })
        old?()
        XCTAssertEqual(cancellations, 1)
        XCTAssertEqual(finishes, 0)
        fresh?()
        fresh?()
        handoffs.cancelAll()
        XCTAssertEqual(finishes, 1)
        XCTAssertEqual(cancellations, 1)
    }

    func testLockedRendererCannotConstructDesktopViews() throws {
        let center = LiveActivityCenter()
        let desktop = try center.register(AnyNotchLiveActivity(
            descriptor: LiveActivityDescriptor(id: .init(namespace: "test", name: "private"), priority: 1000,
                                               presentation: .interrupt),
            leading: { _ in XCTFail("desktop content reached locked renderer"); return Color.red.frame(width: 24, height: 24) },
            trailing: { _ in XCTFail("desktop content reached locked renderer"); return EmptyView() }
        ))
        let locked = try center.register(AnyNotchLiveActivity(
            descriptor: LiveActivityDescriptor(id: .init(namespace: "test", name: "public"), surface: .lockScreen),
            leading: { _ in EmptyView() },
            trailing: { context in
                XCTAssertEqual(context.surface, .lockScreen)
                XCTAssertEqual(context.maximumSideWidth, 205.5)
                return Color(.sRGB, red: 0, green: 1, blue: 0, opacity: 1).frame(width: 24, height: 24)
            }
        ))
        defer { desktop.unregister(); locked.unregister() }
        center.updateSession(locked: true)
        let image = try render(center)
        XCTAssertGreaterThan(countGreenPixels(image), 20)
        let columns = try visibleColumns(image)
        let scale = CGFloat(image.pixelsWide) / 640
        let margin = CGFloat(try XCTUnwrap(columns.opaque.last) - XCTUnwrap(columns.green.last)) / scale
        XCTAssertEqual(margin, 8, accuracy: 1 / scale) // 14 outer inset minus the shape's 6-point shoulder
        locked.unregister()
        let empty = try visibleColumns(render(center, evidenceName: "empty-locked-shape"))
        XCTAssertTrue(empty.green.isEmpty)
        let emptyWidth = CGFloat(try XCTUnwrap(empty.opaque.last) - XCTUnwrap(empty.opaque.first) + 1) / scale
        XCTAssertEqual(emptyWidth, 249, accuracy: 1 / scale) // camera + clearance + padding + sides - shape insets
    }

    func testOversizedProvidersPreserveOuterMarginsAndCameraGap() throws {
        let center = LiveActivityCenter()
        let registration = try center.register(AnyNotchLiveActivity(
            descriptor: LiveActivityDescriptor(id: .init(namespace: "test", name: "wide"), surface: .lockScreen),
            leading: { _ in Color(.sRGB, red: 0, green: 1, blue: 0, opacity: 1).frame(width: 900, height: 38) },
            trailing: { _ in Color(.sRGB, red: 0, green: 1, blue: 0, opacity: 1).frame(width: 900, height: 38) }
        ))
        defer { registration.unregister() }
        center.updateSession(locked: true)
        let image = try render(center, evidenceName: "oversized-providers")
        let columns = try visibleColumns(image)
        let scale = CGFloat(image.pixelsWide) / 640
        let firstGreen = CGFloat(try XCTUnwrap(columns.green.first)) / scale
        let lastGreen = CGFloat(try XCTUnwrap(columns.green.last)) / scale
        XCTAssertEqual(firstGreen, 14, accuracy: 1 / scale)
        XCTAssertEqual(lastGreen, 640 - 14, accuracy: 1 / scale)
        XCTAssertFalse(columns.green.contains { abs(CGFloat($0) / scale - 320) < (185 + 16) / 2 - 1 / scale })
    }

    func testLockedRendererDoesNotConstructProvidersWhileAsleepInactiveOrUnlocked() throws {
        let center = LiveActivityCenter()
        let registration = try center.register(AnyNotchLiveActivity(
            descriptor: LiveActivityDescriptor(id: .init(namespace: "test", name: "public"), surface: .lockScreen),
            leading: { _ in
                XCTFail("hidden session constructed a provider")
                return Color(.sRGB, red: 0, green: 1, blue: 0, opacity: 1).frame(width: 24, height: 24)
            },
            trailing: { _ in EmptyView() }
        ))
        defer { registration.unregister() }
        for state in [LiveActivitySessionState(isLocked: false),
                      LiveActivitySessionState(isLocked: true, isAwake: false),
                      LiveActivitySessionState(isLocked: true, isSessionActive: false)] {
            center.updateSession(locked: state.isLocked, awake: state.isAwake, active: state.isSessionActive)
            XCTAssertEqual(countGreenPixels(try render(center)), 0)
        }
    }

    func testSessionVisibilityResumesOnlyWhenAllGatesAllowIt() {
        let center = LiveActivityCenter()
        center.updateSession(locked: true)
        XCTAssertTrue(center.session.canPresentOnLockScreen)
        center.updateSession(awake: false)
        XCTAssertFalse(center.session.canPresentOnLockScreen)
        center.updateSession(awake: true, active: false)
        XCTAssertFalse(center.session.canPresentOnLockScreen)
        center.updateSession(active: true)
        XCTAssertTrue(center.session.canPresentOnLockScreen)
        center.updateSession(locked: false)
        XCTAssertFalse(center.session.canPresentOnLockScreen)
    }

    func testTopLockTransactionCannotResumeAfterCleanupReentersUnlock() {
        var state = LockedNotchPresentationState()
        state.session = LiveActivitySessionState(isLocked: true)
        let lock = state.beginTransition(locked: true)
        XCTAssertTrue(state.isScreenLocked)
        XCTAssertFalse(state.canPresentLockedWindows, "cleanup must precede secure entry")

        // Native close reenters screenUnlocked before the outer lock resumes.
        let unlock = state.beginTransition(locked: false)
        XCTAssertTrue(state.isCurrent(unlock))
        XCTAssertFalse(state.isCurrent(lock), "stale lock must not clean up restored desktop hosts")
        state.activateLockedHosting(for: lock)
        XCTAssertFalse(state.isScreenLocked)
        XCTAssertFalse(state.isHostingActive)
        XCTAssertFalse(state.canPresentLockedWindows)
    }

    func testTopUnlockTransactionCannotRestoreDesktopAfterCleanupReentersRelock() {
        var state = LockedNotchPresentationState()
        state.session = LiveActivitySessionState(isLocked: true)
        let firstLock = state.beginTransition(locked: true)
        state.activateLockedHosting(for: firstLock)
        XCTAssertTrue(state.canPresentLockedWindows)
        let unlock = state.beginTransition(locked: false)
        XCTAssertFalse(state.canPresentLockedWindows)

        // Native close reenters screenLocked. Neither the old unlock's desktop
        // restoration nor the first lock's activation is authorized (ABA).
        let relock = state.beginTransition(locked: true)
        XCTAssertFalse(state.isCurrent(unlock))
        XCTAssertFalse(state.isCurrent(firstLock))
        state.activateLockedHosting(for: firstLock)
        XCTAssertFalse(state.isHostingActive)
        state.activateLockedHosting(for: relock)
        XCTAssertTrue(state.isCurrent(relock))
        XCTAssertTrue(state.canPresentLockedWindows)
    }

    func testTopSessionGateUsesRestrictiveEmissionBeforeCenterStorageChanges() {
        for restriction in [LiveActivitySessionState(isLocked: false),
                            LiveActivitySessionState(isLocked: true, isAwake: false),
                            LiveActivitySessionState(isLocked: true, isSessionActive: false)] {
            let center = LiveActivityCenter()
            center.updateSession(locked: true)
            var state = LockedNotchPresentationState()
            let lock = state.beginTransition(locked: true)
            state.activateLockedHosting(for: lock)
            var restrictiveCleanups = 0
            let subscription = center.$session.sink { session in
                // Same ordering as the manager: cache authority before native
                // withdrawal can synchronously call reconciliation again.
                state.session = session
                if !session.canPresentOnLockScreen {
                    restrictiveCleanups += 1
                    XCTAssertTrue(center.session.canPresentOnLockScreen,
                                  "exercise @Published's old permissive storage")
                    XCTAssertFalse(state.canPresentLockedWindows,
                                   "reentrant reconciliation must not create a replacement")
                }
            }
            XCTAssertTrue(state.canPresentLockedWindows)
            center.updateSession(locked: restriction.isLocked, awake: restriction.isAwake,
                                 active: restriction.isSessionActive)
            XCTAssertEqual(restrictiveCleanups, 1)
            XCTAssertFalse(state.canPresentLockedWindows)
            center.updateSession(locked: true, awake: true, active: true)
            XCTAssertTrue(state.canPresentLockedWindows)
            subscription.cancel()
        }
    }

    func testDisabledTopHostDoesNotConstructEligibleActivitiesOrChangeSelection() throws {
        let center = LiveActivityCenter()
        let id = LiveActivityID(namespace: "test", name: "eligible")
        var constructions = 0
        let registration = try center.register(AnyNotchLiveActivity(
            descriptor: LiveActivityDescriptor(id: id, surface: .lockScreen),
            leading: { _ in
                constructions += 1
                return Color.green.frame(width: 24, height: 24)
            },
            trailing: { _ in EmptyView() }
        ))
        defer { registration.unregister() }
        center.updateSession(locked: true)
        let context = LiveActivityContext(displayID: "display", surface: .lockScreen)
        XCTAssertEqual(center.service.snapshot(in: context).selectedID, id)
        XCTAssertTrue(try visibleColumns(render(center, isEnabled: false)).opaque.isEmpty)
        XCTAssertEqual(constructions, 0)
        XCTAssertEqual(center.service.snapshot(in: context).selectedID, id)
        XCTAssertGreaterThan(countGreenPixels(try render(center)), 20)
        XCTAssertGreaterThan(constructions, 0)
        XCTAssertEqual(center.service.snapshot(in: context).selectedID, id)
    }

    func testEmptyDecorationStaysOutsideCameraClearanceAndIsAlsoOptIn() throws {
        let center = LiveActivityCenter()
        center.updateSession(locked: true)
        XCTAssertTrue(try visibleColumns(render(center, isEnabled: false)).opaque.isEmpty)
        let image = try render(center)
        let normalized = try XCTUnwrap(image.converting(to: .sRGB, renderingIntent: .default))
        let scale = CGFloat(normalized.pixelsWide) / 640
        var whitePixels = 0
        for y in 0..<normalized.pixelsHigh {
            for x in 0..<normalized.pixelsWide {
                let color = try XCTUnwrap(normalized.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                if color.alphaComponent > 0.5 && color.redComponent > 0.7 &&
                    color.greenComponent > 0.7 && color.blueComponent > 0.7 {
                    whitePixels += 1
                    XCTAssertLessThan(CGFloat(x) / scale, 320 - (185 + 16) / 2)
                }
            }
        }
        XCTAssertGreaterThan(whitePixels, 10)
    }

    func testSecureEntranceMeasuresFinalWidthThenRevealsSidesWithoutScalingContent() throws {
        let center = LiveActivityCenter()
        let registration = try center.register(AnyNotchLiveActivity(
            descriptor: LiveActivityDescriptor(id: LiveActivityID(namespace: "test", name: UUID().uuidString),
                                               surface: .lockScreen),
            leading: { _ in Color.green.frame(width: 44, height: 24) },
            trailing: { _ in Color.green.frame(width: 24, height: 18) }
        ))
        defer { registration.unregister() }
        center.updateSession(locked: true)
        let opening = LockedNotchOpening(reduceMotion: false)
        let closed = try render(center, opening: opening, orderWindow: false)
        // 185 camera + 16 clearance + 28 outer padding; measured sides are
        // already final even while clipped out of the closed reveal frame.
        XCTAssertEqual(opening.measuredWidth, 185 + 16 + 28 + 2 * 44)
        let closedColumns = try visibleColumns(closed)
        let pixelScale = CGFloat(closed.pixelsWide) / 640
        XCTAssertEqual(CGFloat(closedColumns.opaque.count) / pixelScale, 181)
        // At most an antialiased boundary pixel on each side, never an icon.
        XCTAssertLessThanOrEqual(closedColumns.green.count, 2)

        opening.isOpen = true
        let opened = try render(center, opening: opening)
        let ordinary = try render(center)
        XCTAssertEqual(try visibleColumns(opened).opaque, try visibleColumns(ordinary).opaque)
        XCTAssertEqual(try visibleColumns(opened).green, try visibleColumns(ordinary).green)
        XCTAssertEqual(countGreenPixels(opened), countGreenPixels(ordinary))
        XCTAssertEqual(opening.measuredWidth, 317)
        XCTAssertTrue(opening.needsRetraction(safeAreaWidth: 185))
        opening.isOpen = false
        XCTAssertFalse(opening.needsRetraction(safeAreaWidth: 185), "already closed adds no artificial wait")
    }

    func testSecureMeasurementReadinessIncludesZeroWidthSidesAndReduceMotion() throws {
        let center = LiveActivityCenter()
        let registration = try center.register(AnyNotchLiveActivity(
            descriptor: LiveActivityDescriptor(id: LiveActivityID(namespace: "test", name: UUID().uuidString),
                                               surface: .lockScreen),
            leading: { _ in EmptyView() }, trailing: { _ in EmptyView() }
        ))
        defer { registration.unregister() }
        center.updateSession(locked: true)
        for reduceMotion in [false, true] {
            let opening = LockedNotchOpening(reduceMotion: reduceMotion)
            let image = try render(center, opening: opening)
            XCTAssertEqual(opening.isOpen, reduceMotion)
            // Readiness must fire even if measurement leaves the width unchanged,
            // including the second (cached) mount, or the native host never shows.
            XCTAssertEqual(opening.measuredWidth, 193)
            XCTAssertFalse(opening.needsRetraction(safeAreaWidth: 185), "zero-width sides add no artificial wait")
            XCTAssertFalse(try visibleColumns(image).opaque.isEmpty)
        }
    }

    func testSecureCollapsedEndpointMatchesDesktopBaseAndFreshSideHost() throws {
        let center = LiveActivityCenter()
        center.updateSession(locked: true)
        let opening = LockedNotchOpening(reduceMotion: false)
        let secure = try render(center, opening: opening, orderWindow: false)

        func desktopImage(activity: Bool) throws -> NSBitmapImageRep {
            let content = Group {
                if activity {
                    NotchActivityHost(contentID: "fresh-unlock-parity", safeAreaWidth: 185,
                        height: 38, maximumWidth: 612, isExpanded: false, collapsedWidth: 165) {
                        Color.green.frame(width: 44, height: 24)
                    } trailing: {
                        Color.green.frame(width: 24, height: 18)
                    }
                } else {
                    Color.clear.frame(width: 165, height: 38)
                }
            }
            .padding(.horizontal, 14)
            .background(.black)
            .clipShape(NotchShape(topCornerRadius: 6, bottomCornerRadius: 14))
            .frame(width: 640, height: 38, alignment: .top)
            .transaction { $0.disablesAnimations = true }
            let host = DesktopNotchHostingView(rootView: content)
            host.sizingOptions = []
            let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 640, height: 38),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.isOpaque = false
            window.backgroundColor = .clear
            window.contentView = host
            defer { window.contentView = nil; window.close() }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
            host.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            return bitmap
        }
        for activity in [false, true] {
            let desktop = try desktopImage(activity: activity)
            XCTAssertEqual(try visibleColumns(desktop).opaque, try visibleColumns(secure).opaque)
            XCTAssertEqual(countGreenPixels(desktop), 0)
            let desktopPixels = try XCTUnwrap(desktop.converting(to: .sRGB, renderingIntent: .default))
            let securePixels = try XCTUnwrap(secure.converting(to: .sRGB, renderingIntent: .default))
            // Compare the entire silhouette, not PNG metadata or fractional
            // antialias coverage from Color versus the host's transparent stack.
            for y in 0..<desktopPixels.pixelsHigh {
                for x in 0..<desktopPixels.pixelsWide {
                    let a = try XCTUnwrap(desktopPixels.colorAt(x: x, y: y)).alphaComponent
                    let b = try XCTUnwrap(securePixels.colorAt(x: x, y: y)).alphaComponent
                    XCTAssertEqual(a > 0.5, b > 0.5,
                        "outline mismatch at \(x),\(y), activity: \(activity)")
                }
            }
        }
    }

    func testExternalIdleUnlockUsesDesktopIdleHeightWithoutConstructingDesktopProviders() throws {
        let center = LiveActivityCenter()
        center.updateSession(locked: true)
        let retirement = LockedNotchRetirement()
        retirement.capture(nil, center: center)
        retirement.begin()
        center.updateSession(locked: false)
        let opening = LockedNotchOpening(reduceMotion: false)
        opening.isRetiring = true
        let image = try render(center, opening: opening, orderWindow: false,
                               retirement: retirement, desktopIdleHeight: 11)
        let normalized = try XCTUnwrap(image.converting(to: .sRGB, renderingIntent: .default))
        let scale = CGFloat(image.pixelsWide) / 640
        var lowestOpaqueRow = 0
        for y in 0..<normalized.pixelsHigh {
            if try XCTUnwrap(normalized.colorAt(x: normalized.pixelsWide / 2, y: y)).alphaComponent > 0.5 {
                lowestOpaqueRow = y
            }
        }
        XCTAssertEqual(CGFloat(lowestOpaqueRow + 1) / scale, 11, accuracy: 1 / scale)
    }

    func testNativeDesktopDetachCancelsOnlyItsOwnPendingEntrance() {
        _ = NSApplication.shared
        let outgoing = DesktopNotchEntrance(enabled: true)
        let independent = DesktopNotchEntrance(enabled: true)
        let host = DesktopNotchHostingView(rootView: Color.clear.frame(width: 640, height: 38))
        host.entrance = outgoing
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 640, height: 38),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.contentView = nil
        window.close()
        XCTAssertFalse(outgoing.begin(), "native detach rejects queued layout before SwiftUI disappearance")
        outgoing.complete(pointerInside: false)
        XCTAssertFalse(outgoing.allowsHover(inside: true))
        XCTAssertTrue(independent.begin(), "another display's fresh host remains authorized")
    }

    func testDesktopEntranceIsOnceOnlyAndHoverRequiresRealDeparture() {
        let entrance = DesktopNotchEntrance(enabled: true)
        XCTAssertFalse(entrance.sidesExpanded)
        XCTAssertFalse(entrance.allowsHover(inside: true))
        XCTAssertTrue(entrance.begin())
        XCTAssertTrue(entrance.sidesExpanded)
        XCTAssertFalse(entrance.begin(), "repeated layouts cannot replay entry")
        XCTAssertFalse(entrance.allowsHover(inside: false))
        XCTAssertFalse(entrance.allowsHover(inside: true), "no hover open through entrance")
        entrance.complete(pointerInside: true)
        XCTAssertFalse(entrance.allowsHover(inside: true), "stationary pointer must leave first")
        XCTAssertTrue(entrance.allowsHover(inside: false))
        XCTAssertTrue(entrance.allowsHover(inside: true), "normal subsequent hover is restored")

        let cancelled = DesktopNotchEntrance(enabled: true)
        cancelled.cancel()
        XCTAssertFalse(cancelled.begin(), "queued layout work after relock/detach is inert")
        cancelled.complete(pointerInside: false)
        XCTAssertFalse(cancelled.allowsHover(inside: true))
        XCTAssertFalse(cancelled.sidesExpanded)
        let replacement = DesktopNotchEntrance(enabled: true)
        XCTAssertTrue(replacement.begin(), "old-host cancellation does not poison a fresh host")
        replacement.complete(pointerInside: false)
        XCTAssertTrue(replacement.allowsHover(inside: true))

        let immediate = DesktopNotchEntrance(enabled: false)
        XCTAssertTrue(immediate.sidesExpanded, "ordinary/Off/Reduce Motion hosts start normal")
        XCTAssertFalse(immediate.begin())
        XCTAssertTrue(immediate.allowsHover(inside: true))

        let interrupted = DesktopNotchEntrance(enabled: true)
        XCTAssertTrue(interrupted.begin())
        interrupted.finishImmediately(pointerInside: true)
        interrupted.complete(pointerInside: false) // stale spring completion
        XCTAssertFalse(interrupted.allowsHover(inside: true))
        XCTAssertTrue(interrupted.allowsHover(inside: false))
        XCTAssertTrue(interrupted.allowsHover(inside: true))
        XCTAssertTrue(interrupted.sidesExpanded)
        XCTAssertFalse(interrupted.begin())
    }

    func testDirectDesktopHostKeepsNormalClosedActivityLayoutAndPixels() throws {
        _ = NSApplication.shared
        func renderDesktop(regionalInput: Bool) throws -> (NSBitmapImageRep, CGFloat) {
            var measuredWidth: CGFloat = 0
            let renderer = VStack(spacing: 0) {
                NotchActivityHost(contentID: "desktop-parity", safeAreaWidth: 185,
                                  height: 38, maximumWidth: 616, clearance: 8,
                                  onWidthChange: { measuredWidth = $0 }) {
                    Color.green.frame(width: 44, height: 24)
                } trailing: {
                    Color.green.frame(width: 24, height: 18)
                }
                .padding(.horizontal, 12)
                .background(.black)
                // The direct desktop host must preserve ordinary chin layout.
                Color.black.opacity(0.01).frame(width: 340, height: 16)
            }.fixedSize()
            let view = renderer.frame(width: 640, height: 90, alignment: .top)
                .transaction { $0.disablesAnimations = true }
            let host: NSHostingView = regionalInput
                ? DesktopNotchHostingView(rootView: view) : NSHostingView(rootView: view)
            host.sizingOptions = []
            let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 640, height: 90),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.isOpaque = false
            window.backgroundColor = .clear
            window.contentView = host
            defer { window.contentView = nil; window.close() }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
            host.layoutSubtreeIfNeeded()
            let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: image)
            return (image, measuredWidth)
        }
        let normal = try renderDesktop(regionalInput: false)
        let direct = try renderDesktop(regionalInput: true)
        XCTAssertEqual(normal.1, 289)
        XCTAssertEqual(direct.1, normal.1)
        XCTAssertGreaterThan(countGreenPixels(normal.0), 0)
        XCTAssertEqual(direct.0.representation(using: .png, properties: [:]),
                       normal.0.representation(using: .png, properties: [:]))
    }

    func testDirectDesktopHostLeavesTransitionOverflowOffboundsAndShadowsUnclipped() throws {
        _ = NSApplication.shared
        let ledger = RetirementMountLedger()
        // Model an inner spring that is still workspace-sized after its outer
        // layout has already reached the closed proposal. Also include pixels
        // displaced beyond that proposal and a shadow beyond the child itself.
        let renderer = ZStack {
            Color.green.frame(width: 300, height: 130)
                .shadow(color: .black, radius: 8, x: 12, y: 10)
            Color.red.frame(width: 30, height: 24).offset(x: 190, y: 70)
            RetirementNativeRegion(ledger: ledger).frame(width: 44, height: 24)
        }
        .frame(width: 140, height: 38)
        func image<V: View>(_ view: V) throws -> NSBitmapImageRep {
            let host = NSHostingView(rootView: view.frame(width: 640, height: 260))
            host.sizingOptions = []
            let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 640, height: 260),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.isOpaque = false
            window.backgroundColor = .clear
            window.contentView = host
            defer { window.contentView = nil; window.close() }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
            host.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            return bitmap
        }
        let ordinary = try image(renderer)
        let host = DesktopNotchHostingView(rootView: renderer.frame(width: 640, height: 260))
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 640, height: 260),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        func snapshot() throws -> Data? {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
            host.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            return bitmap.representation(using: .png, properties: [:])
        }
        let expected = ordinary.representation(using: .png, properties: [:])
        XCTAssertEqual(try snapshot(), expected, "ordinary desktop must not have a finite outer clip")
        let mounts = ledger.mounts
        let controller = ledger.controller
        host.inputEnabled = false
        XCTAssertEqual(try snapshot(), expected)
        host.inputEnabled = true
        XCTAssertEqual(try snapshot(), expected, "regional input policy must not modify the renderer")
        XCTAssertEqual(ledger.mounts, mounts, "input changes must not remount native content")
        XCTAssertTrue(ledger.controller === controller)
    }

    private func render(_ center: LiveActivityCenter, isEnabled: Bool = true,
                        opening: LockedNotchOpening? = nil, orderWindow: Bool = true,
                        evidenceName: String? = nil, retirement: LockedNotchRetirement? = nil,
                        desktopIdleHeight: CGFloat? = nil) throws -> NSBitmapImageRep {
        _ = NSApplication.shared
        let content = LockedLiveActivityView(center: center, displayID: "display", safeAreaWidth: 185,
                                             height: 38, maximumWidth: 640, isEnabled: isEnabled,
                                             retirement: retirement, desktopIdleHeight: desktopIdleHeight,
                                             onLayoutReady: { opening?.measuredWidth = $0 })
        let view = Group {
            if let opening {
                LockedNotchOpeningView(opening: opening, content: content)
            } else {
                content
            }
        }
            .frame(width: 640, height: 38)
            .transaction { $0.disablesAnimations = true }
        let hostingView = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 640, height: 38),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentView = hostingView
        if orderWindow { window.orderBack(nil) }
        defer { window.orderOut(nil); window.close() }
        // The shared host measures its two sides through native layout preferences.
        // ImageRenderer does not run that AppKit layout cycle.
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.4))
        hostingView.layoutSubtreeIfNeeded()
        let image = try XCTUnwrap(hostingView.bitmapImageRepForCachingDisplay(in: hostingView.bounds))
        hostingView.cacheDisplay(in: hostingView.bounds, to: image)
        if let directory = ProcessInfo.processInfo.environment["BN_LOCKED_ACTIVITY_RENDER_DIRECTORY"],
           let png = image.representation(using: .png, properties: [:]) {
            let root = URL(fileURLWithPath: directory, isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let state = center.session
            let name = evidenceName ?? "locked-\(state.isLocked)-awake-\(state.isAwake)-active-\(state.isSessionActive)"
            try png.write(to: root.appendingPathComponent("\(name).png"))
        }
        return image
    }

    private func visibleColumns(_ image: NSBitmapImageRep) throws -> (opaque: [Int], green: [Int]) {
        let normalized = try XCTUnwrap(image.converting(to: .sRGB, renderingIntent: .default))
        var opaque: [Int] = []
        var green: [Int] = []
        var pixel = [Int](repeating: 0, count: normalized.samplesPerPixel)
        let scale = CGFloat((1 << normalized.bitsPerSample) - 1)
        for x in 0..<normalized.pixelsWide {
            normalized.getPixel(&pixel, atX: x, y: normalized.pixelsHigh / 2)
            guard !normalized.hasAlpha || CGFloat(pixel[3]) / scale > 0.5 else { continue }
            opaque.append(x)
            if CGFloat(pixel[1]) / scale > 0.4 && CGFloat(pixel[0]) / scale < 0.2 { green.append(x) }
        }
        return (opaque, green)
    }

    private func countGreenPixels(_ image: NSBitmapImageRep) -> Int {
        // Native caches inherit the display profile. Normalize the bitmap,
        // rather than colorAt(), which can label Display P3 bytes as generic RGB.
        guard let normalized = image.converting(to: .sRGB, renderingIntent: .default) else {
            XCTFail("Could not normalize native render to sRGB")
            return 0
        }
        var count = 0
        var pixel = [Int](repeating: 0, count: normalized.samplesPerPixel)
        let scale = CGFloat((1 << normalized.bitsPerSample) - 1)
        for y in stride(from: 0, to: normalized.pixelsHigh, by: 2) {
            for x in stride(from: 0, to: normalized.pixelsWide, by: 2) {
                normalized.getPixel(&pixel, atX: x, y: y)
                if CGFloat(pixel[1]) / scale > 0.4 && CGFloat(pixel[0]) / scale < 0.2 &&
                    (!normalized.hasAlpha || CGFloat(pixel[3]) / scale > 0.5) { count += 1 }
            }
        }
        return count
    }
}
