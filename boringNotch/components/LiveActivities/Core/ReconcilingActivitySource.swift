// Copyright (c) 2026 Harsh Vardhan Goswami (@theboringhumane).
// Attribution applies to the extension platform contributions.

import Combine
import Foundation

/// Owns registrations for a synchronous desired-state read. Source-specific observers
/// call invalidate(), and remain responsible for their own subscription lifetimes.
@MainActor
final class ReconcilingActivitySource<Activity: NotchLiveActivity & Equatable> {
    /// Must enqueue for later main-actor delivery, never invoke the action inline.
    typealias Enqueue = @MainActor (@escaping @MainActor () -> Void) -> AnyCancellable

    private struct Entry {
        let registration: NotchActivityRegistration
        var activity: Activity
    }

    private let center: LiveActivityCenter
    private let activities: () -> [Activity]
    private let enqueue: Enqueue
    private var entries: [LiveActivityID: Entry] = [:]
    private var started = false
    private var generation = UUID()
    private var pending: AnyCancellable?

    init(
        center: LiveActivityCenter,
        activities: @escaping () -> [Activity],
        enqueue: @escaping Enqueue = { action in
            let task = Task { @MainActor in
                guard !Task.isCancelled else { return }
                action()
            }
            return AnyCancellable { task.cancel() }
        }
    ) {
        self.center = center
        self.activities = activities
        self.enqueue = enqueue
    }

    func start() {
        guard !started else { return }
        started = true
        generation = UUID()
        reconcile()
    }

    /// Defer the read itself: objectWillChange / @Published may fire before storage.
    func invalidate() {
        guard started, pending == nil else { return }
        let generation = generation
        pending = enqueue { [weak self] in
            guard let self, self.started, self.generation == generation else { return }
            // Clear first so an invalidation during this pass schedules another read.
            self.pending = nil
            self.reconcile()
        }
    }

    func stop() {
        generation = UUID()
        started = false
        let pending = pending
        self.pending = nil
        let removed = entries
        entries.removeAll()
        // Detach ownership before unregister publishes synchronous callbacks.
        pending?.cancel()
        removed.values.forEach { $0.registration.unregister() }
    }

    private func reconcile() {
        guard started else { return }
        let generation = generation
        let desired = activities()
        guard started, self.generation == generation else { return }
        let desiredIDs = Set(desired.map(\.descriptor.id))
        for id in Array(entries.keys) where !desiredIDs.contains(id) {
            entries.removeValue(forKey: id)?.registration.unregister()
            guard started, self.generation == generation else { return }
        }
        for activity in desired {
            let id = activity.descriptor.id
            guard entries[id]?.activity != activity else { continue }
            do {
                if let entry = entries[id] {
                    try entry.registration.update(activity)
                    guard started, self.generation == generation else { return }
                    entries[id]?.activity = activity
                } else {
                    let registration = try center.register(activity)
                    guard started, self.generation == generation else {
                        registration.unregister()
                        return
                    }
                    entries[id] = Entry(registration: registration, activity: activity)
                }
            } catch {
                // Keep only successfully applied state; a later invalidation retries.
                NSLog("Could not reconcile live activity %@: %@", id.description, String(describing: error))
            }
            guard started, self.generation == generation else { return }
        }
    }
}
