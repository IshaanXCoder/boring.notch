import Combine
import SwiftUI
import XCTest
@testable import boringNotch

@MainActor
private final class FaceSourceModel {
    @Published var expansion = false
    @Published var playing = false
    @Published var idle = true
    @Published var enabled = true
    @Published var musicEnabled = true
    var subscriptions = 0
    var cancellations = 0
    var reads = 0
    var work: [@MainActor () -> Void] = []

    func source(center: LiveActivityCenter) -> FaceActivitySource {
        FaceActivitySource(
            center: center,
            changes: Publishers.MergeMany([
                $expansion.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
                $playing.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
                $idle.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
                $enabled.removeDuplicates().map { _ in () }.eraseToAnyPublisher()
            ]).handleEvents(receiveSubscription: { [weak self] _ in self?.subscriptions += 1 },
                            receiveCancel: { [weak self] in self?.cancellations += 1 }).eraseToAnyPublisher(),
            inputs: { [self] in
                reads += 1
                return FaceActivityInputs(showsExpansion: expansion, isPlaying: playing,
                                          isPlayerIdle: idle, faceEnabled: enabled)
            },
            content: { descriptor in
                AnyNotchLiveActivity(descriptor: descriptor,
                                     leading: { _ in EmptyView() }, trailing: { _ in EmptyView() })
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
final class FaceActivitySourceTests: XCTestCase {
    private let id = LiveActivityID(namespace: "boringnotch", name: "face")

    func testEligibilityMatrixIncludingDisabledPersistentMusic() {
        let model = FaceSourceModel()
        let center = LiveActivityCenter()
        let source = model.source(center: center)
        source.start()
        defer { source.stop() }
        for expansion in [false, true] {
            for playing in [false, true] {
                for idle in [false, true] {
                    for enabled in [false, true] {
                        for musicEnabled in [false, true] {
                            model.expansion = expansion
                            model.playing = playing
                            model.idle = idle
                            model.enabled = enabled
                            model.musicEnabled = musicEnabled
                            model.flush()
                            XCTAssertEqual(center.activity(for: id) != nil,
                                           !expansion && !playing && idle && enabled)
                        }
                    }
                }
            }
        }
    }

    func testSettledCoalescedReadsAndSameSelectionStability() {
        let model = FaceSourceModel()
        let center = LiveActivityCenter()
        let source = model.source(center: center)
        source.start()
        defer { source.stop() }
        XCTAssertEqual(center.activity(for: id)?.descriptor,
                       LiveActivityDescriptor(id: id, priority: -100, presentation: .background,
                                              participatesInCycling: false))
        let context = LiveActivityContext(displayID: "display")
        let initial = center.service.snapshot(in: context)
        let revision = center.service.revision
        let reads = model.reads
        model.expansion = true
        model.enabled = false
        model.playing = true
        XCTAssertEqual(model.work.count, 1)
        XCTAssertEqual(model.reads, reads, "Do not read pre-mutation @Published storage")
        model.expansion = false
        model.enabled = true
        model.playing = false
        model.flush()
        XCTAssertEqual(model.reads, reads + 1)
        XCTAssertEqual(center.service.revision, revision)
        XCTAssertEqual(center.service.snapshot(in: context), initial)
        model.musicEnabled = false
        model.flush()
        XCTAssertEqual(model.reads, reads + 1, "Music activity preference is not a face input")
        for toggle in [{ model.enabled = false }, { model.expansion = true }] {
            toggle()
            model.flush()
            XCTAssertNil(center.activity(for: id))
            model.enabled = true
            model.expansion = false
            model.flush()
            XCTAssertNotNil(center.activity(for: id))
        }
    }

    func testCleanupRestartAndWeakOwnership() async {
        let model = FaceSourceModel()
        let center = LiveActivityCenter()
        var source: FaceActivitySource? = model.source(center: center)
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
        source?.start()
        XCTAssertEqual(model.subscriptions, 2)
        XCTAssertNotNil(center.activity(for: id))
        model.flush()
        XCTAssertEqual(model.reads, reads + 1, "Discard stale work across restart")
        model.expansion = true
        let released = { [weak source] in source }
        source = nil
        XCTAssertNil(released())
        XCTAssertEqual(model.cancellations, 2)
        model.flush()
        for _ in 0..<20 { await Task.yield() }
        XCTAssertTrue(center.service.registeredIDs.isEmpty)
    }
}
