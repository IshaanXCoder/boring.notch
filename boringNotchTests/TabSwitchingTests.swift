// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Harsh Vardhan Goswami (@theboringhumane).

import AppKit
import Combine
import SwiftUI
import XCTest
@testable import boringNotch

@MainActor
final class TabSwitchingTests: XCTestCase {
    private let ids = (0..<12).map { ExtensionTabID(providerID: "provider", localID: "tab\($0)") }

    func testOrderingNumberZeroAndOverflowCycling() {
        let tabs = NotchTabSwitching.tabs(shelfEnabled: true, extensionIDs: ids)
        XCTAssertEqual(tabs, [.home, .shelf] + ids.map { .extensionTab($0) })
        XCTAssertEqual(NotchTabSwitching.selection(action: 9, tabs: tabs, current: .home), tabs[9])
        XCTAssertEqual(NotchTabSwitching.selection(action: 10, tabs: tabs, current: .home), tabs.last)
        XCTAssertEqual(NotchTabSwitching.selection(action: 11, tabs: tabs, current: tabs.last ?? .home), .home)
        XCTAssertEqual(NotchTabSwitching.selection(action: 11, tabs: tabs, current: tabs[10]), tabs[11])
        XCTAssertEqual(NotchTabSwitching.tabs(shelfEnabled: false, extensionIDs: ids), [.home] + ids.map { .extensionTab($0) })
    }

    func testMissingSlotsAndStaleSelectionFallBackWithoutRedundantSelection() {
        let tabs: [NotchViews] = [.home, .shelf]
        XCTAssertNil(NotchTabSwitching.selection(action: 9, tabs: tabs, current: .home))
        XCTAssertNil(NotchTabSwitching.selection(action: 10, tabs: [.home], current: .home))
        XCTAssertEqual(NotchTabSwitching.selection(action: 11, tabs: tabs, current: .extensionTab(ids[0])), .home)
        XCTAssertEqual(NotchTabSwitching.selection(action: 10, tabs: tabs, current: .shelf), .home)
        XCTAssertEqual(NotchViews.extensionTab(ids[0]).reconciled(availableExtensionTabs: []), .home)
    }

    @MainActor
    private final class Recorder {
        var events: [String] = []
        var active = Set<Int>()
        func registrations() -> TabSwitchingRegistrations {
            TabSwitchingRegistrations(disable: { actions in
                self.events.append("disable:\(actions)")
                self.active.subtract(actions)
            }, bind: { action, modifier in
                XCTAssertTrue(self.active.isEmpty, "Bindings must change only after all feature names are disabled")
                self.events.append("bind:\(action):\(modifier.rawValue)")
            }, enable: { actions in
                self.events.append("enable:\(actions)")
                self.active.formUnion(actions)
            })
        }
    }

    // The app controller is Package-excluded. Mirror its value-type dictionary storage
    // and identity guard so initial delivery exercises Swift's runtime exclusivity checks.
    @MainActor
    private final class HostObservationFixture {
        final class Model {
            @Published var open = true
        }
        struct Host {
            let window: NSObject
            var open = false
            var observation: AnyCancellable?
        }
        var hosts: [ObjectIdentifier: Host] = [:]
        var delivered: [Bool] = []
        let registrations: TabSwitchingRegistrations

        init(registrations: TabSwitchingRegistrations) { self.registrations = registrations }

        func attach(window: NSObject, model: Model) {
            let id = ObjectIdentifier(window)
            hosts[id] = Host(window: window)
            let observation = model.$open.sink { [weak self, weak window] open in
                guard let self, let window, self.hosts[id]?.window === window else { return }
                self.hosts[id]?.open = open
                self.delivered.append(open)
                self.registrations.update(tabCount: open ? 2 : 0, modifier: .command)
            }
            hosts[id]?.observation = observation
        }
    }

    func testSynchronousPublishedDeliveryBeforeDictionaryObservationStorageAndCloseRelease() {
        let recorder = Recorder()
        let fixture = HostObservationFixture(registrations: recorder.registrations())
        let window = NSObject()
        let model = HostObservationFixture.Model()
        let id = ObjectIdentifier(window)

        fixture.attach(window: window, model: model)
        XCTAssertEqual(fixture.delivered, [true], "Initial delivery must not be deferred")
        XCTAssertEqual(fixture.hosts[id]?.open, true)
        XCTAssertNotNil(fixture.hosts[id]?.observation)
        XCTAssertEqual(recorder.active, [0, 1, 10, 11])

        model.open = false
        XCTAssertEqual(fixture.delivered, [true, false])
        XCTAssertEqual(fixture.hosts[id]?.open, false)
        XCTAssertTrue(recorder.active.isEmpty, "Close must release names before the setter returns")
        model.open = true
        XCTAssertFalse(recorder.active.isEmpty, "The stored observation must remain alive")
        fixture.hosts.removeAll()
        model.open = false
        XCTAssertEqual(fixture.delivered, [true, false, true], "Removing a host cancels its observation")
        fixture.registrations.stop()
    }

