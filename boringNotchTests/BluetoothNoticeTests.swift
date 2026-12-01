import AppKit
import Combine
import XCTest
@testable import boringNotch

final class BluetoothNoticeStateTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 100)
    private func device(_ connected: Bool, paired: Bool = true, name: String = "AirPods Pro",
                        symbol: String = "airpods.pro", id: String = "local") -> BluetoothDeviceSnapshot {
        BluetoothDeviceSnapshot(id: id, name: name, symbol: symbol, paired: paired, connected: connected)
    }

    func testSilentBaselineFilteringDedupAndBothTransitions() {
        var state = BluetoothNoticeState()
        state.seed([device(false), device(false, paired: false, id: "nearby")])
        XCTAssertNil(state.notice)
        state.transition(device(true, paired: false, id: "nearby"), now: now)
        state.transition(device(true, id: "unknown"), now: now)
        XCTAssertNil(state.notice)
        state.transition(device(true), now: now)
        let connected = state.notice
        XCTAssertEqual(connected?.connected, true)
        state.transition(device(true), now: now.addingTimeInterval(1))
        XCTAssertEqual(state.notice, connected, "Duplicate must not extend expiration")
        state.transition(device(false, name: "Bluetooth device", symbol: "generic"), now: now.addingTimeInterval(2))
        XCTAssertEqual(state.notice?.name, "AirPods Pro")
        XCTAssertEqual(state.notice?.symbol, "airpods.pro")
        XCTAssertEqual(state.notice?.connected, false)
        state.transition(device(false, name: "Bluetooth device", symbol: "generic"), now: now.addingTimeInterval(2))
        state.transition(device(true, name: "Bluetooth device", symbol: "generic"), now: now.addingTimeInterval(3))
        XCTAssertEqual(state.notice?.connected, true)
        XCTAssertEqual(state.notice?.name, "AirPods Pro")
        XCTAssertEqual(state.notice?.symbol, "airpods.pro")
        XCTAssertEqual(state.notice?.sequence, 3)
    }

    func testFixedExpiryStaleTimersAndRecoveryBaseline() {
        var state = BluetoothNoticeState()
        state.seed([device(false)])
        state.transition(device(true), now: now)
        let first = state.notice!
        XCTAssertEqual(first.expiresAt, now.addingTimeInterval(5))
        state.transition(device(false), now: now.addingTimeInterval(1))
        let second = state.notice!
        state.expire(sequence: first.sequence)
        XCTAssertEqual(state.notice, second)
        state.expire(sequence: second.sequence)
        XCTAssertNil(state.notice)
        for _ in 0..<3 { // disable/restart, sleep/wake, radio recovery all reseed
            state.seed([])
            XCTAssertNil(state.notice)
            state.seed([device(true)])
            state.transition(device(true), now: now)
            XCTAssertNil(state.notice)
            state.transition(device(false), now: now)
            XCTAssertNotNil(state.notice)
        }
        state.clear()
        XCTAssertNil(state.notice)
    }

    func testSymbolPrecedenceAndCategoryFallback() {
        let symbol = BluetoothDeviceSnapshot.symbol
        XCTAssertEqual(symbol("AirPods Max Pro", 4, 1), "airpods.max")
        XCTAssertEqual(symbol("My AirPods Pro", 4, 1), "airpods.pro")
        XCTAssertEqual(symbol("AirPods", 4, 1), "airpods")
        XCTAssertEqual(symbol("Headset", 4, 1), "headphones")
        XCTAssertEqual(symbol("Speaker", 4, 5), "hifispeaker.fill")
        XCTAssertEqual(symbol("Keyboard", 5, 0x10), "keyboard")
        XCTAssertEqual(symbol("Mouse", 5, 0x20), "computermouse")
        XCTAssertEqual(symbol(UUID().uuidString, 0, 0), "antenna.radiowaves.left.and.right")
    }
}

@MainActor
final class BluetoothPresentationTests: XCTestCase {
    private func notice(_ sequence: UInt64) -> BluetoothNotice {
        BluetoothNotice(sequence: sequence, name: "Device", symbol: "headphones", connected: sequence == 1,
                        expiresAt: Date(timeIntervalSince1970: 100))
    }

