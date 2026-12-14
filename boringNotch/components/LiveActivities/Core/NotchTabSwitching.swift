// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Harsh Vardhan Goswami (@theboringhumane).

import Foundation

/// Shared by the strip and keyboard routing; extension publication order is retained.
enum NotchTabSwitching {
    static func tabs(shelfEnabled: Bool, extensionIDs: [ExtensionTabID]) -> [NotchViews] {
        [.home] + (shelfEnabled ? [.shelf] : []) + extensionIDs.map { .extensionTab($0) }
    }

    static func selection(action: Int, tabs: [NotchViews], current: NotchViews) -> NotchViews? {
        if action < 10 { return tabs.indices.contains(action) ? tabs[action] : nil }
        guard tabs.count >= 2 else { return nil }
        guard let index = tabs.firstIndex(of: current) else { return tabs.first }
        return tabs[(index + (action == 10 ? tabs.count - 1 : 1)) % tabs.count]
    }
}

/// Native host facts are snapshots, not pointer/key-window policy. All displays
/// share one selection, so any eligible host authorizes the same registrations.
struct TabSwitchingAvailability {
    struct Host {
        var open = false
        var retiring = false
        var inputSuppressed = false
        var visible = true
        var alpha: Double = 1
        var attached = true
        var connected = true
        var withdrawn = false

        var isAvailable: Bool {
            open && !retiring && !inputSuppressed && visible && alpha > 0
                && attached && connected && !withdrawn
        }
    }

    static func tabCount(enabled: Bool, session: LiveActivitySessionState,
                         workspaceReplaced: Bool, stripVisible: Bool,
                         hosts: [Host], tabs: [NotchViews]) -> Int {
        guard enabled, !session.isLocked, session.isAwake, session.isSessionActive,
              !workspaceReplaced, stripVisible, hosts.contains(where: \.isAvailable) else { return 0 }
        return tabs.count
    }
}

enum TabSwitchingModifier: String, CaseIterable, Identifiable {
    case command, option, control
    var id: String { rawValue }
    var title: String {
        switch self {
        case .command: return String(localized: "Command (⌘)")
        case .option: return String(localized: "Option (⌥)")
        case .control: return String(localized: "Control (⌃)")
        }
    }
}

/// Per-name registration ownership, independent of Carbon and native window hosting.
/// Actions 0...9 are keys 1...9,0; 10 and 11 cycle previous/next.
@MainActor
final class TabSwitchingRegistrations {
    private let disable: ([Int]) -> Void
    private let bind: (Int, TabSwitchingModifier) -> Void
    private let enable: ([Int]) -> Void
    private var modifier: TabSwitchingModifier?
    private var enabled = Set<Int>()
    static let actions = Array(0..<12)

    init(disable: @escaping ([Int]) -> Void, bind: @escaping (Int, TabSwitchingModifier) -> Void,
         enable: @escaping ([Int]) -> Void) {
        self.disable = disable
        self.bind = bind
        self.enable = enable
        disable(Self.actions)
    }

    func update(tabCount: Int, modifier: TabSwitchingModifier) {
        if self.modifier != modifier {
            disable(Self.actions)
            enabled.removeAll()
            for action in Self.actions { bind(action, modifier) }
            self.modifier = modifier
        }
        var desired = Set(0..<min(max(0, tabCount), 10))
        if tabCount >= 2 { desired.formUnion([10, 11]) }
        let removed = enabled.subtracting(desired).sorted()
        let added = desired.subtracting(enabled).sorted()
        if !removed.isEmpty { disable(removed) }
        if !added.isEmpty { enable(added) }
        enabled = desired
    }

    func stop() {
        disable(Self.actions)
        enabled.removeAll()
    }
}
