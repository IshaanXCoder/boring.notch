// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Harsh Vardhan Goswami (@theboringhumane).
// Attribution applies to the extension platform contributions.

import Combine
import Foundation

/// App-issued identity for one provider lifetime (including built-in providers).
/// A reload must register a new generation, even when the provider ID is unchanged.
struct LowerSneakPeekOwner: Hashable, Sendable {
    let providerID: String
    fileprivate let generation: UUID
}

/// A token suitable for matching a delayed built-in timer or host dismissal.
/// Content IDs may be reused; only owner + sequence identify a publication.
struct LowerSneakPeekPublication: Equatable, Sendable {
    let owner: LowerSneakPeekOwner
    let sequence: UInt64
    let contentID: String
}

/// Independent lower lane: latest acceptance wins, with no candidates, restoration,
/// timers or controllers. The caller resolves currently hosted/eligible displays
/// before publishing; an empty set consumes a request without making it visible.
@MainActor
final class LowerSneakPeekStore: ObservableObject {
    static let shared = LowerSneakPeekStore()

    @Published private(set) var revision: UInt64 = 0

    private struct Runtime {
        let owner: LowerSneakPeekOwner
        var sequence: UInt64 = 0
    }

    private var runtimes: [String: Runtime] = [:]
    private var slots: [String?: LowerSneakPeekPublication] = [:]

    /// Replacing a runtime clears its slots before returning the new capability.
    func register(providerID: String) -> LowerSneakPeekOwner {
        if let previous = runtimes[providerID] { remove(previous.owner) }
        let owner = LowerSneakPeekOwner(providerID: providerID, generation: UUID())
        runtimes[providerID] = Runtime(owner: owner)
        return owner
    }

    func publication(for displayID: String?) -> LowerSneakPeekPublication? {
        slots[displayID]
    }

    /// Accepts an already validated snapshot. Nil content withdraws at the current
    /// or a higher sequence. Same-sequence content never changes IDs or targets,
    /// even after replacement, dismissal, invalidation or suppressed publication.
    /// Returns whether the snapshot was accepted, not whether it became visible.
    @discardableResult
    func publish(
        owner: LowerSneakPeekOwner,
        sequence: UInt64,
        contentID: String?,
        displays: Set<String?> = []
    ) -> Bool {
        guard var runtime = runtimes[owner.providerID], runtime.owner == owner,
              sequence <= 9_007_199_254_740_991,
              sequence >= runtime.sequence else { return false }
        if contentID != nil && sequence == runtime.sequence { return false }
        runtime.sequence = sequence
        runtimes[owner.providerID] = runtime

        var next = slots.filter { $0.value.owner != owner }
        if let contentID {
            let publication = LowerSneakPeekPublication(owner: owner, sequence: sequence, contentID: contentID)
            for display in displays { next[display] = publication }
        }
        replaceSlots(next)
        return true
    }

    /// Explicit withdrawal (e.g. a built-in timer). Never removes a newer
    /// publication, including a newer publication by the same owner.
    func withdraw(_ publication: LowerSneakPeekPublication) {
        replaceSlots(slots.filter { $0.value != publication })
    }

    /// Invalid snapshots clear only this runtime without forgetting its watermark.
    func clear(owner: LowerSneakPeekOwner) {
        replaceSlots(slots.filter { $0.value.owner != owner })
    }

    /// Host consumption/display departure never makes an old sequence replayable.
    func clear(displayID: String?) {
        var next = slots
        next.removeValue(forKey: displayID)
        replaceSlots(next)
    }

    func clearAll() { replaceSlots([:]) }

    /// Terminal teardown is generation-checked, so late cleanup from an old
    /// instance cannot remove the replacement runtime or its sequence watermark.
    func remove(_ owner: LowerSneakPeekOwner) {
        guard runtimes[owner.providerID]?.owner == owner else { return }
        clear(owner: owner)
        runtimes.removeValue(forKey: owner.providerID)
    }

    private func replaceSlots(_ next: [String?: LowerSneakPeekPublication]) {
        guard slots != next else { return }
        slots = next
        revision &+= 1
    }
}
