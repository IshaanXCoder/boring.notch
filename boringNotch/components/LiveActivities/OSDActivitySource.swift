import Combine
import SwiftUI

struct OSDActivityInputs {
    let modelIdentity: ObjectIdentifier
    let inlineEnabled: Bool
    let states: [String: (show: Bool, type: SneakContentType)]

    var eligibleDisplayIDs: [String] {
        guard inlineEnabled else { return [] }
        return states.keys.sorted().filter {
            guard let state = states[$0] else { return false }
            return state.show && state.type != .music && state.type != .battery
        }
    }
}

@MainActor
private struct OSDActivity: NotchLiveActivity, Equatable {
    let modelIdentity: ObjectIdentifier
    let content: AnyNotchLiveActivity

    var descriptor: LiveActivityDescriptor { content.descriptor }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.modelIdentity == rhs.modelIdentity && lhs.content.descriptor == rhs.content.descriptor
    }

    func leading(context: LiveActivityViewContext) -> some View { content.leading(context: context) }
    func trailing(context: LiveActivityViewContext) -> some View { content.trailing(context: context) }
}

/// Eligibility is reconciled after publication; all OSD payloads stay live in the views.
@MainActor
final class OSDActivitySource {
    typealias Content = (String, LiveActivityDescriptor) -> AnyNotchLiveActivity

    private let center: LiveActivityCenter
    private let changes: AnyPublisher<Void, Never>
    private let inputs: () -> OSDActivityInputs
    private let content: Content
    private let enqueue: ReconcilingActivitySource<OSDActivity>.Enqueue
    private var subscription: AnyCancellable?
    private var started = false
    private lazy var reconciler = ReconcilingActivitySource<OSDActivity>(
        center: center,
        activities: { [weak self] in
            guard let self else { return [] }
            let inputs = self.inputs()
            return inputs.eligibleDisplayIDs.map { displayID in
                let descriptor = LiveActivityDescriptor(
                    id: LiveActivityID(namespace: "boringnotch", name: "osd.\(displayID)"), priority: 200,
                    presentation: .interrupt, displayScope: .displays([displayID]), participatesInCycling: false
                )
                return OSDActivity(modelIdentity: inputs.modelIdentity, content: self.content(displayID, descriptor))
            }
        },
        enqueue: enqueue
    )

    init(
        center: LiveActivityCenter,
        changes: AnyPublisher<Void, Never>,
        inputs: @escaping () -> OSDActivityInputs,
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
