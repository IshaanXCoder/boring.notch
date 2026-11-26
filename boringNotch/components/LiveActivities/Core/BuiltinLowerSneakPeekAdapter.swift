// SPDX-License-Identifier: GPL-3.0-only
import Foundation

enum SneakContentType {
    case brightness, volume, backlight, music, mic, battery, download
}

/// Lower eligibility only. Raw requests remain available to inline/header consumers.
struct BuiltinLowerSneakPeekPolicy {
    var standardMusic: Bool
    var inlineOSD: Bool
    var osdEnabled: Bool

    func allows(_ type: SneakContentType) -> Bool {
        // Playback-change enablement belongs to MusicManager, not manual requests.
        if type == .music { return standardMusic }
        return type != .battery && !inlineOSD && osdEnabled
    }
}

/// No clocks or UI dependencies: the coordinator owns raw payloads and deadlines.
/// Each display is a distinct provider because store publication replaces all of
/// a provider's previous targets. Request IDs also guard raw-state expiry.
@MainActor
final class BuiltinLowerSneakPeekAdapter {
    struct Request: Equatable {
        let displayID: String
        let generation: UUID
    }
    private struct State {
        let owner: LowerSneakPeekOwner
        var sequence: UInt64 = 0
        var request: Request?
        var type: SneakContentType = .music
        var publication: LowerSneakPeekPublication?
    }
    private let store: LowerSneakPeekStore
    private var states: [String: State] = [:]

    init(store: LowerSneakPeekStore) { self.store = store }

    func begin(on displayID: String, type: SneakContentType,
               policy: BuiltinLowerSneakPeekPolicy, available: Bool = true) -> Request {
        // ':' cannot occur in a validated extension manifest ID.
        var state = states[displayID] ?? State(owner: store.register(providerID: "builtin:lower:\(displayID)"))
        if let old = state.publication { store.withdraw(old) }
        state.sequence += 1
        let request = Request(displayID: displayID, generation: UUID())
        state.request = request
        state.type = type
        state.publication = nil
        if available && policy.allows(type) {
            let publication = LowerSneakPeekPublication(owner: state.owner, sequence: state.sequence, contentID: String(describing: type))
            store.publish(owner: state.owner, sequence: state.sequence, contentID: publication.contentID, displays: [displayID])
            state.publication = publication
        }
        states[displayID] = state
        return request
    }

    /// True means the caller may expire the corresponding raw state as well.
    @discardableResult
    func end(_ request: Request) -> Bool {
        guard var state = states[request.displayID], state.request == request else { return false }
        if let publication = state.publication { store.withdraw(publication) }
        state.publication = nil
        state.request = nil
        states[request.displayID] = state
        return true
    }

    func hide(on displayID: String) {
        if let request = states[displayID]?.request { end(request) }
    }

    func isCurrent(on displayID: String) -> Bool {
        guard let publication = states[displayID]?.publication else { return false }
        return store.publication(for: displayID) == publication
    }

    /// Withdrawal is terminal for this request; relaxing preferences never replays.
    func reconcile(policy: BuiltinLowerSneakPeekPolicy) {
        for (display, var state) in states where !policy.allows(state.type) {
            if let publication = state.publication { store.withdraw(publication) }
            state.publication = nil
            states[display] = state
        }
    }

    func removeDisplays(except displays: Set<String>) {
        for display in Array(states.keys) where !displays.contains(display) {
            if let state = states.removeValue(forKey: display) { store.remove(state.owner) }
        }
    }

    func consumeClose(on displayID: String, wasOpen: Bool) {
        if wasOpen { store.clear(displayID: displayID) }
    }
}
