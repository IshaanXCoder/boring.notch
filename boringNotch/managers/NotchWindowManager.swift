// Copyright (c) 2026 Harsh Vardhan Goswami (@theboringhumane).
// Attribution applies to the extension platform contributions.

//
//  NotchWindowManager.swift
//  boringNotch
//
//  SPDX-License-Identifier: GPL-3.0-only
//
//  Extracted from AppDelegate: all notch-window, per-screen view-model and
//  drag-detector lifecycle in one place. AppDelegate keeps app-lifecycle
//  glue (shortcuts, onboarding, termination) and forwards to this manager.
//

import Combine
import Defaults
import SwiftUI

@MainActor
final class NotchWindowManager {
    /// All per-screen state in one value — replaces the parallel
    /// windows/viewModels/dragDetectors dictionaries that previously had
    /// to be mutated in lockstep (a missed mutation leaked observers).
    struct ScreenContext {
        let viewModel: BoringViewModel
        var window: NSWindow?
        var dragDetector: DragDetector?
    }

    var onDesktopTargetsChanged: (() -> Void)?
    /// Separate synchronous path: hotkeys must be released before native teardown.
    var onTabWorkspaceChanged: (() -> Void)?

    var tabWorkspaceHosts: [(NSWindow, BoringViewModel)] {
        guard !isScreenLocked else { return [] }
        if Defaults[.displayMode] == .allDisplays {
            return contexts.values.compactMap { context in
                context.window.map { ($0, context.viewModel) }
            }
        }
        return primaryWindow.map { [($0, primaryViewModel)] } ?? []
    }

    func desktopHost(for model: BoringViewModel) -> NSWindow? {
        tabWorkspaceHosts.first { $0.1 === model }?.0
    }

    private func cancelShortcutCloseTimers() {
        primaryViewModel.cancelShortcutCloseTimer()
        for context in contexts.values { context.viewModel.cancelShortcutCloseTimer() }
    }

    /// Only actual desktop hosts, not every connected screen or secure window.
    var hostedDesktopDisplayIDs: Set<String> {
        guard !isScreenLocked else { return [] }
        let hosts: [(NSWindow?, String?)] = Defaults[.displayMode] == .allDisplays
            ? contexts.map { ($0.value.window, $0.key) }
            : [(primaryWindow, primaryViewModel.screenUUID)]
        return Set(hosts.compactMap { window, id in
            guard let window, window.isVisible, window.alphaValue > 0,
                  let id, reverseHandoffs.canRestoreDesktop(on: id),
                  NSScreen.screen(withUUID: id) != nil else { return nil }
            return id
        })
    }

    private func desktopTargetsChanged() {
        onTabWorkspaceChanged?()
        // Cleanup + recreation/reposition is one transaction. Read final hosts on
        // the next turn so incidental window replacement does not consume peeks.
        DispatchQueue.main.async { [weak self] in self?.onDesktopTargetsChanged?() }
    }

    private(set) var contexts: [String: ScreenContext] = [:] // UUID -> ScreenContext
    private(set) var primaryWindow: NSWindow?
    let primaryViewModel: BoringViewModel
    private var primaryDragDetector: DragDetector?

    var isScreenLocked: Bool { lockedPresentationState.isScreenLocked }
    private var windowScreenDidChangeObserver: Any?
    private var previousScreens: [NSScreen]?
    private struct LockedWindowConfiguration: Equatable {
        let frame: CGRect
        let safeAreaWidth: CGFloat
    }
    private struct LockedWindow {
        let window: BoringNotchSkyLightWindow
        let configuration: LockedWindowConfiguration
        let opening: LockedNotchOpening
        let retirement: LockedNotchRetirement
    }
    private var outgoingSecure: [String: LockedWindow] = [:]
    private var desktopUnlockEntrances = Set<String>()
    private var reverseHandoffs = ReverseNotchHandoffs()
    private var retirementEligibility: AnyCancellable?
    private var hasPendingUnlock: Bool { reverseHandoffs.isPending }
    private var lockedWindows: [String: LockedWindow] = [:]
    private var activitySubscriptions = Set<AnyCancellable>()
    // Transactions only gate async continuations (animation completions, queued
    // work). Lock/unlock/cleanup are entered from the run loop and never reenter
    // synchronously, so their bodies need no intermediate checks.
    private var lockedPresentationState = LockedNotchPresentationState()
    private let passiveHandoffs = PassiveNotchHandoffs()
    private var lockedNotchEnabled = Defaults[.showOnLockScreen]

