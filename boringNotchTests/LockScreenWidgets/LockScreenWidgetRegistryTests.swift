// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Harsh Vardhan Goswami (@theboringhumane).
// Attribution applies to the extension platform contributions.

import AppKit
import Combine
import SwiftUI
import XCTest
@testable import boringNotch

@MainActor
final class LockScreenWidgetRegistryTests: XCTestCase {
    private final class Provider: LockScreenWidgetProvider {
        var calls = 0
        var unavailable = false
        var onCreate: (() -> Void)?
        var makeController: (() -> NSViewController)?
        func lockScreenWidgetController(id: String, context: LockScreenWidgetContext,
                                        expected: LockScreenWidgetDescriptor) -> NSViewController? {
            calls += 1
            onCreate?()
            guard !unavailable else { return nil }
            if let makeController { return makeController() }
            let controller = NSViewController()
            controller.view = NSView()
            return controller
        }
    }
    private final class LoadingController: NSViewController {
        var onLoad: (() -> Void)?
        override func loadView() {
            onLoad?()
            view = NSView()
        }
    }

    private func snapshot(title: String = "Test", width: Double = 200,
                          variantID: String = "small") -> LockScreenWidgetSnapshot {
        LockScreenWidgetSnapshot(lockScreenWidgets: [
            LockScreenWidgetDescriptor(id: "test", title: title, variants: [
                LockScreenWidgetVariant(id: variantID, title: title, width: width, height: 80)
            ])
        ])
    }
    private func context(width: Double = 200, display: String? = nil,
                         purpose: LockScreenWidgetContext.Purpose = .preview,
                         appearance: LockScreenWidgetAppearance = .default) -> LockScreenWidgetContext {
        LockScreenWidgetContext(variantID: "small", purpose: purpose, displayID: display,
                                contentSize: .init(width: width, height: 80), appearance: appearance)
    }
    private let id = LockScreenWidgetIdentity(providerID: "extension.test", widgetID: "test")

    func testFreshControllersTitlePreservationAndSynchronousRelease() throws {
        weak var child: NSViewController?
        try autoreleasepool {
            let registry = LockScreenWidgetRegistry(), provider = Provider()
            registry.replace(providerID: id.providerID, snapshot: snapshot(), source: provider)
            let identity = try XCTUnwrap(registry.mountIdentity(for: id, context: context()))
            let first = registry.mount(identity), second = registry.mount(identity)
            child = first.content
            XCTAssertNotNil(child)
            XCTAssertFalse(first.content === second.content)
            XCTAssertEqual(first.content?.view.frame.size, CGSize(width: 200, height: 80))
            XCTAssertEqual(first.view.layer?.masksToBounds, true)
            first.view.frame.size = CGSize(width: 800, height: 600)
            first.viewDidLayout()
            XCTAssertEqual(child?.view.superview?.frame.size, CGSize(width: 200, height: 80))
            XCTAssertEqual(child?.view.superview?.layer?.masksToBounds, true)
            registry.replace(providerID: id.providerID, snapshot: snapshot(title: "Renamed"), source: provider)
            XCTAssertEqual(registry.mountIdentity(for: id, context: context()), identity)
            XCTAssertTrue(first.content === child)
            registry.remove(providerID: id.providerID)
            XCTAssertNil(first.content)
            XCTAssertNil(second.content)
            XCTAssertNil(child?.parent)
            XCTAssertNil(child?.view.superview)
            XCTAssertNil(registry.mount(identity).content)
            XCTAssertEqual(provider.calls, 2)
        }
        XCTAssertNil(child)
    }

    func testQualifiedSourcesReplacementInvalidAndEmptyWithdrawal() throws {
        let registry = LockScreenWidgetRegistry(), provider = Provider(), other = Provider()
        registry.replace(providerID: id.providerID, snapshot: snapshot(), source: provider)
        registry.replace(providerID: "builtin.test", snapshot: snapshot(), source: other)
        XCTAssertEqual(registry.offerings.count, 2)
        let identity = try XCTUnwrap(registry.mountIdentity(for: id, context: context()))
        let host = registry.mount(identity)
        registry.replace(providerID: id.providerID, snapshot: snapshot(), source: other)
        XCTAssertNil(host.content)
        XCTAssertNotEqual(registry.mountIdentity(for: id, context: context()), identity)
        XCTAssertNil(registry.mount(identity).content)
        registry.replace(providerID: id.providerID, snapshot: snapshot(width: 0), source: other)
        XCTAssertEqual(registry.offerings.map(\.id.providerID), ["builtin.test"])
        registry.replace(providerID: "builtin.test", snapshot: .init(lockScreenWidgets: []), source: other)
        XCTAssertTrue(registry.offerings.isEmpty)
    }