    func testOnlyExistingDigitsAndMeaningfulCycleAreRegistered() {
        let recorder = Recorder()
        let registrations = recorder.registrations()
        XCTAssertEqual(recorder.events.first, "disable:\(TabSwitchingRegistrations.actions)")
        registrations.update(tabCount: 1, modifier: .command)
        XCTAssertEqual(recorder.active, [0])
        registrations.update(tabCount: 2, modifier: .command)
        XCTAssertEqual(recorder.active, [0, 1, 10, 11])
        registrations.update(tabCount: 14, modifier: .command)
        XCTAssertEqual(recorder.active, Set(0..<12))
        registrations.update(tabCount: 0, modifier: .command)
        XCTAssertTrue(recorder.active.isEmpty)
        XCTAssertTrue(recorder.events.last?.hasPrefix("disable:") == true)
    }

    func testModifierReplacementDisablesBeforeBindingEvenWhileUnavailableAndStopReleases() {
        let recorder = Recorder()
        let registrations = recorder.registrations()
        registrations.update(tabCount: 4, modifier: .command)
        for modifier in TabSwitchingModifier.allCases {
            recorder.events.removeAll()
            registrations.update(tabCount: 4, modifier: modifier)
            if modifier != .command {
                XCTAssertEqual(recorder.events.first, "disable:\(TabSwitchingRegistrations.actions)")
                XCTAssertEqual(recorder.events.filter { $0.hasPrefix("bind:") }.count, 12)
            }
        }
        registrations.update(tabCount: 0, modifier: .control)
        recorder.events.removeAll()
        registrations.update(tabCount: 0, modifier: .command)
        XCTAssertEqual(recorder.events.first, "disable:\(TabSwitchingRegistrations.actions)")
        XCTAssertTrue(recorder.active.isEmpty)
        registrations.update(tabCount: 2, modifier: .command)
        registrations.stop()
        XCTAssertTrue(recorder.active.isEmpty)
    }

    func testEachRestrictiveHostTransitionActuallyDisablesRegistrations() {
        let recorder = Recorder()
        let registrations = recorder.registrations()
        let open = TabSwitchingAvailability.Host(open: true)
        var unavailable: [TabSwitchingAvailability.Host] = []
        var host = open; host.open = false; unavailable.append(host) // Closed / Sneak Peek
        host = open; host.visible = false; unavailable.append(host) // orderOut
        host = open; host.alpha = 0; unavailable.append(host)
        host = open; host.attached = false; unavailable.append(host)
        host = open; host.connected = false; unavailable.append(host)
        host = open; host.retiring = true; unavailable.append(host)
        host = open; host.inputSuppressed = true; unavailable.append(host)
        host = open; host.withdrawn = true; unavailable.append(host) // native close / detach
        for host in unavailable {
            registrations.update(tabCount: count(hosts: [open]), modifier: .command)
            XCTAssertFalse(recorder.active.isEmpty)
            recorder.events.removeAll()
            registrations.update(tabCount: count(hosts: [host]), modifier: .command)
            XCTAssertTrue(recorder.active.isEmpty)
            XCTAssertTrue(recorder.events.last?.hasPrefix("disable:") == true)
        }
        registrations.update(tabCount: count(hosts: []), modifier: .command)
        XCTAssertTrue(recorder.active.isEmpty)
    }

    func testGlobalRestrictionsAndTwoDisplayAggregation() {
        let open = TabSwitchingAvailability.Host(open: true)
        let closed = TabSwitchingAvailability.Host(open: false)
        XCTAssertEqual(count(hosts: [open, closed]), 2)
        XCTAssertEqual(count(hosts: [closed, open]), 2)
        XCTAssertEqual(count(hosts: [closed, closed]), 0)
        let recorder = Recorder()
        let registrations = recorder.registrations()
        let restrictedSessions = [LiveActivitySessionState(isLocked: true),
            LiveActivitySessionState(isAwake: false), LiveActivitySessionState(isSessionActive: false)]
        for session in restrictedSessions {
            registrations.update(tabCount: count(hosts: [open, open]), modifier: .command)
            registrations.update(tabCount: count(hosts: [open, open], session: session), modifier: .command)
            XCTAssertTrue(recorder.active.isEmpty)
        }
        for reason in 0..<3 {
            registrations.update(tabCount: count(hosts: [open]), modifier: .command)
            registrations.update(tabCount: count(hosts: [open], enabled: reason != 0,
                replaced: reason == 1, stripVisible: reason != 2), modifier: .command)
            XCTAssertTrue(recorder.active.isEmpty)
        }
        registrations.update(tabCount: count(hosts: [open, open]), modifier: .command)
        recorder.events.removeAll()
        registrations.update(tabCount: count(hosts: [closed, open]), modifier: .command)
        XCTAssertTrue(recorder.events.isEmpty, "One unavailable display must not release another's registrations")
    }

