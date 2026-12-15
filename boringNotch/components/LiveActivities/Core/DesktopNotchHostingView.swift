// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SwiftUI

/// Per-fresh-host unlock state, independent of window input and workspace state.
/// Layout authorizes one side entrance; cancellation makes queued work inert.
@MainActor
final class DesktopNotchEntrance: ObservableObject {
    @Published private(set) var sidesExpanded: Bool
    private(set) var isPending: Bool
    private(set) var isRevealing = false
    private var cancelled = false
    private var waitsForDeparture: Bool

    init(enabled: Bool) {
        sidesExpanded = !enabled
        isPending = enabled
        waitsForDeparture = enabled
    }

    func begin() -> Bool {
        guard isPending, !cancelled else { return false }
        isPending = false
        isRevealing = true
        sidesExpanded = true
        return true
    }

    func complete(pointerInside: Bool) {
        guard !cancelled, isRevealing else { return }
        isRevealing = false
        waitsForDeparture = pointerInside
    }

    func finishImmediately(pointerInside: Bool) {
        guard !cancelled, isPending || isRevealing else { return }
        isPending = false
        isRevealing = false
        sidesExpanded = true
        waitsForDeparture = pointerInside
    }

    func allowsHover(inside: Bool) -> Bool {
        if !inside { waitsForDeparture = false }
        return !cancelled && !isPending && !isRevealing && !waitsForDeparture
    }

    func cancel() {
        cancelled = true
        isPending = false
        isRevealing = false
    }
}

/// Keep the direct hosting root and the full expansion reservation, but never
/// make that reservation an input surface. A nil hitTest alone does not pass a
/// click through to another application's window; WindowServer needs the policy too.
@MainActor
final class DesktopNotchHostingView<Content: View>: NSHostingView<Content> {
    var entrance: DesktopNotchEntrance?
    var onDetach: (() -> Void)?
    weak var inputRegion: NSView? {
        didSet { updateInputPolicy() }
    }
    var inputEnabled = true {
        didSet { updateInputPolicy() }
    }
    private var localMonitor: Any?
    private var globalMonitor: Any?
    private var windowMoveObserver: NSObjectProtocol?

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if window != nil, newWindow == nil {
            onDetach?()
            entrance?.cancel()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopMonitoring()
        guard let window else { return }
        window.acceptsMouseMovedEvents = true
        let refreshPolicy: @MainActor @Sendable () -> Void = { [weak self] in
            self?.updateInputPolicy()
        }
        windowMoveObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification, object: window, queue: .main
        ) { _ in
            MainActor.assumeIsolated { refreshPolicy() }
        }
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged,
                                          .otherMouseDragged, .leftMouseDown, .rightMouseDown]
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            self?.updateInputPolicy()
            return event
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] _ in
            self?.updateInputPolicy()
        }
        updateInputPolicy()
    }

    override func layout() {
        super.layout()
        updateInputPolicy()
    }

    func containsInput(_ point: NSPoint) -> Bool {
        guard inputEnabled, let region = inputRegion, region.window === window,
              !region.isHiddenOrHasHiddenAncestor else { return false }
        return region.bounds.contains(region.convert(point, from: self))
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard containsInput(convert(point, from: superview)) else { return nil }
        return super.hitTest(point)
    }

    func updateInputPolicy(at screenPoint: NSPoint? = nil) {
        guard let window else { return }
        let point = convert(window.convertPoint(fromScreen: screenPoint ?? NSEvent.mouseLocation), from: nil)
        window.ignoresMouseEvents = !containsInput(point)
    }

    private func stopMonitoring() {
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        localMonitor = nil
        globalMonitor = nil
        if let windowMoveObserver { NotificationCenter.default.removeObserver(windowMoveObserver) }
        windowMoveObserver = nil
    }

    // Swift 6.2/6.3's inliner crashes on this isolated generic NSHostingView
    // destructor. Keep teardown isolated and leave rendering fully optimized.
    @_optimize(none)
    isolated deinit {
        stopMonitoring()
    }
}

/// Measured on ContentView's notch/tab/chin stack, before the window-sized frame.
struct DesktopNotchInputRegion: NSViewRepresentable {
    func makeNSView(context: Context) -> RegionView { RegionView() }
    func updateNSView(_ view: RegionView, context: Context) { view.attach() }

    final class RegionView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            attach()
        }
        func attach() {
            // The production root has ContentView plus its environment modifier;
            // use a small protocol rather than depending on that generic type.
            var ancestor = superview
            while let view = ancestor {
                if let host = view as? any DesktopNotchInputHosting {
                    host.setInputRegion(self)
                    return
                }
                ancestor = view.superview
            }
        }
    }
}

@MainActor
protocol DesktopNotchInputHosting: AnyObject {
    var inputEnabled: Bool { get set }
    func setInputRegion(_ view: NSView)
    func updateInputPolicy(at screenPoint: NSPoint?)
    func finishEntrance()
}

extension DesktopNotchHostingView: DesktopNotchInputHosting {
    func setInputRegion(_ view: NSView) { inputRegion = view }

    func finishEntrance() {
        let point = window.map { convert($0.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil) }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            entrance?.finishImmediately(pointerInside: point.map(containsInput) ?? false)
        }
    }
}
