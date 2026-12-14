// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Harsh Vardhan Goswami (@theboringhumane).

import Combine
import Defaults
import KeyboardShortcuts
import SwiftUI

/// One app-lifetime owner, aggregating actual desktop hosts without activating them.
@MainActor
final class TabSwitchingController {
    private let manager: NotchWindowManager
    private let coordinator = BoringViewCoordinator.shared
    private var subscriptions = Set<AnyCancellable>()
    private struct Host {
        let window: NSWindow
        let model: BoringViewModel
        var open: Bool
        var observation: AnyCancellable?
    }
    private var hosts: [ObjectIdentifier: Host] = [:]
    private var registrations: TabSwitchingRegistrations?
    private var enabled = Defaults[.tabSwitchingEnabled]
    private var modifier = Defaults[.tabSwitchingModifier]
    private var compact = Defaults[.compactMode]
    private var shelf = Defaults[.boringShelf]
    private var shelfEmpty = ShelfStateViewModel.shared.isEmpty
    private var notification = SystemNotificationManager.shared.activeNotification != nil
    private var hello = BoringViewCoordinator.shared.helloAnimationRunning
    private var session = LiveActivityCenter.shared.session
    private var extensionTabs = ExtensionTabRegistry.shared.tabs

    init(manager: NotchWindowManager) { self.manager = manager }

    func start() {
        guard registrations == nil else { return }
        let names = KeyboardShortcuts.Name.tabSwitching
        registrations = TabSwitchingRegistrations(
            disable: { KeyboardShortcuts.disable($0.map { names[$0] }) },
            bind: { action, modifier in
                let keys: [KeyboardShortcuts.Key] = [.one, .two, .three, .four, .five, .six, .seven, .eight, .nine, .zero, .leftBracket, .rightBracket]
                var flags: NSEvent.ModifierFlags
                switch modifier {
                case .command: flags = .command
                case .option: flags = .option
                case .control: flags = .control
                }
                if action >= 10 { flags.insert(.shift) }
                KeyboardShortcuts.setShortcut(.init(keys[action], modifiers: flags), for: names[action])
            },
            enable: { KeyboardShortcuts.enable($0.map { names[$0] }) })
        // All names are disabled before handlers are installed (including saved bindings).
        for action in TabSwitchingRegistrations.actions {
            KeyboardShortcuts.onKeyDown(for: names[action]) { [weak self] in self?.perform(action) }
        }
        manager.onTabWorkspaceChanged = { [weak self] in self?.refreshHosts() }
        Defaults.publisher(.tabSwitchingEnabled).sink { [weak self] in
            self?.enabled = $0.newValue
            self?.reconcile()
        }.store(in: &subscriptions)
        Defaults.publisher(.tabSwitchingModifier).sink { [weak self] in
            self?.modifier = $0.newValue
            self?.reconcile()
        }.store(in: &subscriptions)
        Defaults.publisher(.compactMode).sink { [weak self] in
            self?.compact = $0.newValue
            self?.reconcile()
        }.store(in: &subscriptions)
        Defaults.publisher(.boringShelf).sink { [weak self] in
            self?.shelf = $0.newValue
            self?.reconcile()
        }.store(in: &subscriptions)
        ExtensionTabRegistry.shared.$tabs.sink { [weak self] in
            self?.extensionTabs = $0
            self?.reconcile()
        }.store(in: &subscriptions)
        ShelfStateViewModel.shared.$items.sink { [weak self] in
            self?.shelfEmpty = $0.isEmpty
            self?.reconcile()
        }.store(in: &subscriptions)
        SystemNotificationManager.shared.$activeNotification.sink { [weak self] in
            self?.notification = $0 != nil
            self?.reconcile()
        }.store(in: &subscriptions)
        coordinator.$helloAnimationRunning.sink { [weak self] in
            self?.hello = $0
            self?.reconcile()
        }.store(in: &subscriptions)
        LiveActivityCenter.shared.$session.sink { [weak self] in
            self?.session = $0
            self?.reconcile()
        }.store(in: &subscriptions)
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).sink { [weak self] _ in
            self?.reconcile()
        }.store(in: &subscriptions)
        for name in [NSWindow.didChangeScreenNotification, NSApplication.didChangeScreenParametersNotification,
                     NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
                     NSWindow.didChangeOcclusionStateNotification,
                     NSApplication.didHideNotification, NSApplication.didUnhideNotification] {
            NotificationCenter.default.publisher(for: name).sink { [weak self] _ in
                self?.reconcile()
            }.store(in: &subscriptions)
        }
        refreshHosts()
    }

    private func refreshHosts() {
        let actual = manager.tabWorkspaceHosts
        let ids = Set(actual.map { ObjectIdentifier($0.0) })
        hosts = hosts.filter { ids.contains($0.key) }
        for (window, model) in actual {
            let id = ObjectIdentifier(window)
            guard hosts[id] == nil else { continue }
            hosts[id] = Host(window: window, model: model, open: model.notchState == .open)
            // sink delivers @Published's initial value before returning; do not hold a hosts modify access.
            let observation = model.$notchState.sink { [weak self, weak window] state in
                guard let self, let window, self.hosts[id]?.window === window else { return }
                // @Published is willSet: consume the emitted state, including close vetoes.
                self.hosts[id]?.open = state == .open
                self.reconcile()
            }
            hosts[id]?.observation = observation
        }
        reconcile()
    }

    private var availableTabs: [NotchViews] {
        let extensions = extensionTabs.filter { $0.supports(compact ? .compact : .regular) }
        let tabs = NotchTabSwitching.tabs(shelfEnabled: shelf, extensionIDs: extensions.map(\.id))
        let snapshots = hosts.values.map { host -> TabSwitchingAvailability.Host in
            let window = host.window
            let panel = window as? BoringNotchSkyLightWindow
            let connected = window.screen?.displayUUID.map { NSScreen.screen(withUUID: $0) != nil } ?? false
            return .init(open: host.open, retiring: host.model.isRetiringDesktop,
                inputSuppressed: panel?.isInputSuppressed ?? true,
                visible: window.isVisible && !window.isMiniaturized && !NSApp.isHidden,
                alpha: Double(window.alphaValue),
                attached: window.contentView != nil && window.contentView?.window === window,
                connected: connected, withdrawn: panel?.tabWorkspaceWithdrawn ?? true)
        }
        let count = TabSwitchingAvailability.tabCount(enabled: enabled && !manager.isScreenLocked,
            session: session, workspaceReplaced: notification || hello,
            stripVisible: NotchTabVisibility.shouldShow(compactMode: compact, shelfEnabled: shelf,
                shelfIsEmpty: shelfEmpty, alwaysShowTabs: coordinator.alwaysShowTabs,
                hasExtensionTabs: !extensions.isEmpty), hosts: snapshots, tabs: tabs)
        return count == 0 ? [] : tabs
    }

    private func reconcile() {
        registrations?.update(tabCount: availableTabs.count, modifier: modifier)
    }

    private func perform(_ action: Int) {
        let tabs = availableTabs
        guard let next = NotchTabSwitching.selection(action: action, tabs: tabs, current: coordinator.currentView),
              next != coordinator.currentView else { return }
        withAnimation(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .smooth) {
            coordinator.currentView = next
        }
    }

    func stop() {
        registrations?.stop()
        for name in KeyboardShortcuts.Name.tabSwitching { KeyboardShortcuts.removeHandler(for: name) }
        subscriptions.removeAll()
        hosts.removeAll()
        manager.onTabWorkspaceChanged = nil
        registrations = nil
    }
}
