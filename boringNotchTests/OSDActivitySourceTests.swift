import Combine
import SwiftUI
import XCTest
@testable import boringNotch

@MainActor
private final class OSDSourceModel {
    struct State {
        var show = true
        var type: SneakContentType = .volume
        var value: CGFloat = 0
        var icon = "speaker"
        var accent: Color? = nil
    }
    @Published var states: [String: State] = [:]
    @Published var enabled = true
    var identity = NSObject()
    var reads = 0
    var subscriptions = 0
    var cancellations = 0
    var constructed: [String] = []
    var rendered: [String] = []
    var work: [@MainActor () -> Void] = []

    func source(center: LiveActivityCenter) -> OSDActivitySource {
        OSDActivitySource(
            center: center,
            changes: Publishers.Merge(
                $states.map { _ in () }, $enabled.map { _ in () }
            ).handleEvents(receiveSubscription: { [weak self] _ in self?.subscriptions += 1 },
                           receiveCancel: { [weak self] in self?.cancellations += 1 }).eraseToAnyPublisher(),
            inputs: { [self] in
                reads += 1
                return OSDActivityInputs(modelIdentity: ObjectIdentifier(identity), inlineEnabled: enabled,
                                         states: states.mapValues { (show: $0.show, type: $0.type) })
            },
            content: { [self] displayID, descriptor in
                constructed.append(displayID)
                return AnyNotchLiveActivity(descriptor: descriptor, leading: { [self] _ in
                    rendered.append(displayID)
                    return EmptyView()
                }, trailing: { _ in EmptyView() })
            },
            enqueue: { [weak self] action in
                self?.work.append(action)
                return AnyCancellable {}
            }
        )
    }

    func flush() {
        let pending = work
        work.removeAll()
        pending.forEach { $0() }
    }
}

@MainActor
final class OSDActivitySourceTests: XCTestCase {
    private func id(_ display: String) -> LiveActivityID {
        LiveActivityID(namespace: "boringnotch", name: "osd.\(display)")
    }

    func testSortedPerDisplayScopeExclusionsAndEnablement() {
        let model = OSDSourceModel()
        model.states = ["z": .init(type: .brightness), "a": .init(), "hidden": .init(show: false),
                        "music": .init(type: .music), "battery": .init(type: .battery),
                        "mic": .init(type: .mic), "backlight": .init(type: .backlight),
                        "download": .init(type: .download)]
        let center = LiveActivityCenter()
        let source = model.source(center: center)
        source.start()
        defer { source.stop() }
        let displays = ["a", "backlight", "download", "mic", "z"]
        XCTAssertEqual(model.constructed, displays)
        XCTAssertEqual(Set(center.service.registeredIDs), Set(displays.map(id)))
        for display in displays {
            XCTAssertEqual(center.activity(for: id(display))?.descriptor,
                           LiveActivityDescriptor(id: id(display), priority: 200, presentation: .interrupt,
                                                  displayScope: .displays([display]), participatesInCycling: false))
            XCTAssertEqual(center.service.snapshot(in: LiveActivityContext(displayID: display)).selectedID, id(display))
        }
        XCTAssertNil(center.service.snapshot(in: LiveActivityContext(displayID: "other")).selectedID)
        model.enabled = false
        model.flush()
        XCTAssertTrue(center.service.registeredIDs.isEmpty)
        model.enabled = true
        model.flush()
        XCTAssertEqual(Set(center.service.registeredIDs), Set(displays.map(id)))
    }

