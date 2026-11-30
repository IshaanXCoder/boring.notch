import AppKit
import SwiftUI
import XCTest
@testable import boringNotch

private final class OversizedPeekView: NSView {
    override var intrinsicContentSize: NSSize { NSSize(width: 2000, height: 2000) }
}

@MainActor
final class ExtensionSneakPeekHostTests: XCTestCase {
    func testBudgetFollowsUpperNotPreferredSize() {
        XCTAssertEqual(LowerSneakPeekLayout.contentSize(closedWidth: 180, activityWidth: 0, outerInset: 10), CGSize(width: 148, height: 15))
        XCTAssertEqual(LowerSneakPeekLayout.contentSize(closedWidth: 180, activityWidth: 350, outerInset: 10), CGSize(width: 338, height: 15))
        XCTAssertEqual(LowerSneakPeekLayout.contentSize(closedWidth: 180, activityWidth: 900, outerInset: 10), CGSize(width: 608, height: 15))
    }

    func testBaselineImplicitRows() {
        // Reproduces the pre-Stage6 GeometryReader ideal-size behavior without
        // creating native controllers or depending on media/hardware services.
        for width in [160.0, 300.0, 600.0] {
            let music = NSHostingView(rootView: VStack {
                Color.clear.frame(width: width, height: 32)
                HStack { Image(systemName: "music.note"); GeometryReader { _ in Color.clear } }.padding(.bottom, 10)
            }.fixedSize())
            let osd = NSHostingView(rootView: VStack {
                Color.clear.frame(width: width, height: 32)
                HStack(spacing: 14) {
                    Image(systemName: "speaker.wave.2.fill").frame(width: 20, height: 15)
                    GeometryReader { _ in Color.clear }.frame(height: 6)
                }.frame(maxWidth: .infinity, alignment: .leading).imageScale(.large)
                    .padding(.bottom, 10).padding(.leading, 4).padding(.trailing, 8)
            }.fixedSize())
            XCTAssertEqual(music.fittingSize, CGSize(width: width, height: 59))
            XCTAssertEqual(osd.fittingSize, CGSize(width: width, height: 65))
        }
    }