    func testDimensionsContextAndAppearanceChangeMountIdentity() throws {
        let registry = LockScreenWidgetRegistry(), provider = Provider()
        registry.replace(providerID: id.providerID, snapshot: snapshot(), source: provider)
        let identity = try XCTUnwrap(registry.mountIdentity(for: id, context: context()))
        let host = registry.mount(identity)
        var appearance = LockScreenWidgetAppearance.default
        appearance.material = .clear
        let changed = try XCTUnwrap(registry.mountIdentity(for: id, context: context(appearance: appearance)))
        XCTAssertNotEqual(identity, changed)
        XCTAssertFalse(host.content === registry.mount(changed).content)
        let display = UUID().uuidString
        XCTAssertNotEqual(identity, registry.mountIdentity(for: id, context: context(display: display)))
        XCTAssertNotEqual(identity, registry.mountIdentity(for: id, context: context(display: display, purpose: .lockScreen)))
        XCTAssertNil(registry.mountIdentity(for: id, context: context(purpose: .lockScreen)))
        registry.replace(providerID: id.providerID, snapshot: snapshot(width: 220), source: provider)
        XCTAssertNil(host.content)
        XCTAssertNil(registry.mountIdentity(for: id, context: context()))
        XCTAssertNotEqual(identity.generation,
                          registry.mountIdentity(for: id, context: context(width: 220))?.generation)
    }

    func testNamedGlassVariantOnlyChangesMountIdentityForBothPurposes() throws {
        let registry = LockScreenWidgetRegistry(), provider = Provider()
        registry.replace(providerID: id.providerID, snapshot: snapshot(), source: provider)
        for purpose in [LockScreenWidgetContext.Purpose.preview, .lockScreen] {
            let display = purpose == .lockScreen ? UUID().uuidString : nil
            var appearance = LockScreenWidgetAppearance(material: .liquidGlass, tint: LockScreenWidgetAppearance.default.tint,
                                                       liquidGlassVariant: 5)
            let first = try XCTUnwrap(registry.mountIdentity(for: id,
                context: context(display: display, purpose: purpose, appearance: appearance)))
            let host = registry.mount(first)
            appearance.liquidGlassVariant = 19
            let second = try XCTUnwrap(registry.mountIdentity(for: id,
                context: context(display: display, purpose: purpose, appearance: appearance)))
            XCTAssertNotEqual(first, second)
            XCTAssertEqual(first.generation, second.generation)
            XCTAssertFalse(host.content === registry.mount(second).content)
        }
    }

    func testVariantReplacementRetiresOldMount() throws {
        let registry = LockScreenWidgetRegistry(), provider = Provider()
        registry.replace(providerID: id.providerID, snapshot: snapshot(), source: provider)
        let identity = try XCTUnwrap(registry.mountIdentity(for: id, context: context()))
        let host = registry.mount(identity)
        registry.replace(providerID: id.providerID, snapshot: snapshot(variantID: "large"), source: provider)
        XCTAssertNil(host.content)
        XCTAssertNil(registry.mount(identity).content)
        let nextContext = LockScreenWidgetContext(variantID: "large", purpose: .preview, displayID: nil,
                                                 contentSize: .init(width: 200, height: 80), appearance: .default)
        let next = try XCTUnwrap(registry.mountIdentity(for: id, context: nextContext))
        XCTAssertNotEqual(identity, next)
        XCTAssertNotNil(registry.mount(next).content)
    }