    private func count(hosts: [TabSwitchingAvailability.Host], enabled: Bool = true,
                       replaced: Bool = false, stripVisible: Bool = true,
                       session: LiveActivitySessionState = .init()) -> Int {
        TabSwitchingAvailability.tabCount(enabled: enabled, session: session,
            workspaceReplaced: replaced, stripVisible: stripVisible, hosts: hosts, tabs: [.home, .shelf])
    }

    func testNativeHostingDetachSynchronouslyReleasesNamesAndRetiredModelCannotReenable() {
        let recorder = Recorder()
        let registrations = recorder.registrations()
        var state = TabSwitchingAvailability.Host(open: true)
        let panel = NSPanel(contentRect: .init(x: 0, y: 0, width: 300, height: 100),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        let view = DesktopNotchHostingView(rootView: EmptyView())
        view.onDetach = {
            state.withdrawn = true
            registrations.update(tabCount: self.count(hosts: [state]), modifier: .command)
        }
        panel.contentView = view
        registrations.update(tabCount: count(hosts: [state]), modifier: .command)
        XCTAssertFalse(recorder.active.isEmpty)
        panel.contentView = nil
        XCTAssertTrue(state.withdrawn)
        XCTAssertTrue(recorder.active.isEmpty, "Do not wait for SwiftUI disappearance or a queued callback")
        // A retained old model can still emit open; terminal native withdrawal wins.
        state.open = true
        registrations.update(tabCount: count(hosts: [state]), modifier: .command)
        XCTAssertTrue(recorder.active.isEmpty)
        panel.close()
        registrations.stop()
    }

    func testAppWiringDefaultsNativeWithdrawalAndNoGlobalShortcutMutation() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func source(_ path: String) throws -> String {
            try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
        }
        let constants = try source("boringNotch/models/Constants.swift")
        XCTAssertTrue(constants.contains("Key<Bool>(\"tabSwitchingEnabled\", default: true)"))
        XCTAssertTrue(constants.contains("Key<TabSwitchingModifier>(\"tabSwitchingModifier\", default: .command)"))
        let controller = try source("boringNotch/Shortcuts/TabSwitchingController.swift")
        XCTAssertTrue(controller.contains("let observation = model.$notchState.sink { [weak self, weak window] state in"))
        XCTAssertTrue(controller.contains("self.reconcile()\n            }\n            hosts[id]?.observation = observation"))
        XCTAssertFalse(controller.contains("hosts[id]?.observation = model.$notchState.sink"))
        XCTAssertTrue(controller.contains("self.hosts[id]?.open = state == .open"))
        XCTAssertTrue(controller.contains("self.hosts[id]?.window === window else { return }"))
        XCTAssertTrue(controller.contains("hosts = hosts.filter { ids.contains($0.key) }"))
        XCTAssertTrue(controller.contains("self?.notification = $0 != nil\n            self?.reconcile()"))
        XCTAssertTrue(controller.contains("self?.session = $0\n            self?.reconcile()"))
        XCTAssertTrue(controller.contains("self?.hello = $0\n            self?.reconcile()"))
        XCTAssertFalse(controller.contains("receive(on:"))
        XCTAssertFalse(controller.contains("removeAllHandlers"))
        XCTAssertFalse(controller.contains("KeyboardShortcuts.isEnabled"))
        XCTAssertFalse(controller.contains("ignoresMouseEvents"))
        XCTAssertEqual(controller.components(separatedBy: "coordinator.currentView = next").count, 2)
        let native = try source("boringNotch/components/Notch/BoringNotchSkyLightWindow.swift")
        XCTAssertTrue(native.contains("override func close() {\n        withdrawTabWorkspace()"))
        XCTAssertTrue(native.contains("override func orderOut"))
        XCTAssertTrue(native.contains("override var contentView"))
        let manager = try source("boringNotch/managers/NotchWindowManager.swift")
        XCTAssertTrue(manager.contains("hostingView.onDetach = { [weak window] in window?.withdrawTabWorkspace() }"))
        XCTAssertTrue(manager.contains("private func desktopTargetsChanged() {\n        onTabWorkspaceChanged?()"))
        let app = try source("boringNotch/boringNotchApp.swift")
        let stop = try XCTUnwrap(app.range(of: "tabSwitchingController.stop()"))
        let providers = try XCTUnwrap(app.range(of: "ExtensionManager.shared.stop()"))
        XCTAssertLessThan(stop.lowerBound, providers.lowerBound)
    }
}