    init(camera: CameraModel) {
        // Migrate saved heights before the initial view model reads notch sizing.
        LegacyNonNotchHeightMigration.applyIfNeeded()
        primaryViewModel = BoringViewModel(camera: camera)
        retirementEligibility = LiveActivityCenter.shared.observeRetirementEligibility { [weak self] in
            self?.revokeIneligibleRetirements()
        }
        LiveActivityCenter.shared.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.reconcileLockedWindows() }
            .store(in: &activitySubscriptions)
        // Published session values arrive before storage changes. Restrictive
        // transitions withdraw synchronously; the queued refresh handles entry.
        LiveActivityCenter.shared.$session
            .sink { [weak self] session in
                guard let self else { return }
                self.lockedPresentationState.session = session
                if !session.isAwake || !session.isSessionActive {
                    self.cancelShortcutCloseTimers()
                    self.passiveHandoffs.cancelAll()
                    self.cancelUnlock()
                }
                if !session.canPresentOnLockScreen { self.clearLockedWindows() }
                if !self.isScreenLocked && session.isAwake && session.isSessionActive {
                    let transaction = self.lockedPresentationState.currentTransaction
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.lockedPresentationState.isCurrent(transaction) else { return }
                        // Recover missing hosts, but never bypass secure retirement
                        // or replace healthy hosts on ordinary session emissions.
                        let hostsHaveContent = Defaults[.displayMode] == .allDisplays
                            ? NSScreen.screens.compactMap(\.displayUUID).map {
                                self.contexts[$0]?.window?.contentView != nil
                            }
                            : [self.primaryWindow?.contentView != nil]
                        if self.lockedPresentationState.needsDesktopRecovery(
                            hostsHaveContent: hostsHaveContent, pendingUnlock: self.hasPendingUnlock) {
                            self.adjustWindowPosition()
                        }
                    }
                }
            }
            .store(in: &activitySubscriptions)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)
            .sink { [weak self] _ in
                guard let self,
                      NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
                self.cancelUnlock()
                self.adjustWindowPosition()
                self.setupDragDetectors()
            }
            .store(in: &activitySubscriptions)
        Defaults.publisher(.showOnLockScreen)
            .sink { [weak self] change in
                self?.lockedNotchEnabled = change.newValue
                if !change.newValue {
                    self?.passiveHandoffs.cancelAll()
                    self?.cancelUnlock()
                    self?.clearLockedWindows()
                    if self?.isScreenLocked == false {
                        self?.adjustWindowPosition()
                        self?.setupDragDetectors()
                    }
                } else {
                    DispatchQueue.main.async { [weak self] in self?.reconcileLockedWindows() }
                }
            }
            .store(in: &activitySubscriptions)
    }

    // MARK: - Public lookups (preserve AppDelegate's old API shape)

    var windows: [String: NSWindow] {
        contexts.compactMapValues { $0.window }
    }

    var viewModels: [String: BoringViewModel] {
        contexts.mapValues { $0.viewModel }
    }

    var window: NSWindow? { primaryWindow }

    // MARK: - Screen lock / unlock

    func screenLocked() {
        let transaction = lockedPresentationState.beginTransition(locked: true)
        onTabWorkspaceChanged?()
        cancelUnlock()
        passiveHandoffs.cancelAll()
        withdrawDesktopHosts(transaction: transaction)
        clearLockedWindows()
        LiveActivityCenter.shared.updateSession(locked: true)
        cleanupDragDetectors()
        cleanupWindows(preservePassive: true)
        cleanupWindows(shouldInvert: true, preservePassive: true)
        lockedPresentationState.activateLockedHosting(for: transaction)
        reconcileLockedWindows()
    }

    func screenUnlocked() {
        let transaction = lockedPresentationState.beginTransition(locked: false)
        cancelUnlock()
        passiveHandoffs.cancelAll()
        let animate = lockedNotchEnabled && lockedPresentationState.session.isAwake &&
            lockedPresentationState.session.isSessionActive &&
            !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if animate {
            // Capture before synchronous session publication clears ordinary secure
            // hosting. The very same mounted tree becomes an outgoing renderer.
            desktopUnlockEntrances = Set(lockedWindows.keys)
            reverseHandoffs.begin(secureDisplays: Array(lockedWindows.keys))
            outgoingSecure = lockedWindows
            lockedWindows.removeAll()
            for entry in outgoingSecure.values {
                entry.retirement.begin()
                entry.opening.isRetiring = true
            }
        }
        LiveActivityCenter.shared.updateSession(locked: false)
        clearLockedWindows()
        reverseHandoffs.finishPreparation()
        for displayID in Array(outgoingSecure.keys) {
            // An earlier display's teardown can revoke another retirement.
            guard let entry = outgoingSecure[displayID] else { continue }
            guard entry.window.isVisible,
                  entry.opening.needsRetraction(safeAreaWidth: entry.configuration.safeAreaWidth),
                  entry.retirement.isEligible(center: .shared, displayID: displayID) else {
                finishSecureRetirement(on: displayID, window: entry.window, transaction: transaction)
                continue
            }
            withAnimation(StandardAnimations.close, completionCriteria: .removed) {
                entry.opening.isOpen = false
            } completion: { [weak self] in
                self?.finishSecureRetirement(on: displayID, window: entry.window, transaction: transaction)
            }
        }
        adjustWindowPosition(changeAlpha: true, preserveUnlock: true)
        setupDragDetectors()
    }

    private func finishSecureRetirement(on displayID: String, window: BoringNotchSkyLightWindow, transaction: UUID) {
        guard lockedPresentationState.isCurrent(transaction), outgoingSecure[displayID]?.window === window else { return }
        outgoingSecure.removeValue(forKey: displayID)
        closeLockedWindow(window)
        guard reverseHandoffs.releaseSecure(on: displayID), !reverseHandoffs.isPreparing else { return }
        adjustWindowPosition(changeAlpha: true, preserveUnlock: true)
        setupDragDetectors()
    }

    private func revokeIneligibleRetirements() {
        let transaction = lockedPresentationState.currentTransaction
        for (displayID, entry) in Array(outgoingSecure) where
            !entry.retirement.isEligible(center: .shared, displayID: displayID) {
            finishSecureRetirement(on: displayID, window: entry.window, transaction: transaction)
        }
    }

    private func cancelUnlock() {
        desktopUnlockEntrances.removeAll()
        let desktopWindows = [primaryWindow] + contexts.values.map(\.window)
        for window in desktopWindows {
            (window?.contentView as? any DesktopNotchInputHosting)?.finishEntrance()
        }
        reverseHandoffs.cancelAll()
        let secure = Array(outgoingSecure.values)
        outgoingSecure.removeAll()
        secure.forEach { closeLockedWindow($0.window) }
    }

    private func reconcileLockedWindows() {
        // Lock callbacks and desktop cleanup must finish before any secure entry.
        guard lockedPresentationState.isHostingActive else { return }
        let center = LiveActivityCenter.shared
        guard canPresentLockedWindows else {
            clearLockedWindows()
            return
        }
        let selected = NSScreen.screen(withUUID: BoringViewCoordinator.shared.selectedScreenUUID) ?? NSScreen.main
        let screens = Defaults[.displayMode] == .allDisplays ? NSScreen.screens : [selected].compactMap { $0 }
        var desiredDisplays = Set<String>()
        for screen in screens {
            guard let displayID = screen.displayUUID else { continue }
            desiredDisplays.insert(displayID)
            // Each display enters only after its own real desktop close settles.
            // No desktop host (or an already closed host) needs no wait.
            guard !passiveHandoffs.isRetiring(on: displayID) else { continue }
            let closedSize = getClosedNotchSize(screenUUID: displayID)
            let height = closedSize.height == 0 ? 10 : closedSize.height
            let width = min(windowSize.width, screen.frame.width)
            let frame = CGRect(x: screen.frame.midX - width / 2, y: screen.frame.maxY - height,
                               width: width, height: height)
            let configuration = LockedWindowConfiguration(frame: frame, safeAreaWidth: closedSize.width)
            if lockedWindows[displayID]?.configuration == configuration { continue }
            removeLockedWindow(on: displayID)
            let window = BoringNotchSkyLightWindow(contentRect: frame,
                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            window.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
            window.ignoresMouseEvents = true
            window.isInputSuppressed = true
            window.wantsKeyForTextInput = false
            let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            let opening = LockedNotchOpening(reduceMotion: reduceMotion)
            let retirement = LockedNotchRetirement()
            lockedWindows[displayID] = LockedWindow(window: window, configuration: configuration,
                                                   opening: opening, retirement: retirement)
            // Clearing, unlock adoption and replacement all detach this window
            // from `lockedWindows`, so identity alone authorizes queued entry.
            func stillOwnsWindow() -> Bool {
                canPresentLockedWindows && lockedWindows[displayID]?.window === window
            }
            window.alphaValue = 1
            var entranceScheduled = false
            window.contentView = NSHostingView(rootView: LockedNotchOpeningView(
                opening: opening, content: LockedLiveActivityView(
                    center: center, displayID: displayID, safeAreaWidth: closedSize.width,
                    height: height, maximumWidth: width, isEnabled: true, retirement: retirement,
                    cornerScale: Defaults[.cornerRadiusScaling] ? height / 38 : 1,
                    desktopIdleHeight: screen.safeAreaInsets.top > 0 ? height : 11,
                    onLayoutReady: { measuredWidth in
                        guard stillOwnsWindow() else { return }
                        if opening.measuredWidth != measuredWidth { opening.measuredWidth = measuredWidth }
                        guard !entranceScheduled else { return }
                        entranceScheduled = true
                        // Let the measured final frame commit before revealing.
                        // This is layout synchronization, not a timed entrance.
                        DispatchQueue.main.async {
                            guard stillOwnsWindow() else { return }
                            window.contentView?.layoutSubtreeIfNeeded()
                            window.enableSkyLight()
                            window.orderFrontRegardless()
                            // Reduce Motion starts open (see LockedNotchOpening).
                            guard !reduceMotion else { return }
                            withAnimation(StandardAnimations.close) { opening.isOpen = true }
                        }
                    }
                )
            ))
            window.setFrame(frame, display: true)
            // Mount and measure while unordered. The measured-layout callback
            // above owns entry; stable reconciles never replay it.
            window.contentView?.layoutSubtreeIfNeeded()
        }
        for displayID in Array(lockedWindows.keys) where !desiredDisplays.contains(displayID) {
            removeLockedWindow(on: displayID)
        }
    }

    private var canPresentLockedWindows: Bool {
        lockedPresentationState.canPresentLockedWindows && lockedNotchEnabled
    }

    private func removeLockedWindow(on displayID: String) {
        guard let window = lockedWindows.removeValue(forKey: displayID)?.window else { return }
        closeLockedWindow(window)
    }

    private func closeLockedWindow(_ window: BoringNotchSkyLightWindow) {
        window.alphaValue = 0
        window.disableSkyLight()
        window.orderOut(nil)
        window.contentView = nil
        window.close()
    }

    private func clearLockedWindows() {
        // Detach ownership first so queued entrances for these windows go inert.
        let windows = Array(lockedWindows.values)
        lockedWindows.removeAll()
        for entry in windows { closeLockedWindow(entry.window) }
    }

    // MARK: - Window lifecycle

    private func disableDesktopInput(_ window: NSWindow) {
        if primaryWindow === window { primaryViewModel.cancelShortcutCloseTimer() }
        for context in contexts.values where context.window === window {
            context.viewModel.cancelShortcutCloseTimer()
        }
        (window.contentView as? any DesktopNotchInputHosting)?.inputEnabled = false
        PassiveNotchHandoffs.disableDesktopInput(in: window) {
            if let panel = window as? BoringNotchSkyLightWindow {
                panel.isInputSuppressed = true
                panel.wantsKeyForTextInput = false
                panel.extensionTabInput.suppress()
            }
        }
        onTabWorkspaceChanged?()
    }

    private func discardPassiveHost(_ window: NSWindow) {
        disableDesktopInput(window)
        window.orderOut(nil)
        window.contentView = nil
        window.close()
        NotchSpaceManager.shared.notchSpace.windows.remove(window)
    }

    private func withdrawDesktopHosts(transaction: UUID) {
        let hosts: [(NSWindow, BoringViewModel)] =
            (primaryWindow.map { [($0, primaryViewModel)] } ?? [])
            + contexts.values.compactMap { context in
                context.window.map { ($0, context.viewModel) }
            }
        cancelShortcutCloseTimers()
        primaryWindow = nil
        for id in Array(contexts.keys) { contexts[id]?.window = nil }
        // Disable EVERY host before retaining/animating any actual desktop content.
        for (window, viewModel) in hosts {
            disableDesktopInput(window)
            viewModel.isRetiringDesktop = true
            NotchSpaceManager.shared.notchSpace.windows.remove(window)
        }
        for (window, viewModel) in hosts {
            guard lockedNotchEnabled, lockedPresentationState.session.isAwake,
                  lockedPresentationState.session.isSessionActive,
                  !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                  viewModel.notchState == .open,
                  window.isVisible, window.screen != nil,
                  let displayID = window.screen?.displayUUID ?? viewModel.screenUUID else {
                // Also force the model closed when sharing would normally veto it.
                viewModel.close()
                discardPassiveHost(window)
                continue
            }
            passiveHandoffs.start(displayID: displayID,
                cancel: { [weak self] in self?.discardPassiveHost(window) }, schedule: { completion in
                    // ContentView uses this lock-only close spring for its geometry.
                    // Wait for removal (settled visual), not an estimated timer.
                    withAnimation(StandardAnimations.lockClose, completionCriteria: .removed) {
                        viewModel.close()
                    } completion: {
                        completion()
                    }
                }, finish: { [weak self] in self?.discardPassiveHost(window) },
                didFinish: { [weak self] in
                    guard let self, self.lockedPresentationState.isCurrent(transaction),
                          self.canPresentLockedWindows else { return }
                    self.reconcileLockedWindows()
                })
        }
    }

    func cleanupWindows(shouldInvert: Bool = false, preservePassive: Bool = false) {
        if !preservePassive {
            passiveHandoffs.cancelAll()
            cancelUnlock()
        }
        defer { desktopTargetsChanged() }
        let shouldCleanupMulti = shouldInvert ? Defaults[.displayMode] != .allDisplays : Defaults[.displayMode] == .allDisplays

        if shouldCleanupMulti {
            for (uuid, context) in contexts {
                context.viewModel.cancelShortcutCloseTimer()
                if let window = context.window { disableDesktopInput(window) }
                context.window?.close()
                if let window = context.window {
                    NotchSpaceManager.shared.notchSpace.windows.remove(window)
                }
                context.dragDetector?.stopMonitoring()
                contexts.removeValue(forKey: uuid)
            }
        } else {
            primaryViewModel.cancelShortcutCloseTimer()
            primaryDragDetector?.stopMonitoring()
            primaryDragDetector = nil
            if let window = primaryWindow {
                disableDesktopInput(window)
                window.close()
                NotchSpaceManager.shared.notchSpace.windows.remove(window)
            }
            if let obs = windowScreenDidChangeObserver {
                NotificationCenter.default.removeObserver(obs)
                windowScreenDidChangeObserver = nil
            }
            primaryWindow = nil
        }

        // ensure OSD integration reflects the current window state
        BoringViewCoordinator.shared.applyOSDSources()
    }

    private func createBoringNotchWindow(for screen: NSScreen, with viewModel: BoringViewModel) -> NSWindow? {
        guard !isScreenLocked,
              lockedPresentationState.session.isAwake, lockedPresentationState.session.isSessionActive,
              screen.displayUUID.map({ reverseHandoffs.canRestoreDesktop(on: $0) }) ?? !hasPendingUnlock
        else { return nil }
        viewModel.cancelShortcutCloseTimer()
        let rect = NSRect(x: 0, y: 0, width: windowSize.width, height: windowSize.height)
        let styleMask: NSWindow.StyleMask = [.borderless, .nonactivatingPanel, .utilityWindow, .hudWindow]

        let window = BoringNotchSkyLightWindow(contentRect: rect, styleMask: styleMask, backing: .buffered, defer: false)

        // Ordinary ContentView windows never join the secure lock-screen space.
        window.disableSkyLight()
        window.onTabWorkspaceChanged = { [weak self] in self?.onTabWorkspaceChanged?() }

        // Keep the hosting view as the content root. A permanent full-window
        // crossfade wrapper changes native sizing and transparent-region input.
        viewModel.isRetiringDesktop = false
        let entrance = DesktopNotchEntrance(enabled:
            screen.displayUUID.map { desktopUnlockEntrances.contains($0) } == true &&
                !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        let hostingView = DesktopNotchHostingView(
            rootView: ContentView(extensionTabInput: window.extensionTabInput, desktopEntrance: entrance)
                .environmentObject(viewModel)
        )
        hostingView.onDetach = { [weak window] in window?.withdrawTabWorkspace() }
        hostingView.entrance = entrance
        // Keep the native expansion reservation independent of intrinsic sizing.
        hostingView.sizingOptions = []
        window.contentView = hostingView
        // Content installation can affect native sizing. Position the final
        // desktop host before its first reveal, including unlock restoration.
        positionWindow(window, on: screen)
        window.orderFrontRegardless()
        if let displayID = screen.displayUUID { desktopUnlockEntrances.remove(displayID) }
        NotchSpaceManager.shared.notchSpace.windows.insert(window)

        // Observe when the window's screen changes so we can update drag detectors.
        // Remove any previous observer first — recreating windows used to
        // overwrite the token and leak the earlier observer each cycle.
        if let obs = windowScreenDidChangeObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        windowScreenDidChangeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeScreenNotification,
            object: window,
            queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.setupDragDetectors()
                    self?.desktopTargetsChanged()
                }
        }
        return window
    }

    private func positionWindow(_ window: NSWindow, on screen: NSScreen, changeAlpha: Bool = false) {
        if changeAlpha {
            window.alphaValue = 0
        }

        let screenFrame = screen.frame
        window.setFrameOrigin(
            NSPoint(
                x: screenFrame.origin.x + (screenFrame.width / 2) - window.frame.width / 2,
                y: screenFrame.origin.y + screenFrame.height - window.frame.height
            ))
        (window.contentView as? any DesktopNotchInputHosting)?.updateInputPolicy(at: nil)
        window.alphaValue = 1
    }

    func adjustWindowPosition(changeAlpha: Bool = false, preserveUnlock: Bool = false) {
        passiveHandoffs.cancelAll()
        if !preserveUnlock { cancelUnlock() }
        defer { desktopTargetsChanged() }
        guard !isScreenLocked else { reconcileLockedWindows(); return }
        guard lockedPresentationState.session.isAwake, lockedPresentationState.session.isSessionActive else { return }
        let coordinator = BoringViewCoordinator.shared
        if Defaults[.displayMode] == .allDisplays {
            let currentScreenUUIDs = Set(NSScreen.screens.compactMap { $0.displayUUID })

            // Remove windows for screens that no longer exist
            for uuid in contexts.keys where !currentScreenUUIDs.contains(uuid) {
                contexts[uuid]?.viewModel.cancelShortcutCloseTimer()
                if let window = contexts[uuid]?.window {
                    disableDesktopInput(window)
                    window.close()
                    NotchSpaceManager.shared.notchSpace.windows.remove(window)
                }
                contexts[uuid]?.dragDetector?.stopMonitoring()
                contexts.removeValue(forKey: uuid)
            }

            // Create or update windows for all screens
            for screen in NSScreen.screens {
                guard let uuid = screen.displayUUID,
                      reverseHandoffs.canRestoreDesktop(on: uuid) else { continue }

                if contexts[uuid] == nil {
                    contexts[uuid] = ScreenContext(
                        viewModel: BoringViewModel(screenUUID: uuid, camera: primaryViewModel.camera),
                        window: nil,
                        dragDetector: nil
                    )
                }

                if contexts[uuid]?.window?.contentView == nil {
                    let viewModel = contexts[uuid]!.viewModel
                    if let window = createBoringNotchWindow(for: screen, with: viewModel) {
                        contexts[uuid]?.window = window
                    }
                }

                if let window = contexts[uuid]?.window {
                    let viewModel = contexts[uuid]!.viewModel
                    positionWindow(window, on: screen, changeAlpha: changeAlpha)

                    if viewModel.notchState == .closed {
                        viewModel.close()
                    }
                }
            }
        } else {
            let displayMode = Defaults[.displayMode]
            let selectedScreen: NSScreen?

            switch displayMode {
            case .preferredDisplay:
                selectedScreen = NSScreen.screen(withUUID: coordinator.preferredScreenUUID ?? "")
            case .fallbackIfPreferredUnavailable:
                selectedScreen = NSScreen.screen(withUUID: coordinator.preferredScreenUUID ?? "")
                    ?? NSScreen.main
            case .activeDisplay:
                selectedScreen = NSScreen.main
            case .allDisplays:
                return
            }

            guard let selectedScreen, let selectedUUID = selectedScreen.displayUUID else {
                primaryViewModel.cancelShortcutCloseTimer()
                if let window = primaryWindow {
                    primaryWindow = nil
                    discardPassiveHost(window)
                }
                return
            }

            guard reverseHandoffs.canRestoreDesktop(on: selectedUUID) else { return }
            coordinator.selectedScreenUUID = selectedUUID

            if primaryViewModel.screenUUID != selectedUUID {
                primaryViewModel.cancelShortcutCloseTimer()
            }
            primaryViewModel.screenUUID = selectedScreen.displayUUID
            primaryViewModel.notchSize = getClosedNotchSize(screenUUID: selectedScreen.displayUUID)

            if primaryWindow?.contentView == nil {
                if let window = createBoringNotchWindow(for: selectedScreen, with: primaryViewModel) {
                    primaryWindow = window
                }
            }

            if let window = primaryWindow {
                positionWindow(window, on: selectedScreen, changeAlpha: changeAlpha)

                if primaryViewModel.notchState == .closed {
                    primaryViewModel.close()
                }
            }
        }

        // windows might have been added/removed during the earlier logic –
        // update the OSD subsystems accordingly.
        coordinator.applyOSDSources()
    }

    func screenConfigurationDidChange() {
        let currentScreens = NSScreen.screens

        let screensChanged =
            currentScreens.count != previousScreens?.count
            || Set(currentScreens.compactMap { $0.displayUUID })
                != Set(previousScreens?.compactMap { $0.displayUUID } ?? [])
            || Set(currentScreens.map { $0.frame }) != Set(previousScreens?.map { $0.frame } ?? [])

        previousScreens = currentScreens

        if screensChanged {
            passiveHandoffs.cancelAll()
            cancelUnlock()
            clearLockedWindows()
            let transaction = lockedPresentationState.currentTransaction
            DispatchQueue.main.async { [weak self] in
                guard let self, self.lockedPresentationState.isCurrent(transaction) else { return }
                // Sync notch height with real value if mode is matchRealNotchSize
                syncNotchHeightIfNeeded()

                self.cleanupWindows()
                self.adjustWindowPosition()
                self.setupDragDetectors()
            }
        }
    }

    func noteInitialScreens() {
        previousScreens = NSScreen.screens
    }

    // MARK: - Drag detection

    func cleanupDragDetectors() {
        primaryDragDetector?.stopMonitoring()
        primaryDragDetector = nil
        for uuid in contexts.keys {
            contexts[uuid]?.dragDetector?.stopMonitoring()
            contexts[uuid]?.dragDetector = nil
        }
    }

    func setupDragDetectors() {
        cleanupDragDetectors()

        guard !isScreenLocked, !hasPendingUnlock, Defaults[.expandedDragDetection] else { return }

        if Defaults[.displayMode] == .allDisplays {
            for screen in NSScreen.screens {
                setupDragDetectorForScreen(screen)
            }
        } else {
            let preferredScreen: NSScreen? = primaryWindow?.screen
                ?? NSScreen.screen(withUUID: BoringViewCoordinator.shared.selectedScreenUUID)
                ?? NSScreen.main

            if let screen = preferredScreen {
                setupDragDetectorForScreen(screen)
            }
        }
    }

    private func setupDragDetectorForScreen(_ screen: NSScreen) {
        guard let uuid = screen.displayUUID else { return }
        // Per-display detectors belong to windows created by adjustWindowPosition.
        guard Defaults[.displayMode] != .allDisplays || contexts[uuid]?.window != nil else { return }

        let screenFrame = screen.frame
        let notchHeight = openNotchSize.height
        let notchWidth = openNotchSize.width

        // Create notch region at the top-center of the screen where an open notch would occupy
        let notchRegion = CGRect(
            x: screenFrame.midX - notchWidth / 2,
            y: screenFrame.maxY - notchHeight,
            width: notchWidth,
            height: notchHeight
        )

        let detector = DragDetector(notchRegion: notchRegion)

        detector.onDragEntersNotchRegion = { [weak self] in
            Task { @MainActor in
                self?.handleDragEntersNotchRegion(onScreen: screen)
            }
        }

        if Defaults[.displayMode] == .allDisplays {
            contexts[uuid]?.dragDetector = detector
        } else {
            primaryDragDetector = detector
        }
        detector.startMonitoring()
    }

    private func handleDragEntersNotchRegion(onScreen screen: NSScreen) {
        guard !isScreenLocked, !hasPendingUnlock, Defaults[.boringShelf] else { return }
        guard let uuid = screen.displayUUID else { return }

        let coordinator = BoringViewCoordinator.shared
        if Defaults[.displayMode] == .allDisplays, let viewModel = contexts[uuid]?.viewModel {
            if viewModel.open() {
                coordinator.currentView = .shelf
            }
        } else if Defaults[.displayMode] != .allDisplays, let windowScreen = primaryWindow?.screen, screen == windowScreen {
            if primaryViewModel.open() {
                coordinator.currentView = .shelf
            }
        }
    }

    // MARK: - Initial setup

    /// Creates the windows for the current configuration (previously inlined
    /// in applicationDidFinishLaunching).
    func prepareInitialWindows() {
        guard !isScreenLocked else { reconcileLockedWindows(); return }
        if Defaults[.displayMode] != .allDisplays {
            let viewModel = primaryViewModel
            if let screen = NSScreen.main ?? NSScreen.screens.first {
                primaryWindow = createBoringNotchWindow(for: screen, with: viewModel)
            }
            adjustWindowPosition(changeAlpha: true)
        } else {
            adjustWindowPosition(changeAlpha: true)
        }

        setupDragDetectors()
        noteInitialScreens()
    }

    func togglePopover(_ sender: Any?) {
        defer { desktopTargetsChanged() }
        guard !isScreenLocked, !hasPendingUnlock else { return }
        if primaryWindow?.isVisible == true {
            primaryWindow?.orderOut(nil)
        } else {
            primaryWindow?.orderFrontRegardless()
        }
    }

    func cleanup() {
        cancelShortcutCloseTimers()
        _ = lockedPresentationState.beginTransition(locked: false)
        activitySubscriptions.removeAll()
        retirementEligibility = nil
        cancelUnlock()
        passiveHandoffs.cancelAll()
        clearLockedWindows()
        cleanupDragDetectors()
        cleanupWindows()
    }
}
