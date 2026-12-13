// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Harsh Vardhan Goswami (@theboringhumane).
// Attribution applies to the extension platform contributions.

import AppKit

/// Owns input-disabled retiring hosts. Withdrawal precedes animation/scheduling;
/// cancellation drains ownership before native teardown can reenter.
@MainActor
final class PassiveNotchHandoffs {
    private var pending: [UUID: () -> Void] = [:]
    private var displays: [UUID: String] = [:]

    func isRetiring(on displayID: String) -> Bool {
        displays.values.contains(displayID)
    }

    static func disableDesktopInput(in window: NSWindow, revokeInput: () -> Void) {
        window.ignoresMouseEvents = true
        revokeInput()
        window.makeFirstResponder(nil)
        window.resignKey()
        withdrawChildren(of: window)
    }

    private static func withdrawChildren(of window: NSWindow) {
        for child in window.childWindows ?? [] {
            child.ignoresMouseEvents = true
            withdrawChildren(of: child)
            child.makeFirstResponder(nil)
            child.resignKey()
            child.sheetParent?.endSheet(child)
            child.parent?.removeChildWindow(child)
            child.orderOut(nil)
            child.contentView = nil
            child.close()
        }
    }

    /// Callers withdraw input before starting. `finish` runs while the display
    /// still reports retiring; `didFinish` runs after it is released.
    func start(displayID: String? = nil, cancel: @escaping () -> Void,
               schedule: (@escaping () -> Void) -> Void,
               finish: @escaping () -> Void, didFinish: @escaping () -> Void = {}) {
        let token = UUID()
        pending[token] = cancel
        displays[token] = displayID
        schedule { [weak self] in
            guard let self, self.pending.removeValue(forKey: token) != nil else { return }
            finish()
            self.displays.removeValue(forKey: token)
            didFinish()
        }
    }

    func cancelAll() {
        let cancellations = Array(pending.values)
        pending.removeAll()
        displays.removeAll()
        cancellations.forEach { $0() }
    }
}

/// Per-display secure retirement gate. Release only after native teardown;
/// desktop restoration then uses the ordinary creation and input policy.
/// Stale completions are rejected by the caller's transaction and window identity.
struct ReverseNotchHandoffs {
    private var displays = Set<String>()
    private(set) var isPreparing = false
    var isPending: Bool { isPreparing || !displays.isEmpty }

    mutating func begin(secureDisplays: [String]) {
        displays = Set(secureDisplays)
        isPreparing = true
    }

    func canRestoreDesktop(on display: String) -> Bool { !isPreparing && !displays.contains(display) }
    mutating func finishPreparation() { isPreparing = false }

    @discardableResult
    mutating func releaseSecure(on display: String) -> Bool {
        displays.remove(display) != nil
    }

    mutating func cancelAll() {
        displays.removeAll()
        isPreparing = false
    }
}

/// Top-notch lifecycle authority, independent of per-window presentation epochs.
/// Begin before native cleanup; reauthorize after every potentially reentrant step.
struct LockedNotchPresentationState {
    private var transaction = UUID()
    private(set) var isScreenLocked = false
    private(set) var isHostingActive = false
    // @Published emits before its stored property changes. The emitted session,
    // not the center's previous stored value, authorizes reentrant reconciliation.
    var session = LiveActivitySessionState()

    mutating func beginTransition(locked: Bool) -> UUID {
        transaction = UUID()
        isScreenLocked = locked
        isHostingActive = false
        return transaction
    }

    var currentTransaction: UUID { transaction }

    func isCurrent(_ token: UUID) -> Bool { transaction == token }

    mutating func activateLockedHosting(for token: UUID) {
        guard isCurrent(token), isScreenLocked else { return }
        isHostingActive = true
    }

    func needsDesktopRecovery(hostsHaveContent: [Bool], pendingUnlock: Bool = false) -> Bool {
        !pendingUnlock && !isScreenLocked && !session.isLocked && session.isAwake && session.isSessionActive &&
            hostsHaveContent.contains(false)
    }

    var canPresentLockedWindows: Bool {
        isScreenLocked && isHostingActive && session.canPresentOnLockScreen
    }
}