    func testMountIdentityAndSingleFactory() {
        let store = LowerSneakPeekStore()
        let owner = store.register(providerID: "fixture")
        store.publish(owner: owner, sequence: 1, contentID: "peek", displays: ["one"])
        let context = ExtensionSneakPeekLayoutContext(displayID: "one", contentSize: CGSize(width: 148, height: 15))
        let runtime = NSObject()
        let mount = ExtensionSneakPeekMountID(publication: store.publication(for: "one")!, runtime: ObjectIdentifier(runtime), context: context)
        var calls = 0
        weak var released: NSViewController?
        func root(_ id: ExtensionSneakPeekMountID) -> AnyView {
            AnyView(ExtensionSneakPeekContent(identity: id) {
                calls += 1
                let child = NSViewController()
                child.view = NSView()
                released = child
                return child
            }.id(id).frame(width: id.context.contentSize.width, height: id.context.contentSize.height))
        }
        let host = NSHostingView(rootView: AnyView(EmptyView()))
        let panel = NSPanel(contentRect: CGRect(x: -10000, y: -10000, width: 300, height: 100),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.contentView = host
        defer { panel.contentView = nil; panel.close() }
        let keyWindow = NSApp.keyWindow
        host.rootView = root(mount)
        func settle() {
            for _ in 0..<4 {
                autoreleasepool {
                    host.layoutSubtreeIfNeeded()
                    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
                }
            }
        }
        settle()
        XCTAssertEqual(calls, 1)
        _ = host.fittingSize
        host.rootView = root(mount)
        settle()
        XCTAssertEqual(calls, 1, "measurement and passive updates do not call factory")
        host.rootView = AnyView(EmptyView())
        settle()
        XCTAssertNil(released)
        let next = ExtensionSneakPeekMountID(publication: mount.publication, runtime: mount.runtime,
            context: .init(displayID: "two", contentSize: CGSize(width: 200, height: 15)))
        host.rootView = root(next)
        settle()
        XCTAssertEqual(calls, 2)
        let replacementRuntime = NSObject()
        let identities = [
            ExtensionSneakPeekMountID(publication: mount.publication, runtime: mount.runtime,
                context: .init(displayID: "two", contentSize: CGSize(width: 250, height: 15))),
            ExtensionSneakPeekMountID(publication: .init(owner: owner, sequence: 2, contentID: "peek"), runtime: mount.runtime, context: context),
            ExtensionSneakPeekMountID(publication: mount.publication, runtime: ObjectIdentifier(replacementRuntime), context: context)
        ]
        for (index, identity) in identities.enumerated() {
            weak var previous = released
            host.rootView = root(identity)
            settle()
            XCTAssertEqual(calls, index + 3)
            XCTAssertNil(previous, "retired mount releases controller")
        }
        XCTAssertTrue(NSApp.keyWindow === keyWindow)
        XCTAssertFalse(panel.isKeyWindow)
        host.rootView = AnyView(EmptyView())
        settle()
        XCTAssertNil(released)
    }

    func testIndependentDisplaysAndLiveUpdates() {
        let store = LowerSneakPeekStore()
        let owner = store.register(providerID: "fixture")
        store.publish(owner: owner, sequence: 1, contentID: "peek", displays: ["one", "two"])
        let runtime = NSObject()
        var calls = 0
        var labels: [NSTextField] = []
        func content(_ display: String) -> some View {
            let id = ExtensionSneakPeekMountID(publication: store.publication(for: display)!, runtime: ObjectIdentifier(runtime),
                context: .init(displayID: display, contentSize: CGSize(width: 148, height: 15)))
            return ExtensionSneakPeekContent(identity: id) {
                calls += 1
                let child = NSViewController()
                let label = NSTextField(labelWithString: "initial")
                labels.append(label)
                child.view = label
                return child
            }.id(id).frame(width: 148, height: 15)
        }
        let host = NSHostingView(rootView: HStack { content("one"); content("two") })
        host.frame = CGRect(x: 0, y: 0, width: 300, height: 15)
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(calls, 2)
        XCTAssertFalse(labels[0] === labels[1])
        labels.forEach { $0.stringValue = "updated" }
        _ = host.fittingSize
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(calls, 2, "live model updates must retain mounted identity")
        XCTAssertTrue(labels.allSatisfy { $0.stringValue == "updated" })
    }

    func testContinuousDragFromLowerToUpperRecomputesBothDropZones() {
        let window = NSWindow(contentRect: CGRect(x: 400, y: 300, width: 300, height: 200),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let root = NSView(frame: CGRect(x: 0, y: 0, width: 300, height: 200))
        window.contentView = root
        defer { window.close() }
        let lower = ExtensionSneakPeekBoundary(frame: CGRect(x: 70, y: 40, width: 148, height: 15))
        root.addSubview(lower)

        // General and background have different local origins/heights. Neither
        // uses global mouse location, and both stay entered throughout the visit.
        for (frame, lowerPoint, upperPoint) in [
            (CGRect(x: 30, y: 20, width: 240, height: 120), CGPoint(x: 50, y: 90), CGPoint(x: 50, y: 20)),
            (CGRect(x: 10, y: 10, width: 280, height: 160), CGPoint(x: 70, y: 120), CGPoint(x: 70, y: 50))
        ] {
            let source = ExtensionSneakPeekDropSourceView(frame: frame)
            root.addSubview(source)
            var targeted = false
            var shelfOpenRequests = 0
            let binding = Binding<Bool>(get: { targeted }, set: { value in
                if value && !targeted { shelfOpenRequests += 1 }
                targeted = value
            })
            let delegate = GeneralDropTargetDelegate(isTargeted: binding, source: source)
            // The seam is called by both dropEntered and every dropUpdated.
            delegate.updateTargeting(at: lowerPoint)
            XCTAssertFalse(targeted)
            XCTAssertEqual(shelfOpenRequests, 0, "native lower entry must not open shelf")
            delegate.updateTargeting(at: upperPoint)
            XCTAssertTrue(targeted)
            XCTAssertEqual(shelfOpenRequests, 1, "upper movement restores targeting without an exit/reentry")
            delegate.updateTargeting(at: lowerPoint)
            XCTAssertFalse(targeted, "returning lower also recomputes targeting")
            source.removeFromSuperview()
        }
    }

    func testNativeClippingAndSpatialExclusion() {
        let child = NSViewController()
        child.view = OversizedPeekView(frame: CGRect(x: 0, y: 0, width: 2000, height: 2000))
        child.preferredContentSize = CGSize(width: 2000, height: 2000)
        let container = ExtensionSneakPeekContainer(content: child)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 100), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let root = NSView(frame: CGRect(x: 0, y: 0, width: 300, height: 100))
        window.contentView = root
        container.view.frame = CGRect(x: 10, y: 10, width: 148, height: 15)
        root.addSubview(container.view)
        container.viewDidLayout()
        XCTAssertEqual(child.view.frame, container.view.bounds)
        XCTAssertEqual(container.view.layer?.masksToBounds, true)
        XCTAssertTrue(ExtensionSneakPeekBoundary.contains(CGPoint(x: 20, y: 15), in: window))
        XCTAssertFalse(ExtensionSneakPeekBoundary.contains(CGPoint(x: 20, y: 70), in: window), "upper notch remains eligible")
        container.view.isHidden = true
        XCTAssertFalse(ExtensionSneakPeekBoundary.contains(CGPoint(x: 20, y: 15), in: window))
        window.close()
    }
}
