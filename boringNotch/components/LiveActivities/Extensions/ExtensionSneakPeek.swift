// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SwiftUI

/// The existing OSD row is 15pt high, with 4/8pt side insets and a 10pt
/// bottom inset. Width follows the upper content, never native preferred size.
struct LowerSneakPeekLayout {
    static let rowHeight: CGFloat = 15
    static let bottomInset: CGFloat = 10
    static func contentSize(closedWidth: CGFloat, activityWidth: CGFloat, outerInset: CGFloat,
                            windowWidth: CGFloat = 640) -> CGSize {
        let upper = max(closedWidth - 20, activityWidth)
        return CGSize(width: max(0, min(upper, windowWidth - 2 * outerInset) - 12), height: rowHeight)
    }
}

struct LowerSneakPeekRow<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View { content().padding(.bottom, LowerSneakPeekLayout.bottomInset) }
}

struct ExtensionSneakPeekMountID: Hashable {
    let publication: LowerSneakPeekPublication
    let runtime: ObjectIdentifier
    let context: ExtensionSneakPeekLayoutContext
}

/// No factory calls in body or sizeThatFits. The exact-publication resolver is
/// invoked only once by makeNSViewController for each mount identity.
struct ExtensionSneakPeekContent: NSViewControllerRepresentable {
    let identity: ExtensionSneakPeekMountID
    let resolve: () -> NSViewController?

    func makeNSViewController(context: Context) -> ExtensionSneakPeekContainer {
        ExtensionSneakPeekContainer(content: resolve())
    }
    func updateNSViewController(_ controller: ExtensionSneakPeekContainer, context: Context) {}
    static func dismantleNSViewController(_ controller: ExtensionSneakPeekContainer, coordinator: ()) {
        controller.unmount()
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsViewController: ExtensionSneakPeekContainer,
                      context: Context) -> CGSize? {
        CGSize(width: identity.context.contentSize.width, height: identity.context.contentSize.height)
    }
}

final class ExtensionSneakPeekContainer: NSViewController {
    private var content: NSViewController?
    init(content: NSViewController?) {
        self.content = content
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { nil }
    override func loadView() {
        view = ExtensionSneakPeekBoundary(frame: .zero)
        view.wantsLayer = true
        view.layer?.masksToBounds = true
        if let content {
            addChild(content)
            content.view.frame = view.bounds
            content.view.autoresizingMask = [.width, .height]
            view.addSubview(content.view)
        }
    }
    func unmount() {
        content?.view.removeFromSuperview()
        content?.removeFromParent()
        content = nil
    }
    override func viewDidLayout() {
        super.viewDidLayout()
        content?.view.frame = view.bounds
    }
}

/// A non-hit-testing coordinate anchor matching the SwiftUI drop zone. DropInfo
/// locations are top-left local points, not screen or window coordinates.
final class ExtensionSneakPeekDropSourceView: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func isTargeted(at location: CGPoint) -> Bool {
        guard let window else { return false }
        return !ExtensionSneakPeekBoundary.contains(convert(location, to: nil), in: window)
    }
}

struct ExtensionSneakPeekDropSource: NSViewRepresentable {
    let view: ExtensionSneakPeekDropSourceView
    func makeNSView(context: Context) -> ExtensionSneakPeekDropSourceView { view }
    func updateNSView(_ nsView: ExtensionSneakPeekDropSourceView, context: Context) {}
}

/// Both enclosing drop zones recompute effective targeting on every movement,
/// even when a drag never exits the zone between the native row and upper notch.
struct GeneralDropTargetDelegate: DropDelegate {
    @Binding var isTargeted: Bool
    let source: ExtensionSneakPeekDropSourceView
    var onDrop: ((DropInfo) -> Bool)? = nil

    func updateTargeting(at location: CGPoint) {
        isTargeted = source.isTargeted(at: location)
    }
    func dropEntered(info: DropInfo) {
        updateTargeting(at: info.location)
    }
    func dropExited(info: DropInfo) {
        isTargeted = false
    }
    func dropUpdated(info: DropInfo) -> DropProposal? {
        updateTargeting(at: info.location)
        return DropProposal(operation: isTargeted && onDrop != nil ? .copy : .cancel)
    }
    func performDrop(info: DropInfo) -> Bool {
        guard source.isTargeted(at: info.location) else { return false }
        return onDrop?(info) ?? false
    }
}

/// Spatial exclusion shared by whole-notch mouse/scroll/drop handlers. It does
/// not register keyboard eligibility, activate the app, or keep the panel open.
final class ExtensionSneakPeekBoundary: NSView {
    override var isFlipped: Bool { true }
    static func contains(_ point: NSPoint, in window: NSWindow) -> Bool {
        guard let root = window.contentView else { return false }
        func contains(in view: NSView) -> Bool {
            if let boundary = view as? ExtensionSneakPeekBoundary,
               !boundary.isHiddenOrHasHiddenAncestor, boundary.alphaValue > 0,
               boundary.bounds.contains(boundary.convert(point, from: nil)) { return true }
            return view.subviews.contains { contains(in: $0) }
        }
        return contains(in: root)
    }
    static var containsMouse: Bool {
        NSApp.windows.contains { window in
            window.isVisible && contains(window.convertPoint(fromScreen: NSEvent.mouseLocation), in: window)
        }
    }
}
