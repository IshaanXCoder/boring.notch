// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Harsh Vardhan Goswami (@theboringhumane).
// Attribution applies to the extension platform contributions.

import AppKit
import SwiftUI

/// A content-sized region, not the larger invisible window reservation. AppKit
/// exits (including exits caused by layout) are hints; screen-space containment
/// is authoritative. Movement monitoring exists only while the pointer is inside,
/// so a discarded synthetic exit cannot hide a subsequent genuine departure.
@MainActor
final class NotchHoverRegion {
    typealias MovementMonitor = (@escaping () -> Void) -> () -> Void

    private weak var view: NSView?
    private let pointerLocation: () -> NSPoint
    private let monitorMovement: MovementMonitor
    private let isWindowPresented: (NSWindow) -> Bool
    private weak var observedWindow: NSWindow?
    private var windowObservers: [NSObjectProtocol] = []
    private var stopMonitoring: (() -> Void)?
    private var onChange: ((Bool) -> Void)?
    private var lastInside = false
    private var updatePending = false
    private var generation = 0

    init(pointerLocation: @escaping () -> NSPoint = { NSEvent.mouseLocation },
         monitorMovement: MovementMonitor? = nil,
         isWindowPresented: ((NSWindow) -> Bool)? = nil) {
        self.pointerLocation = pointerLocation
        self.monitorMovement = monitorMovement ?? Self.monitorMovement
        self.isWindowPresented = isWindowPresented ?? {
            $0.isVisible && $0.alphaValue > 0 && $0.occlusionState.contains(.visible)
        }
    }

    var containsPointer: Bool {
        guard let view, let window = view.window, isWindowPresented(window),
              !view.isHiddenOrHasHiddenAncestor,
              !view.bounds.isEmpty else { return false }
        let windowPoint = window.convertPoint(fromScreen: pointerLocation())
        return view.bounds.contains(view.convert(windowPoint, from: nil))
    }

    func attach(_ view: NSView, onChange: @escaping (Bool) -> Void) {
        self.view = view
        self.onChange = onChange
        if observedWindow !== view.window { windowChanged() }
        requestUpdate()
    }

    /// Always defer callbacks: tracking-area/layout updates may run during a
    /// SwiftUI view update and must not synchronously mutate its state.
    func requestUpdate() {
        guard !updatePending, view != nil else { return }
        updatePending = true
        let generation = generation
        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == generation else { return }
            self.updatePending = false
            self.reconcile()
        }
    }

    private func reconcile() {
        let inside = containsPointer
        if inside, stopMonitoring == nil {
            let window = view?.window
            let acceptedMovement = window?.acceptsMouseMovedEvents ?? false
            window?.acceptsMouseMovedEvents = true
            let stop = monitorMovement { [weak self] in self?.requestUpdate() }
            stopMonitoring = { [weak window] in
                stop()
                window?.acceptsMouseMovedEvents = acceptedMovement
            }
        } else if !inside {
            stopMonitoring?()
            stopMonitoring = nil
        }
        guard inside != lastInside else { return }
        lastInside = inside
        onChange?(inside)
    }

    func windowChanged() {
        stopMonitoring?()
        stopMonitoring = nil
        removeWindowObservers()
        if let window = view?.window {
            observedWindow = window
            // Occlusion covers ordering/miniaturization; updates also reconcile
            // presentation changes such as alpha without requiring pointer motion.
            for name in [NSWindow.didChangeOcclusionStateNotification,
                         NSWindow.didUpdateNotification, NSWindow.willCloseNotification] {
                windowObservers.append(NotificationCenter.default.addObserver(
                    forName: name, object: window, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.requestUpdate() }
                })
            }
        }
        requestUpdate()
    }

    private func removeWindowObservers() {
        windowObservers.forEach { NotificationCenter.default.removeObserver($0) }
        windowObservers.removeAll()
        observedWindow = nil
    }

    /// Called by representable teardown; window removal also stops monitors
    /// immediately via windowChanged(), including before deferred callbacks run.
    func detach() {
        generation += 1
        updatePending = false
        stopMonitoring?()
        stopMonitoring = nil
        removeWindowObservers()
        view = nil
        onChange = nil
        lastInside = false
    }

    private static func monitorMovement(_ changed: @escaping () -> Void) -> () -> Void {
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        let local = NSEvent.addLocalMonitorForEvents(matching: mask) { event in
            changed()
            return event
        }
        let global = NSEvent.addGlobalMonitorForEvents(matching: mask) { _ in changed() }
        return {
            if let local { NSEvent.removeMonitor(local) }
            if let global { NSEvent.removeMonitor(global) }
        }
    }
}

struct NotchHoverRegionView: NSViewRepresentable {
    let region: NotchHoverRegion
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> TrackingView {
        let view = TrackingView()
        view.region = region
        region.attach(view, onChange: onChange)
        return view
    }

    func updateNSView(_ view: TrackingView, context: Context) {
        region.attach(view, onChange: onChange)
    }

    static func dismantleNSView(_ view: TrackingView, coordinator: ()) {
        view.region?.detach()
        view.region = nil
    }

    final class TrackingView: NSView {
        var region: NotchHoverRegion?
        private var area: NSTrackingArea?

        // A background sensor must not steal clicks, drags, or native tab input.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let area { removeTrackingArea(area) }
            let area = NSTrackingArea(rect: .zero,
                                      options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                      owner: self, userInfo: nil)
            addTrackingArea(area)
            self.area = area
            region?.requestUpdate()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            region?.windowChanged()
        }

        override func mouseEntered(with event: NSEvent) { region?.requestUpdate() }
        override func mouseExited(with event: NSEvent) { region?.requestUpdate() }
    }
}
