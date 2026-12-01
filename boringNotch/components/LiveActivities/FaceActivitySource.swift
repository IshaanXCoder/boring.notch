import Combine
import SwiftUI

struct FaceActivityInputs {
    let showsExpansion: Bool
    let isPlaying: Bool
    let isPlayerIdle: Bool
    let faceEnabled: Bool

    // Deliberately independent of whether the persistent music activity is enabled.
    var isEligible: Bool { !showsExpansion && !isPlaying && isPlayerIdle && faceEnabled }
}

@MainActor
private struct FaceActivity: NotchLiveActivity, Equatable {
    let content: AnyNotchLiveActivity

    let descriptor: LiveActivityDescriptor

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.descriptor == rhs.descriptor
    }

    func leading(context: LiveActivityViewContext) -> some View { content.leading(context: context) }
    func trailing(context: LiveActivityViewContext) -> some View { content.trailing(context: context) }
}

/// Only expansion visibility, playback eligibility and the face preference invalidate
/// this source. Animation stays local to the content view.
@MainActor
final class FaceActivitySource {
    private let center: LiveActivityCenter
    private let changes: AnyPublisher<Void, Never>
    private let inputs: () -> FaceActivityInputs
    private let content: (LiveActivityDescriptor) -> AnyNotchLiveActivity
    private let enqueue: ReconcilingActivitySource<FaceActivity>.Enqueue
    private var subscription: AnyCancellable?
    private var started = false
    private lazy var reconciler = ReconcilingActivitySource<FaceActivity>(
        center: center,
        activities: { [weak self] in
            guard let self, self.inputs().isEligible else { return [] }
            let descriptor = LiveActivityDescriptor(
                id: LiveActivityID(namespace: "boringnotch", name: "face"), priority: -100,
                presentation: .background, participatesInCycling: false
            )
            return [FaceActivity(content: self.content(descriptor), descriptor: descriptor)]
        },
        enqueue: enqueue
    )

    init(
        center: LiveActivityCenter,
        changes: AnyPublisher<Void, Never>,
        inputs: @escaping () -> FaceActivityInputs,
        content: @escaping (LiveActivityDescriptor) -> AnyNotchLiveActivity,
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
        self.inputs = inputs
        self.content = content
        self.enqueue = enqueue
    }

    func start() {
        guard !started else { return }
        started = true
        subscription = changes.sink { [weak self] in self?.reconciler.invalidate() }
        reconciler.start()
    }

    func stop() {
        started = false
        subscription = nil
        reconciler.stop()
    }
}
