import Combine
import SwiftUI

struct BluetoothActivityInputs {
    let notice: BluetoothNotice?
    let eligibleDisplays: Set<String>
}

@MainActor
private struct BluetoothActivity: NotchLiveActivity, Equatable {
    let notice: BluetoothNotice
    let descriptor: LiveActivityDescriptor

    func leading(context: LiveActivityViewContext) -> some View {
        Image(systemName: notice.symbol).font(.system(size: 16))
            .foregroundStyle(notice.connected ? .blue : .gray)
    }
    func trailing(context: LiveActivityViewContext) -> some View {
        BluetoothNoticeLabel(notice: notice, maximumWidth: context.maximumSideWidth)
            .id(notice.sequence)
    }
}

@MainActor
final class BluetoothActivitySource {
    private let center: LiveActivityCenter
    private let changes: AnyPublisher<Void, Never>
    private let inputs: () -> BluetoothActivityInputs
    private let enqueue: ReconcilingActivitySource<BluetoothActivity>.Enqueue
    private var subscription: AnyCancellable?
    private var started = false
    private lazy var reconciler = ReconcilingActivitySource<BluetoothActivity>(
        center: center,
        activities: { [weak self] in
            guard let self else { return [] }
            let input = self.inputs()
            guard let notice = input.notice, !input.eligibleDisplays.isEmpty else { return [] }
            return [BluetoothActivity(notice: notice, descriptor: LiveActivityDescriptor(
                id: LiveActivityID(namespace: "boringnotch", name: "bluetooth"), priority: 150,
                presentation: .interrupt, displayScope: .displays(input.eligibleDisplays),
                participatesInCycling: false))]
        }, enqueue: enqueue)

    init(center: LiveActivityCenter, changes: AnyPublisher<Void, Never>,
         inputs: @escaping () -> BluetoothActivityInputs,
         enqueue: @escaping @MainActor (@escaping @MainActor () -> Void) -> AnyCancellable = { action in
             let task = Task { @MainActor in
                 guard !Task.isCancelled else { return }
                 action()
             }
             return AnyCancellable { task.cancel() }
         }) {
        self.center = center
        self.changes = changes
        self.inputs = inputs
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