    func testIndependentRemovalAdditionAndStreamingStability() {
        let model = OSDSourceModel()
        model.states = ["a": .init(), "b": .init(type: .brightness)]
        let center = LiveActivityCenter()
        let source = model.source(center: center)
        source.start()
        defer { source.stop() }
        let context = LiveActivityContext(displayID: "b")
        let initial = center.service.snapshot(in: context)
        let revision = center.service.revision
        for tick in 1...20 {
            model.states["b"]?.value = CGFloat(tick) / 20
            model.states["b"]?.icon = "icon.\(tick)"
            model.states["b"]?.accent = .red
        }
        // Type is also observed live; no immutable labels are captured by content.
        model.states["b"]?.type = .mic
        XCTAssertEqual(model.work.count, 1)
        XCTAssertEqual(center.service.revision, revision)
        model.flush()
        XCTAssertEqual(center.service.revision, revision)
        XCTAssertEqual(center.service.snapshot(in: context), initial)
        model.states["a"] = nil
        model.states["c"] = .init(type: .backlight)
        model.flush()
        XCTAssertNil(center.activity(for: id("a")))
        XCTAssertNotNil(center.activity(for: id("c")))
        XCTAssertEqual(center.service.snapshot(in: context), initial)
        model.states["b"]?.type = .music
        model.flush()
        XCTAssertNil(center.activity(for: id("b")))
        XCTAssertNotNil(center.activity(for: id("c")))
        model.states["b"]?.type = .volume
        model.flush()
        // Content is tied to registration, not a possibly nil or different render context.
        _ = center.activity(for: id("b"))?.leading(context: LiveActivityViewContext(
            displayID: "wrong", height: 32, maximumSideWidth: 100))
        XCTAssertEqual(model.rendered.last, "b")
        let beforeIdentity = center.service.revision
        model.identity = NSObject()
        model.states["b"]?.value = 0.5
        model.flush()
        XCTAssertEqual(center.service.revision, beforeIdentity + 2, "Both views must observe the new model")
    }

    func testDeferredReadsCleanupRestartAndWeakOwnership() async {
        let model = OSDSourceModel()
        model.states = ["a": .init()]
        let center = LiveActivityCenter()
        var source: OSDActivitySource? = model.source(center: center)
        source?.start()
        source?.start()
        XCTAssertEqual(model.subscriptions, 1)
        let reads = model.reads
        model.enabled = false
        model.states["b"] = .init()
        XCTAssertEqual(model.reads, reads, "Do not read @Published before storage settles")
        XCTAssertEqual(model.work.count, 1)
        model.flush()
        XCTAssertTrue(center.service.registeredIDs.isEmpty)
        model.enabled = true
        source?.stop()
        source?.stop()
        XCTAssertEqual(model.cancellations, 1)
        let stoppedReads = model.reads
        model.flush()
        XCTAssertEqual(model.reads, stoppedReads)
        source?.start()
        XCTAssertEqual(model.subscriptions, 2)
        XCTAssertEqual(Set(center.service.registeredIDs), Set([id("a"), id("b")]))
        model.states["a"] = nil
        let released = { [weak source] in source }
        source = nil
        XCTAssertNil(released())
        XCTAssertEqual(model.cancellations, 2)
        model.flush()
        for _ in 0..<20 { await Task.yield() }
        XCTAssertTrue(center.service.registeredIDs.isEmpty)
    }

    #if !SWIFT_PACKAGE
    func testBuiltinWrappersObserveAndBindRegisteredDisplayNotRenderContext() {
        let coordinator = BoringViewCoordinator.shared
        let original = coordinator.sneakPeekStates
        defer { coordinator.sneakPeekStates = original }
        let registered = "osd-test-registered"
        let other = "osd-test-context"
        coordinator.sneakPeekStates[registered] = SneakPeekState(show: true, type: .volume, value: 0.25)
        coordinator.sneakPeekStates[other] = SneakPeekState(show: true, type: .brightness, value: 0.8)
        for contextID in [nil, other] {
            let context = LiveActivityViewContext(displayID: contextID, height: 32, maximumSideWidth: 100)
            let leading = BuiltinOSDLeading(coordinator: coordinator, displayID: registered, context: context)
            let trailing = BuiltinOSDTrailing(coordinator: coordinator, displayID: registered, context: context)
            XCTAssertEqual(leading.state.type, .volume)
            trailing.binding.value.wrappedValue = 0.6
            XCTAssertEqual(coordinator.sneakPeekStates[registered]?.value, 0.6)
            XCTAssertEqual(coordinator.sneakPeekStates[other]?.value, 0.8)
            coordinator.sneakPeekStates[registered]?.icon = "updated"
            coordinator.sneakPeekStates[registered]?.accent = .green
            XCTAssertEqual(leading.state.icon, "updated")
            XCTAssertEqual(leading.state.accent, .green)
            XCTAssertEqual(trailing.binding.wrappedValue.value, 0.6)
        }
    }
    #endif
}
