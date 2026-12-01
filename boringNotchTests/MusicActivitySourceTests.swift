import Combine
import SwiftUI
import XCTest
@testable import boringNotch

@MainActor
private final class MusicSourceModel {
    @Published var isPlaying = true
    @Published var isPlayerIdle = false
    // Like the real music views, content can observe these without the source.
    @Published var songTitle = "Title"
    @Published var artistName = "Artist"
    @Published var playbackPosition = 0.0
    @Published var artworkVersion = 0
    @Published var waveformLevel = 0.0
    var showsPeek = false
    var colored = true
    var scaling = true
    var identity = NSObject()
    let presentationChanges = PassthroughSubject<Void, Never>()
    var subscriptions = 0
    var cancellations = 0
    var reads = 0
    var work: [@MainActor () -> Void] = []

    func source(center: LiveActivityCenter, defaults: UserDefaults) -> MusicActivitySource {
        MusicActivitySource(
            center: center,
            changes: Publishers.MergeMany([
                $isPlaying.map { _ in () }.eraseToAnyPublisher(),
                $isPlayerIdle.map { _ in () }.eraseToAnyPublisher(),
                presentationChanges.eraseToAnyPublisher()
            ]).handleEvents(receiveSubscription: { [weak self] _ in self?.subscriptions += 1 },
                            receiveCancel: { [weak self] in self?.cancellations += 1 }).eraseToAnyPublisher(),
            defaults: defaults,
            inputs: { [self] in
                reads += 1
                return MusicActivityInputs(modelIdentity: ObjectIdentifier(identity), isPlaying: isPlaying,
                                           isPlayerIdle: isPlayerIdle,
                                           musicEnabled: MusicActivitySource.musicEnabled(in: defaults),
                                           presentation: MusicActivityPresentation(showsPeek: showsPeek,
                                                                                 coloredSpectrogram: colored,
                                                                                 cornerRadiusScaling: scaling))
            },
            content: { presentation, descriptor in
                AnyNotchLiveActivity(descriptor: descriptor,
                                     leading: { _ in Text(String(presentation.showsPeek)) },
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

// Matches the real coordinator's existing storage declaration, without bringing
// feature managers (or their launch side effects) into the package target.
@MainActor
private final class MusicAppStorageOwner {
    @AppStorage("musicLiveActivityEnabled") var musicLiveActivityEnabled: Bool = true
}

@MainActor
final class MusicActivitySourceTests: XCTestCase {
    private let id = LiveActivityID(namespace: "boringnotch", name: "music")

    private func isolatedDefaults() -> UserDefaults {
        UserDefaults(suiteName: "MusicActivitySourceTests.\(UUID().uuidString)")!
    }

    func testEligibilityMatrix() {
        let identity = NSObject()
        for playing in [false, true] {
            for idle in [false, true] {
                for enabled in [false, true] {
                    for peek in [false, true] {
                        let inputs = MusicActivityInputs(
                            modelIdentity: ObjectIdentifier(identity), isPlaying: playing, isPlayerIdle: idle,
                            musicEnabled: enabled,
                            presentation: MusicActivityPresentation(showsPeek: peek, coloredSpectrogram: true,
                                                                    cornerRadiusScaling: true))
                        XCTAssertEqual(inputs.isEligible, ((playing || !idle) && enabled) || peek)
                    }
                }
            }
        }
    }

    func testDeferredCurrentReadPresentationUpdatesAndStreamingStability() throws {
        let model = MusicSourceModel()
        let center = LiveActivityCenter()
        let source = model.source(center: center, defaults: isolatedDefaults())
        source.start()
        defer { source.stop() }
        XCTAssertEqual(center.activity(for: id)?.descriptor, LiveActivityDescriptor(id: id))
        let otherID = LiveActivityID(namespace: "test", name: "other")
        let other = try center.register(AnyNotchLiveActivity(descriptor: LiveActivityDescriptor(id: otherID),
                                                            leading: { _ in EmptyView() }, trailing: { _ in EmptyView() }))
        defer { other.unregister() }
        let context = LiveActivityContext(displayID: "display")
        XCTAssertTrue(center.service.select(otherID, in: context))
        let selection = center.service.snapshot(in: context)
        var revision = center.service.revision
        let initialReads = model.reads
        for tick in 1...20 {
            model.songTitle = "Title \(tick)"
            model.artistName = "Artist \(tick)"
            model.playbackPosition = Double(tick)
            model.artworkVersion = tick
            model.waveformLevel = Double(tick) / 20
        }
        model.flush()
        XCTAssertEqual(model.reads, initialReads, "Streaming fields are not source inputs")
        XCTAssertEqual(center.service.revision, revision)
        // Playback changes still leave non-idle music eligible; no registration update.
        model.isPlaying = false
        XCTAssertEqual(model.reads, 1, "@Published storage must not be read in willSet")
        model.flush()
        XCTAssertEqual(center.service.revision, revision)
        for update in [{ model.showsPeek.toggle() }, { model.colored.toggle() }, { model.scaling.toggle() },
                       { model.identity = NSObject() }] {
            update()
            model.presentationChanges.send()
            model.presentationChanges.send()
            XCTAssertEqual(model.work.count, 1)
            model.flush()
            revision += 1
            XCTAssertEqual(center.service.revision, revision, "Same ID presentation/identity must update")
            XCTAssertEqual(center.service.snapshot(in: context), selection)
        }
        // Even redundant invalidations (including eligibility playback) cannot churn.
        model.isPlaying = true
        model.presentationChanges.send()
        model.flush()
        XCTAssertEqual(center.service.revision, revision)
        model.showsPeek = false
        model.isPlaying = false
        model.isPlayerIdle = true
        model.flush()
        XCTAssertNil(center.activity(for: id), "Coalesced read sees all stored mutations")
    }

    func testStandardDefaultsAndRealAppStorageSetterBridge() async {
        let defaults = UserDefaults.standard
        let key = "musicLiveActivityEnabled"
        let original = defaults.object(forKey: key)
        defer {
            if let original { defaults.set(original, forKey: key) } else { defaults.removeObject(forKey: key) }
        }
        defaults.removeObject(forKey: key)
        let owner = MusicAppStorageOwner()
        XCTAssertTrue(owner.musicLiveActivityEnabled)
        XCTAssertTrue(MusicActivitySource.musicEnabled())
        let model = MusicSourceModel()
        let center = LiveActivityCenter()
        let source = model.source(center: center, defaults: defaults)
        source.start()
        defer { source.stop() }
        XCTAssertNotNil(center.activity(for: id))
        owner.musicLiveActivityEnabled = false
        await settle(model)
        XCTAssertFalse(defaults.bool(forKey: key))
        XCTAssertNil(center.activity(for: id), "Actual @AppStorage writes invalidate via key KVO")
        model.showsPeek = true
        model.presentationChanges.send()
        model.flush()
        XCTAssertNotNil(center.activity(for: id), "Inline peek survives disabled persistent music")
        model.showsPeek = false
        model.presentationChanges.send()
        model.flush()
        XCTAssertNil(center.activity(for: id))
        defaults.set(true, forKey: key)
        await settle(model)
        XCTAssertNotNil(center.activity(for: id), "Direct standard defaults writes also invalidate")
        defaults.set(false, forKey: key)
        await settle(model)
        XCTAssertNil(center.activity(for: id))
        defaults.removeObject(forKey: key)
        await settle(model)
        XCTAssertNotNil(center.activity(for: id), "Missing key restores default true")
    }

    func testCleanupRestartAndWeakOwnership() async {
        let defaults = isolatedDefaults()
        let model = MusicSourceModel()
        let center = LiveActivityCenter()
        var source: MusicActivitySource? = model.source(center: center, defaults: defaults)
        source?.start()
        source?.start()
        XCTAssertEqual(model.subscriptions, 1)
        model.isPlaying = false
        source?.stop()
        source?.stop()
        XCTAssertEqual(model.cancellations, 1)
        XCTAssertTrue(center.service.registeredIDs.isEmpty)
        let reads = model.reads
        defaults.set(false, forKey: "musicLiveActivityEnabled")
        await settle(model)
        XCTAssertEqual(model.reads, reads, "Stopped preference observer is detached")
        source?.start()
        XCTAssertEqual(model.subscriptions, 2)
        XCTAssertTrue(center.service.registeredIDs.isEmpty)
        defaults.set(true, forKey: "musicLiveActivityEnabled")
        await settle(model)
        XCTAssertNotNil(center.activity(for: id))
        let releasedSource = { [weak source] in source }
        model.isPlaying = true
        source = nil
        XCTAssertNil(releasedSource())
        XCTAssertEqual(model.cancellations, 2)
        await settle(model)
        XCTAssertTrue(center.service.registeredIDs.isEmpty)
    }

    private func settle(_ model: MusicSourceModel) async {
        for _ in 0..<20 { await Task.yield() }
        model.flush()
        for _ in 0..<20 { await Task.yield() }
    }
}
