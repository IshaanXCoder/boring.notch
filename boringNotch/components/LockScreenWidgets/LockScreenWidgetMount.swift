// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Harsh Vardhan Goswami (@theboringhumane).
// Attribution applies to the extension platform contributions.

import AppKit
import SwiftUI

/// Preview scaling belongs outside this full-size native host. Identity changes
/// deliberately recreate controllers; measurement and observation never do.
struct LockScreenWidgetContent: View {
    let identity: LockScreenWidgetMountID
    let registry: LockScreenWidgetRegistry

    var body: some View {
        LockScreenWidgetNativeContent(identity: identity, registry: registry)
            .id(identity)
            .allowsHitTesting(false)
            .frame(width: identity.context.contentSize.width, height: identity.context.contentSize.height)
    }
}

private struct LockScreenWidgetNativeContent: NSViewControllerRepresentable {
    let identity: LockScreenWidgetMountID
    let registry: LockScreenWidgetRegistry

    func makeNSViewController(context: Context) -> LockScreenWidgetContainer { registry.mount(identity) }
    func updateNSViewController(_ controller: LockScreenWidgetContainer, context: Context) {}
    static func dismantleNSViewController(_ controller: LockScreenWidgetContainer, coordinator: ()) {
        controller.unmount()
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsViewController: LockScreenWidgetContainer,
                      context: Context) -> CGSize? {
        CGSize(width: identity.context.contentSize.width, height: identity.context.contentSize.height)
    }
}

/// Native content is passive; the outer host owns arrangement gestures.
private final class PassiveLockScreenWidgetView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Registry tracks this host weakly; the mounted host exclusively owns its child.
/// A NULL result is stable until an explicit remount/retry, never a busy loop.
final class LockScreenWidgetContainer: NSViewController {
    private(set) var content: NSViewController?
    private let size: LockScreenWidgetContext.ContentSize
    private let preview: Bool
    private var placeholder: NSTextField?
    private let boundary = PassiveLockScreenWidgetView()
    private var cancelled = false

    init(size: LockScreenWidgetContext.ContentSize, preview: Bool) {
        self.size = size
        self.preview = preview
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { nil }

    override func loadView() {
        view = PassiveLockScreenWidgetView(frame: NSRect(x: 0, y: 0, width: size.width, height: size.height))
        view.wantsLayer = true
        view.layer?.masksToBounds = true
        boundary.frame = view.bounds
        boundary.wantsLayer = true
        boundary.layer?.masksToBounds = true
        view.addSubview(boundary)
        if preview {
            let label = NSTextField(labelWithString: "Content unavailable")
            label.textColor = .systemYellow
            label.toolTip = "Provider returned no native content. Saved placement is retained."
            label.setAccessibilityLabel("Content unavailable: provider returned no native content")
            label.alignment = .center
            label.frame = view.bounds
            label.autoresizingMask = [.width, .height]
            boundary.addSubview(label)
            placeholder = label
        }
    }

    func install(_ controller: NSViewController?) {
        guard !cancelled else { return }
        loadViewIfNeeded()
        guard !cancelled, let controller else { return }
        content = controller
        // Loading, containment and insertion can all synchronously withdraw the provider.
        // Keep the pending owner visible to unmount, and never resume a cancelled install.
        defer {
            if cancelled {
                if controller.isViewLoaded { controller.view.removeFromSuperview() }
                controller.removeFromParent()
            }
        }
        let nativeView = controller.view
        guard !cancelled else { return }
        addChild(controller)
        guard !cancelled else { return }
        nativeView.frame = NSRect(x: 0, y: 0, width: size.width, height: size.height)
        guard !cancelled else { return }
        placeholder?.removeFromSuperview()
        placeholder = nil
        boundary.addSubview(nativeView)
        guard !cancelled else { return }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        // Preferred/intrinsic size and enclosing preview layout cannot enlarge content.
        boundary.frame = NSRect(x: 0, y: 0, width: size.width, height: size.height)
        content?.view.frame = boundary.bounds
    }

    func unmount() {
        cancelled = true
        let controller = content
        content = nil
        // Do not recursively load a view while its loadView callback is withdrawing us.
        if controller?.isViewLoaded == true { controller?.view.removeFromSuperview() }
        controller?.removeFromParent()
    }
}