    func testSwiftUIHostUsesDeliberateIdentityAndNoLayoutRetry() throws {
        let registry = LockScreenWidgetRegistry(), provider = Provider()
        registry.replace(providerID: id.providerID, snapshot: snapshot(), source: provider)
        let identity = try XCTUnwrap(registry.mountIdentity(for: id, context: context()))
        let host = NSHostingView(rootView: AnyView(EmptyView()))
        let panel = NSPanel(contentRect: CGRect(x: -10000, y: -10000, width: 400, height: 160),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.contentView = host
        defer { panel.contentView = nil; panel.close() }
        func root(_ identity: LockScreenWidgetMountID) -> AnyView {
            AnyView(LockScreenWidgetContent(identity: identity, registry: registry).scaleEffect(0.5))
        }
        func settle() {
            for _ in 0..<4 {
                autoreleasepool {
                    host.layoutSubtreeIfNeeded()
                    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
                }
            }
        }
        host.rootView = root(identity)
        settle()
        XCTAssertEqual(provider.calls, 1)
        _ = host.fittingSize
        host.rootView = root(identity)
        settle()
        XCTAssertEqual(provider.calls, 1)
        var appearance = LockScreenWidgetAppearance.default
        appearance.material = .solid
        let changed = try XCTUnwrap(registry.mountIdentity(for: id, context: context(appearance: appearance)))
        host.rootView = root(changed)
        settle()
        XCTAssertEqual(provider.calls, 2)
        registry.remove(providerID: id.providerID)
        // Even before SwiftUI observes withdrawal, stale callbacks cannot create content.
        host.rootView = root(identity)
        settle()
        XCTAssertEqual(provider.calls, 2)
        host.rootView = AnyView(EmptyView())
        settle()
    }

    func testLoadViewWithdrawalAndReplacementLeaveNoStaleNativeContent() throws {
        for replacement in [false, true] {
            let registry = LockScreenWidgetRegistry(), provider = Provider(), next = Provider()
            let controller = LoadingController()
            controller.onLoad = {
                if replacement {
                    registry.replace(providerID: self.id.providerID, snapshot: self.snapshot(), source: next)
                } else {
                    registry.remove(providerID: self.id.providerID)
                }
            }
            provider.makeController = { controller }
            registry.replace(providerID: id.providerID, snapshot: snapshot(), source: provider)
            let identity = try XCTUnwrap(registry.mountIdentity(for: id, context: context()))
            let host = registry.mount(identity)
            XCTAssertTrue(controller.isViewLoaded)
            XCTAssertNil(host.content)
            XCTAssertTrue(host.children.isEmpty)
            XCTAssertNil(controller.parent)
            XCTAssertNil(controller.view.superview)
            XCTAssertNil(registry.mount(identity).content)
            XCTAssertEqual(provider.calls, 1)
            if replacement {
                let fresh = try XCTUnwrap(registry.mountIdentity(for: id, context: context()))
                XCTAssertNotEqual(fresh, identity)
                XCTAssertNotNil(registry.mount(fresh).content)
                XCTAssertEqual(next.calls, 1)
            } else {
                XCTAssertTrue(registry.offerings.isEmpty)
            }
        }
    }

    func testSameMetadataSourceReplacementPublishesGenerationChange() throws {
        let registry = LockScreenWidgetRegistry(), provider = Provider(), replacement = Provider()
        registry.replace(providerID: id.providerID, snapshot: snapshot(), source: provider)
        let before = registry.offerings
        var notifications = 0
        let observation = registry.objectWillChange.sink { notifications += 1 }
        defer { observation.cancel() }
        registry.replace(providerID: id.providerID, snapshot: snapshot(), source: provider)
        XCTAssertEqual(notifications, 0)
        registry.replace(providerID: id.providerID, snapshot: snapshot(), source: replacement)
        XCTAssertEqual(notifications, 1)
        XCTAssertEqual(registry.offerings.first?.descriptor, before.first?.descriptor)
        XCTAssertNotEqual(registry.offerings, before)
        XCTAssertNotEqual(registry.offerings.first?.generations, before.first?.generations)
    }

    func testNativeButtonIsUnreachableForPreviewAndLockScreenHitTesting() throws {
        for purpose in [LockScreenWidgetContext.Purpose.preview, .lockScreen] {
            let registry = LockScreenWidgetRegistry(), provider = Provider()
            let button = NSButton(frame: NSRect(x: 0, y: 0, width: 200, height: 80))
            provider.makeController = {
                let controller = NSViewController()
                controller.view = button
                return controller
            }
            registry.replace(providerID: id.providerID, snapshot: snapshot(), source: provider)
            let identity = try XCTUnwrap(registry.mountIdentity(
                for: id, context: context(display: purpose == .lockScreen ? UUID().uuidString : nil,
                                         purpose: purpose)))
            let host = registry.mount(identity)
            XCTAssertTrue(host.content?.view === button)
            let parent = NSView(frame: host.view.frame)
            parent.addSubview(host.view)
            let point = NSPoint(x: 40, y: 40)
            XCTAssertTrue(button.hitTest(point) === button)
            XCTAssertNil(button.superview?.hitTest(point))
            XCTAssertNil(host.view.hitTest(point))
            XCTAssertTrue(parent.hitTest(point) === parent)
        }
    }

    func testExplicitBuiltInMousePolicyIsSecureOnlyAndRevokesStaleAuthorization() throws {
        let registry = LockScreenWidgetRegistry(), provider = Provider()
        provider.makeController = {
            let controller = NSViewController()
            controller.view = NSButton(frame: NSRect(x: 0, y: 0, width: 200, height: 80))
            return controller
        }
        let secureContext = context(display: UUID().uuidString, purpose: .lockScreen)
        registry.replace(providerID: id.providerID, snapshot: snapshot(), source: provider,
                         allowsSecureMouseButtons: true)
        let secureID = try XCTUnwrap(registry.mountIdentity(for: id, context: secureContext))
        let previewID = try XCTUnwrap(registry.mountIdentity(for: id, context: context()))
        let secure = registry.mount(secureID), preview = registry.mount(previewID)
        XCTAssertTrue(secure.allowsSecureMouseButtons)
        XCTAssertFalse(preview.allowsSecureMouseButtons)
        XCTAssertNotNil(secure.view.hitTest(NSPoint(x: 40, y: 40)) as? NSButton)
        XCTAssertNil(preview.view.hitTest(NSPoint(x: 40, y: 40)))
        XCTAssertFalse(secure.view.mouseDownCanMoveWindow)
        XCTAssertFalse(secure.view.acceptsFirstResponder)
        XCTAssertTrue(secure.view.acceptsFirstMouse(for: nil))
        registry.replace(providerID: id.providerID, snapshot: snapshot(), source: provider)
        XCTAssertNil(secure.content)
        XCTAssertFalse(secure.allowsSecureMouseButtons)
        XCTAssertNil(secure.view.hitTest(NSPoint(x: 40, y: 40)))
        XCTAssertNotEqual(registry.mountIdentity(for: id, context: secureContext), secureID)
        let stale = registry.mount(secureID)
        XCTAssertNil(stale.content)
        XCTAssertFalse(stale.allowsSecureMouseButtons)
        registry.replace(providerID: id.providerID, snapshot: snapshot(), source: provider,
                         provenance: .extension, allowsSecureMouseButtons: true)
        let extensionID = try XCTUnwrap(registry.mountIdentity(for: id, context: secureContext))
        XCTAssertFalse(extensionID.allowsSecureMouseButtons)
        XCTAssertFalse(registry.mount(extensionID).allowsSecureMouseButtons)
    }

    func testPolicyRevocationDuringFactoryCannotInstallInteractiveContent() throws {
        let registry = LockScreenWidgetRegistry(), provider = Provider()
        registry.replace(providerID: id.providerID, snapshot: snapshot(), source: provider,
                         allowsSecureMouseButtons: true)
        let identity = try XCTUnwrap(registry.mountIdentity(
            for: id, context: context(display: UUID().uuidString, purpose: .lockScreen)))
        provider.onCreate = {
            registry.replace(providerID: self.id.providerID, snapshot: self.snapshot(), source: provider)
        }
        let host = registry.mount(identity)
        XCTAssertNil(host.content)
        XCTAssertFalse(host.allowsSecureMouseButtons)
    }

    func testNullDoesNotBusyRetryAndReentrantWithdrawalRejectsController() throws {
        let registry = LockScreenWidgetRegistry(), provider = Provider()
        provider.unavailable = true
        registry.replace(providerID: id.providerID, snapshot: snapshot(), source: provider)
        let identity = try XCTUnwrap(registry.mountIdentity(for: id, context: context()))
        let host = registry.mount(identity)
        host.loadViewIfNeeded()
        host.view.layoutSubtreeIfNeeded()
        XCTAssertNil(host.content)
        XCTAssertEqual(provider.calls, 1)
        provider.unavailable = false
        let retry = registry.mount(identity)
        XCTAssertNotNil(retry.content)
        provider.onCreate = { registry.remove(providerID: self.id.providerID) }
        XCTAssertNil(registry.mount(identity).content)
        XCTAssertNil(retry.content)
        XCTAssertTrue(registry.offerings.isEmpty)
    }
}
