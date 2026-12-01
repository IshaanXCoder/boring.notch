import Combine
import SwiftUI

struct MusicActivityPresentation: Equatable {
    let showsPeek: Bool
    let coloredSpectrogram: Bool
    let cornerRadiusScaling: Bool
}

struct MusicActivityInputs {
    let modelIdentity: ObjectIdentifier
    let isPlaying: Bool
    let isPlayerIdle: Bool
    let musicEnabled: Bool
    let presentation: MusicActivityPresentation

    var isEligible: Bool {
        ((isPlaying || !isPlayerIdle) && musicEnabled) || presentation.showsPeek
    }
}

@MainActor
private struct MusicActivity: NotchLiveActivity, Equatable {
    let modelIdentity: ObjectIdentifier
    let presentation: MusicActivityPresentation
    let content: AnyNotchLiveActivity

    var descriptor: LiveActivityDescriptor { content.descriptor }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.modelIdentity == rhs.modelIdentity && lhs.presentation == rhs.presentation
    }

    func leading(context: LiveActivityViewContext) -> some View { content.leading(context: context) }
    func trailing(context: LiveActivityViewContext) -> some View { content.trailing(context: context) }
}

/// UserDefaults KVO covers both the existing @AppStorage setter and direct writes.
/// No replacement storage, registration of defaults, or coordinator-wide observation.
private final class MusicEnabledObservation: NSObject {
    static let key = "musicLiveActivityEnabled"
    private let defaults: UserDefaults
    private let changed: () -> Void

    init(defaults: UserDefaults, changed: @escaping () -> Void) {
        self.defaults = defaults
        self.changed = changed
        super.init()
        defaults.addObserver(self, forKeyPath: Self.key, options: [], context: nil)
    }

    override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        changed()
    }

    deinit { defaults.removeObserver(self, forKeyPath: Self.key) }
}

/// Only eligibility and immutable presentation inputs invalidate this source.
/// Track metadata, artwork, color and waveform remain observed by the content views.
@MainActor
final class MusicActivitySource {
    typealias Content = (MusicActivityPresentation, LiveActivityDescriptor) -> AnyNotchLiveActivity

    private let center: LiveActivityCenter
    private let changes: AnyPublisher<Void, Never>
    private let defaults: UserDefaults
    private let inputs: () -> MusicActivityInputs
    private let content: Content
    private let enqueue: ReconcilingActivitySource<MusicActivity>.Enqueue
    private var subscription: AnyCancellable?
    private var preferenceObservation: MusicEnabledObservation?
    private var started = false
    private lazy var reconciler = ReconcilingActivitySource<MusicActivity>(
        center: center,
        activities: { [weak self] in
            guard let self else { return [] }
            let inputs = self.inputs()
            guard inputs.isEligible else { return [] }
            let descriptor = LiveActivityDescriptor(id: LiveActivityID(namespace: "boringnotch", name: "music"))
            return [MusicActivity(modelIdentity: inputs.modelIdentity, presentation: inputs.presentation,
                                  content: self.content(inputs.presentation, descriptor))]
        },
        enqueue: enqueue
    )

    static func musicEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: "musicLiveActivityEnabled") as? Bool ?? true
    }

    init(
        center: LiveActivityCenter,
        changes: AnyPublisher<Void, Never>,
        defaults: UserDefaults = .standard,
        inputs: @escaping () -> MusicActivityInputs,
        content: @escaping Content,
        enqueue: @escaping @MainActor (@escaping @MainActor () -> Void) -> AnyCancellable = { action in
            let task = Task { @MainActor in
                guard !Task.isCancelled else { return }
                action()
            }
            return AnyCancellable { task.cancel() }
        }
    ) {
        self.center = center
        self.changes = changes
        self.defaults = defaults
        self.inputs = inputs
        self.content = content
        self.enqueue = enqueue
    }

    func start() {
        guard !started else { return }
        started = true
        subscription = changes.sink { [weak self] in self?.reconciler.invalidate() }
        preferenceObservation = MusicEnabledObservation(defaults: defaults) { [weak self] in
            // UserDefaults writes can originate off-main. Read current inputs only
            // after storage settles, on the main actor, coalesced by the reconciler.
            Task { @MainActor [weak self] in self?.reconciler.invalidate() }
        }
        reconciler.start()
    }

    func stop() {
        started = false
        subscription = nil
        preferenceObservation = nil
        reconciler.stop()
    }
}