    func testSourceEqualityReplacementSelectionAndLifecycle() {
        let center = LiveActivityCenter()
        let changes = PassthroughSubject<Void, Never>()
        var input = BluetoothActivityInputs(notice: notice(1), eligibleDisplays: ["desktop"])
        var work: [@MainActor () -> Void] = []
        var subscriptions = 0
        var cancellations = 0
        let source = BluetoothActivitySource(center: center, changes: changes
            .handleEvents(receiveSubscription: { _ in subscriptions += 1 }, receiveCancel: { cancellations += 1 })
            .eraseToAnyPublisher(), inputs: { input }, enqueue: { action in
                work.append { action() }
                return AnyCancellable {}
            })
        func flush() { let pending = work; work.removeAll(); pending.forEach { $0() } }
        let id = LiveActivityID(namespace: "boringnotch", name: "bluetooth")
        source.start()
        source.start()
        XCTAssertEqual(subscriptions, 1)
        XCTAssertEqual(center.activity(for: id)?.descriptor.priority, 150)
        XCTAssertEqual(center.activity(for: id)?.descriptor.presentation, .interrupt)
        XCTAssertEqual(center.activity(for: id)?.descriptor.participatesInCycling, false)
        XCTAssertEqual(center.service.snapshot(in: LiveActivityContext(displayID: "desktop")).selectedID, id)
        XCTAssertNil(center.service.snapshot(in: LiveActivityContext(displayID: "other")).selectedID)
        XCTAssertNil(center.service.snapshot(in: LiveActivityContext(displayID: "desktop", surface: .lockScreen)).selectedID)
        let revision = center.service.revision
        changes.send(); flush()
        XCTAssertEqual(center.service.revision, revision)
        input = BluetoothActivityInputs(notice: notice(2), eligibleDisplays: ["desktop"])
        changes.send(); flush()
        XCTAssertGreaterThan(center.service.revision, revision)
        XCTAssertEqual(center.service.snapshot(in: LiveActivityContext(displayID: "desktop")).selectedID, id)
        input = BluetoothActivityInputs(notice: nil, eligibleDisplays: [])
        changes.send()
        source.stop()
        flush()
        XCTAssertTrue(center.service.registeredIDs.isEmpty)
        XCTAssertEqual(cancellations, 1)
        source.start()
        XCTAssertTrue(center.service.registeredIDs.isEmpty)
        source.stop()
        XCTAssertEqual(cancellations, 2)
    }

    func testLabelIdealWidthsUseRendererFontAndBoundBothPhases() {
        let font = NSFont.systemFont(ofSize: 12, weight: .medium)
        let maximumWidth: CGFloat = 120
        for text in ["Connected", "Disconnected", "Pods", "🎧 André’s Headphones", String(repeating: "Long device name ", count: 10)] {
            let naturalWidth = ceil((text as NSString).size(withAttributes: [.font: font]).width)
            XCTAssertEqual(BluetoothNoticeLabel.idealWidth(for: text), naturalWidth)
            XCTAssertEqual(BluetoothNoticeLabel.idealWidth(for: text, maximumWidth: maximumWidth),
                           min(naturalWidth, maximumWidth))
            XCTAssertGreaterThan(BluetoothNoticeLabel.idealWidth(for: text, maximumWidth: maximumWidth), 0)
            XCTAssertEqual(BluetoothNoticeLabel.idealWidth(for: text, maximumWidth: 0), 0)
            XCTAssertEqual(BluetoothNoticeLabel.idealWidth(for: text, maximumWidth: -1), 0)
        }
        XCTAssertLessThan(BluetoothNoticeLabel.idealWidth(for: "Pods"),
                          BluetoothNoticeLabel.idealWidth(for: "Connected"), "Short names retain their intrinsic width")
        XCTAssertEqual(BluetoothNoticeLabel.idealWidth(for: ""), 0)
    }

    func testNamePhaseIsScopedToNoticeSequenceNotActivityID() {
        var phase = BluetoothNoticeLabelPhase()
        XCTAssertFalse(phase.showsName(for: 1))
        phase.reveal(sequence: 1)
        XCTAssertTrue(phase.showsName(for: 1))
        XCTAssertTrue(phase.showsName(for: 1), "Same-notice updates preserve the name phase")
        XCTAssertFalse(phase.showsName(for: 2), "A replacement immediately restores status")
        phase.reveal(sequence: 1)
        XCTAssertFalse(phase.showsName(for: 2), "A stale reveal cannot expose a replacement's name")
        phase.reveal(sequence: 2)
        XCTAssertTrue(phase.showsName(for: 2))
        XCTAssertFalse(BluetoothNoticeLabelPhase().showsName(for: 2), "Remount starts with status")
    }
}
