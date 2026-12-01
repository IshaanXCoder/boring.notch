import Combine
import SwiftUI
import XCTest
@testable import boringNotch

@MainActor
private final class BatterySourceModel {
    @Published var expansion = true
    @Published var enabled = true
    @Published var status = BatteryActivityStatus.plugged(true)
    @Published var text: LocalizedStringKey = "Plugged In"
    @Published var percentage = true
    @Published var wattage = true
    // Observed by the real trailing view, never by the source.
    @Published var level: Float = 50
    @Published var watts = 60
    @Published var charging = true
    @Published var plugged = true
    @Published var lowPower = false
    var identity = NSObject()
    let identityChanges = PassthroughSubject<Void, Never>()
    var subscriptions = 0
    var cancellations = 0
    var reads = 0
    var rendered: [BatteryActivityPresentation] = []
    var work: [@MainActor () -> Void] = []

    func source(center: LiveActivityCenter) -> BatteryActivitySource {
        BatteryActivitySource(
            center: center,
            changes: Publishers.MergeMany([
                $expansion.map { _ in () }.eraseToAnyPublisher(),
                $enabled.map { _ in () }.eraseToAnyPublisher(),
                $status.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
                $text.map { _ in () }.eraseToAnyPublisher(),
                $percentage.map { _ in () }.eraseToAnyPublisher(),
                $wattage.map { _ in () }.eraseToAnyPublisher(),
                identityChanges.eraseToAnyPublisher()
            ]).handleEvents(receiveSubscription: { [weak self] _ in self?.subscriptions += 1 },
                            receiveCancel: { [weak self] in self?.cancellations += 1 }).eraseToAnyPublisher(),
            inputs: { [self] in
                reads += 1
                return BatteryActivityInputs(
                    modelIdentity: ObjectIdentifier(identity), showsBatteryExpansion: expansion,
                    notificationsEnabled: enabled,
                    presentation: BatteryActivityPresentation(status: status, statusText: text,
                                                               showPercentage: percentage, showWattage: wattage))
            },
            content: { [self] presentation, descriptor in
                rendered.append(presentation)
                return AnyNotchLiveActivity(descriptor: descriptor,
                                            leading: { _ in Text(presentation.statusText) },
                                            trailing: { _ in EmptyView() })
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
final class BatteryActivitySourceTests: XCTestCase {
    private let id = LiveActivityID(namespace: "boringnotch", name: "battery")

    func testEligibilityMatrixAndPreferenceToggles() {
        let model = BatterySourceModel()
        let center = LiveActivityCenter()
        let source = model.source(center: center)
        source.start()
        defer { source.stop() }
        for expansion in [false, true] {
            for enabled in [false, true] {
                for percentage in [false, true] {
                    for wattage in [false, true] {
                        model.expansion = expansion
                        model.enabled = enabled
                        model.percentage = percentage
                        model.wattage = wattage
                        model.flush()
                        XCTAssertEqual(center.activity(for: id) != nil, expansion && enabled)
                        if expansion && enabled {
                            XCTAssertEqual(model.rendered.last?.showPercentage, percentage)
                            XCTAssertEqual(model.rendered.last?.showWattage, wattage)
                        }
                    }
                }
            }
        }
        XCTAssertEqual(center.activity(for: id)?.descriptor,
                       LiveActivityDescriptor(id: id, priority: 300, presentation: .interrupt,
                                              participatesInCycling: false))
    }

    func testSameIDContentAndIdentityUpdatesWithoutReactivationOrTelemetryChurn() {
        let model = BatterySourceModel()
        let center = LiveActivityCenter()
        let source = model.source(center: center)
        source.start()
        defer { source.stop() }
        let context = LiveActivityContext(displayID: "display")
        let initial = center.service.snapshot(in: context)
        let reads = model.reads
        var revision = center.service.revision
        for tick in 1...20 {
            model.level = Float(tick)
            model.watts = tick
            model.charging.toggle()
            model.plugged.toggle()
            model.lowPower.toggle()
        }
        model.flush()
        XCTAssertEqual(model.reads, reads)
        XCTAssertEqual(center.service.revision, revision)
        let updates: [() -> Void] = [
            { model.status = .plugged(false); model.text = "Unplugged" },
            { model.status = .lowPower(true); model.text = "Low Power: On" },
            { model.status = .lowPower(false); model.text = "Low Power: Off" },
            { model.status = .charging(isCharging: true, level: 50); model.text = "Charging battery" },
            { model.status = .charging(isCharging: false, level: 80); model.text = "Not charging" },
            { model.status = .charging(isCharging: false, level: 100); model.text = "Full charge" },
            { model.text = "Updated text" },
            { model.percentage.toggle() },
            { model.wattage.toggle() },
            { model.identity = NSObject(); model.identityChanges.send() }
        ]
        for update in updates {
            update()
            XCTAssertEqual(model.work.count, 1)
            XCTAssertEqual(center.service.revision, revision, "Read after @Published storage settles")
            model.flush()
            revision += 1
            XCTAssertEqual(center.service.revision, revision)
            XCTAssertEqual(center.service.snapshot(in: context), initial, "Same ID must not reactivate")
            XCTAssertEqual(model.rendered.last?.status, model.status)
            XCTAssertEqual(model.rendered.last?.statusText, model.text)
        }
        model.identityChanges.send()
        model.flush()
        XCTAssertEqual(center.service.revision, revision, "Equal inputs do not update")
    }

    func testStatusChangesWhileInactiveAreReadOnNextActivation() {
        let model = BatterySourceModel()
        let center = LiveActivityCenter()
        let source = model.source(center: center)
        source.start()
        defer { source.stop() }
        for disable in [{ model.enabled = false }, { model.expansion = false }] {
            disable()
            model.flush()
            XCTAssertNil(center.activity(for: id))
            model.status = .charging(isCharging: false, level: 100)
            model.text = "Full charge"
            model.percentage.toggle()
            model.wattage.toggle()
            model.flush()
            XCTAssertNil(center.activity(for: id))
            model.enabled = true
            model.expansion = true
            model.flush()
            XCTAssertEqual(model.rendered.last?.status, model.status)
            XCTAssertEqual(model.rendered.last?.statusText, model.text)
            XCTAssertEqual(model.rendered.last?.showPercentage, model.percentage)
            XCTAssertEqual(model.rendered.last?.showWattage, model.wattage)
            model.status = .plugged(false)
            model.text = "Unplugged"
            model.flush()
        }
    }

    func testCleanupRestartAndWeakOwnership() async {
        let model = BatterySourceModel()
        let center = LiveActivityCenter()
        var source: BatteryActivitySource? = model.source(center: center)
        source?.start()
        source?.start()
        XCTAssertEqual(model.subscriptions, 1)
        model.enabled = false
        source?.stop()
        source?.stop()
        XCTAssertEqual(model.cancellations, 1)
        XCTAssertTrue(center.service.registeredIDs.isEmpty)
        let reads = model.reads
        model.enabled = true
        model.flush()
        XCTAssertEqual(model.reads, reads, "Stopped work is discarded")
        source?.start()
        XCTAssertEqual(model.subscriptions, 2)
        XCTAssertNotNil(center.activity(for: id))
        model.status = .plugged(false)
        let released = { [weak source] in source }
        source = nil
        XCTAssertNil(released())
        XCTAssertEqual(model.cancellations, 2)
        model.flush()
        // Registration tokens release on the main actor, like the other sources.
        for _ in 0..<20 { await Task.yield() }
        XCTAssertTrue(center.service.registeredIDs.isEmpty)
    }
}
