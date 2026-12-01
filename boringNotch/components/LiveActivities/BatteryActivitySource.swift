import Combine
import SwiftUI

/// The discrete event that produced the label, not the streaming battery level.
enum BatteryActivityStatus: Equatable {
    case plugged(Bool)
    case lowPower(Bool)
    case charging(isCharging: Bool, level: Float)
}

struct BatteryActivityPresentation: Equatable {
    let status: BatteryActivityStatus
    let statusText: LocalizedStringKey
    let showPercentage: Bool
    let showWattage: Bool
}

struct BatteryActivityInputs {
    let modelIdentity: ObjectIdentifier
    let showsBatteryExpansion: Bool
    let notificationsEnabled: Bool
    let presentation: BatteryActivityPresentation

    var isEligible: Bool { showsBatteryExpansion && notificationsEnabled }
}

@MainActor
private struct BatteryActivity: NotchLiveActivity, Equatable {
    let modelIdentity: ObjectIdentifier
    let presentation: BatteryActivityPresentation
    let content: AnyNotchLiveActivity

    var descriptor: LiveActivityDescriptor { content.descriptor }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.modelIdentity == rhs.modelIdentity && lhs.presentation == rhs.presentation
    }

    func leading(context: LiveActivityViewContext) -> some View { content.leading(context: context) }
    func trailing(context: LiveActivityViewContext) -> some View { content.trailing(context: context) }
}

/// Observes only eligibility and immutable content. Telemetry stays in the views.
@MainActor
final class BatteryActivitySource {
    typealias Content = (BatteryActivityPresentation, LiveActivityDescriptor) -> AnyNotchLiveActivity

    private let center: LiveActivityCenter
    private let changes: AnyPublisher<Void, Never>
    private let inputs: () -> BatteryActivityInputs
    private let content: Content
    private let enqueue: ReconcilingActivitySource<BatteryActivity>.Enqueue
    private var subscription: AnyCancellable?
    private var started = false
    private lazy var reconciler = ReconcilingActivitySource<BatteryActivity>(
        center: center,
        activities: { [weak self] in
            guard let self else { return [] }
            let inputs = self.inputs()
            guard inputs.isEligible else { return [] }
            let descriptor = LiveActivityDescriptor(
                id: LiveActivityID(namespace: "boringnotch", name: "battery"), priority: 300,
                presentation: .interrupt, participatesInCycling: false
            )
            return [BatteryActivity(modelIdentity: inputs.modelIdentity, presentation: inputs.presentation,
                                    content: self.content(inputs.presentation, descriptor))]
        },
        enqueue: enqueue
    )

    init(
        center: LiveActivityCenter,
        changes: AnyPublisher<Void, Never>,
        inputs: @escaping () -> BatteryActivityInputs,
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
