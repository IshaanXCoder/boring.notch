// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Harsh Vardhan Goswami (@theboringhumane).
// Attribution applies to the extension platform contributions.

import AppKit
import Combine

@MainActor
protocol LockScreenWidgetSecureHost: AnyObject {
    func install(_ container: LockScreenWidgetContainer)
    func setFrame(_ frame: CGRect)
    func show(duration: TimeInterval)
    func disableInput()
    func fadeOut(duration: TimeInterval, completion: @escaping @MainActor () -> Void)
    /// Detach native content, undelegate, order out, then close.
    func close()
}

/// Owns secure surfaces independently of desktop notch windows and Settings previews.
@MainActor
final class LockScreenWidgetSecurePresentationController {
    private final class Mount {
        let token = UUID()
        let identity: LockScreenWidgetMountID
        let container: LockScreenWidgetContainer
        let host: any LockScreenWidgetSecureHost
        var waiting = true
        var completingEntrance = false
        var entrance: AnyCancellable?

        init(identity: LockScreenWidgetMountID, container: LockScreenWidgetContainer,
             host: any LockScreenWidgetSecureHost) {
            self.identity = identity
            self.container = container
            self.host = host
        }
    }

    private let registry: LockScreenWidgetRegistry
    private let center: LiveActivityCenter
    private let snapshot: () -> LockScreenWidgetPresentationSnapshot
    private let makeHost: () -> any LockScreenWidgetSecureHost
    private let reduceMotion: () -> Bool
    private let scheduleEntrance: (TimeInterval, @escaping @MainActor () -> Void) -> AnyCancellable
    // Unique retirement tokens prevent stale completions from touching newer hosts.
    private var retiring: [UUID: Mount] = [:]
    private var subscriptions = Set<AnyCancellable>()
    private var mounts: [LockScreenWidgetIdentity: Mount] = [:]
    // NULL is stable for the current eligible identity, without retaining an empty host.
    private var suppressed = Set<LockScreenWidgetMountID>()
    private var session = LiveActivitySessionState()
    private var started = false
    private var activated = false
    private var reconciling = false
    private var pending = false
    private var epoch = UUID()

    init(registry: LockScreenWidgetRegistry, center: LiveActivityCenter,
         snapshot: @escaping () -> LockScreenWidgetPresentationSnapshot,
         makeHost: @escaping () -> any LockScreenWidgetSecureHost,
         reduceMotion: @escaping () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion },
         scheduleEntrance: @escaping (TimeInterval, @escaping @MainActor () -> Void) -> AnyCancellable = { delay, action in
             let work = DispatchWorkItem { MainActor.assumeIsolated { action() } }
             DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
             return AnyCancellable { work.cancel() }
         }) {
        self.registry = registry
        self.center = center
        self.snapshot = snapshot
        self.makeHost = makeHost
        self.reduceMotion = reduceMotion
        self.scheduleEntrance = scheduleEntrance
    }

    deinit {
        MainActor.assumeIsolated {
            for mount in Array(mounts.values) + Array(retiring.values) {
                mount.entrance?.cancel()
                mount.host.disableInput()
                mount.container.unmount()
                mount.host.close()
            }
        }
    }

    func start(changes: AnyPublisher<Void, Never> = Empty().eraseToAnyPublisher()) {
        guard !started else { return }
        started = true
        epoch = UUID()
        session = center.session
        // @Published emits before storage changes. Restrictive session gates use
        // the emitted value immediately; catalogue/configuration reads are queued.
        center.$session.sink { [weak self] value in
            guard let self, self.started else { return }
            let relocking = value.isLocked && !self.session.isLocked
            self.session = value
            if !value.isLocked { self.activated = false }
            if !value.isAwake || !value.isSessionActive || relocking {
                self.withdraw()
            } else if !self.allowed {
                self.withdrawActive()
            } else { self.scheduleRefresh() }
        }.store(in: &subscriptions)
        registry.$offerings.sink { [weak self] _ in
            // Entries and native detachment already changed before @Published emits;
            // offerings itself is still prechange. Reauthorize against entries.
            self?.closeRevokedHosts()
            self?.scheduleRefresh()
        }
            .store(in: &subscriptions)
        changes.receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.scheduleRefresh() }.store(in: &subscriptions)
    }

    /// Call only AFTER desktop lock cleanup, not when the session first locks.
    func activateAfterDesktopCleanup() {
        guard started else { return }
        drainRetiring()
        suppressed.removeAll()
        activated = true
        refresh()
    }

    /// Called inside ExtensionManager's restoreDesktop closure: unlock callbacks
    /// still see secure content. Start a passive exit and return synchronously;
    /// a brief fading visual over the restored desktop is intentional.
    func withdrawBeforeDesktopRestore() {
        activated = false
        guard started, session.isAwake, session.isSessionActive, !reduceMotion() else {
            withdraw()
            return
        }
        epoch = UUID()
        suppressed.removeAll()
        let old = Array(mounts.values)
        mounts.removeAll()
        // Track and disable every host before invoking any transition callbacks.
        let tokens = old.filter { !$0.waiting }.map { mount -> UUID in
            let token = UUID()
            retiring[token] = mount
            mount.host.disableInput()
            mount.container.authorizeMouseButtons(false)
            return token
        }
        for mount in old where mount.waiting { close(mount) }
        for token in tokens {
            guard let mount = retiring[token] else { continue }
            mount.host.fadeOut(duration: 0.1) { [weak self] in
                self?.finishRetirement(token)
            }
        }
    }

    func stop() {
        started = false
        activated = false
        subscriptions.removeAll()
        withdraw()
    }

    private var allowed: Bool {
        started && activated && session.isLocked && session.isAwake && session.isSessionActive
    }

    private func scheduleRefresh() {
        guard started else { return }
        let token = epoch
        DispatchQueue.main.async { [weak self] in
            guard let self, self.started, self.epoch == token else { return }
            self.refresh()
        }
    }

    private func withdraw() {
        epoch = UUID() // Invalidate all queued work and in-flight factory results.
        withdrawActive()
        drainRetiring()
    }

    private func close(_ mount: Mount) {
        let entrance = mount.entrance
        mount.entrance = nil
        entrance?.cancel()
        mount.host.disableInput()
        mount.container.unmount()
        mount.host.close()
    }

    private func withdrawActive() {
        suppressed.removeAll()
        let old = Array(mounts.values)
        mounts.removeAll()
        for mount in old { close(mount) }
    }

    private func finishRetirement(_ token: UUID) {
        guard let mount = retiring.removeValue(forKey: token) else { return }
        close(mount)
    }

    private func drainRetiring() {
        let old = Array(retiring.values)
        retiring.removeAll()
        for mount in old { close(mount) }
    }

    private func closeRevokedHosts() {
        suppressed = suppressed.filter {
            registry.mountIdentity(for: $0.widget, context: $0.context) == $0
        }
        func revoked(_ mount: Mount) -> Bool {
            registry.mountIdentity(for: mount.identity.widget, context: mount.identity.context) != mount.identity
        }
        let activeKeys = mounts.filter { revoked($0.value) }.map(\.key)
        let retiredKeys = retiring.filter { revoked($0.value) }.map(\.key)
        for key in activeKeys {
            if let mount = mounts.removeValue(forKey: key) { close(mount) }
        }
        for key in retiredKeys { finishRetirement(key) }
    }

    func refresh() {
        guard started else { return }
        guard !reconciling else { pending = true; return }
        reconciling = true
        defer { reconciling = false }
        repeat {
            pending = false
            reconcile()
        } while pending && started
    }

    private func reconcile() {
        guard allowed else { withdrawActive(); return }
        let desired = snapshot().eligible
        let authorized = desired.compactMap { presentation -> (LockScreenWidgetResolvedPresentation, LockScreenWidgetMountID)? in
            guard let id = presentation.mountIdentity(in: registry, purpose: .lockScreen) else { return nil }
            return (presentation, id)
        }
        suppressed.formIntersection(authorized.map { $0.1 })
        let obsolete = mounts.keys.filter { key in
            !authorized.contains { $0.1 == mounts[key]?.identity }
        }
        for key in obsolete {
            guard let mount = mounts.removeValue(forKey: key) else { continue }
            close(mount)
        }
        for (presentation, identity) in authorized {
            guard allowed else { return }
            // Earlier factories and obsolete-mount teardown may change eligibility
            // or context without changing the session gates.
            guard let eligible = snapshot().eligible.first(where: { $0.identity == presentation.identity }),
                  eligible.mountIdentity(in: registry, purpose: .lockScreen) == identity else { continue }
            if let mount = mounts[presentation.identity], mount.identity == identity {
                mount.host.setFrame(eligible.globalFrame)
                continue
            }
            guard !suppressed.contains(identity) else { continue }
            let token = epoch
            let container = registry.mount(identity)
            // Factories/native view loading may stop us, change configuration, or
            // withdraw their own publication. A saved snapshot is never authority.
            guard allowed, epoch == token,
                  let current = snapshot().eligible.first(where: { $0.identity == presentation.identity }),
                  current.mountIdentity(in: registry, purpose: .lockScreen) == identity else {
                container.unmount()
                continue
            }
            guard container.content != nil else {
                suppressed.insert(identity)
                container.unmount()
                continue
            }
            let host = makeHost()
            guard allowed, epoch == token else {
                container.unmount()
                host.close()
                continue
            }
            let mount = Mount(identity: identity, container: container, host: host)
            mounts[presentation.identity] = mount
            container.authorizeMouseButtons(false)
            host.disableInput()
            host.install(container)
            guard allowed, epoch == token, mounts[presentation.identity]?.container === container else { continue }
            // Attaching a native view to a window can also invoke provider code.
            guard let latest = snapshot().eligible.first(where: { $0.identity == presentation.identity }),
                  latest.mountIdentity(in: registry, purpose: .lockScreen) == identity else {
                mounts.removeValue(forKey: presentation.identity)
                close(mount)
                continue
            }
            host.setFrame(latest.globalFrame)
            if reduceMotion() {
                finishEntrance(presentation.identity, token: mount.token, epoch: token)
            } else {
                let mountToken = mount.token
                let cancellation = scheduleEntrance(0.25) { [weak self] in
                    self?.finishEntrance(presentation.identity, token: mountToken, epoch: token)
                }
                // An injected scheduler may complete or withdraw synchronously.
                if mounts[presentation.identity] === mount, mount.waiting {
                    mount.entrance = cancellation
                } else {
                    cancellation.cancel()
                }
            }
        }
    }

    private func finishEntrance(_ key: LockScreenWidgetIdentity, token: UUID, epoch capturedEpoch: UUID) {
        guard let mount = mounts[key], mount.token == token, mount.waiting, !mount.completingEntrance,
              epoch == capturedEpoch else { return }
        mount.completingEntrance = true
        defer { mount.completingEntrance = false }
        let entrance = mount.entrance
        mount.entrance = nil
        entrance?.cancel()
        func currentPresentation() -> LockScreenWidgetResolvedPresentation? {
            guard allowed, epoch == capturedEpoch, mounts[key] === mount, mount.waiting,
                  let latest = snapshot().eligible.first(where: { $0.identity == key }),
                  latest.mountIdentity(in: registry, purpose: .lockScreen) == mount.identity,
                  mount.container.content != nil,
                  allowed, epoch == capturedEpoch, mounts[key] === mount, mount.waiting else { return nil }
            return latest
        }
        guard let latest = currentPresentation() else {
            if mounts[key] === mount { mounts.removeValue(forKey: key); close(mount) }
            return
        }
        mount.host.setFrame(latest.globalFrame)
        // Frame/native callbacks can synchronously revoke or replace this mount.
        guard currentPresentation() != nil else {
            if mounts[key] === mount { mounts.removeValue(forKey: key); close(mount) }
            return
        }
        mount.waiting = false // Consume before show can reenter.
        mount.container.authorizeMouseButtons(mount.identity.allowsSecureMouseButtons)
        mount.host.show(duration: reduceMotion() ? 0 : 0.15)
    }
}

#if !SWIFT_PACKAGE
import Defaults
import SkyLightWindow

/// Mouse-only built-in controls never grant focus or desktop-window reuse.
final class LockScreenWidgetSecurePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect // Geometry policy, not AppKit's visibleFrame, owns placement.
    }
}

@MainActor
final class LockScreenWidgetPanelHost: LockScreenWidgetSecureHost {
    private let panel: LockScreenWidgetSecurePanel
    private var closed = false
    private var delegated = false
    private var transition = UUID()

    init() {
        panel = LockScreenWidgetSecurePanel(contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isMovable = false
        panel.isMovableByWindowBackground = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.stationary, .ignoresCycle, .fullScreenAuxiliary]
        panel.level = .mainMenu + 3
        panel.sharingType = .none
        panel.animationBehavior = .none
    }

    func install(_ container: LockScreenWidgetContainer) {
        guard !closed else { return }
        panel.ignoresMouseEvents = true
        panel.contentViewController = container
    }

    func setFrame(_ frame: CGRect) {
        guard !closed else { return }
        panel.setFrame(frame, display: true)
    }

    func show(duration: TimeInterval) {
        guard !closed else { return }
        let token = UUID()
        transition = token
        panel.ignoresMouseEvents = !((panel.contentViewController as? LockScreenWidgetContainer)?.allowsSecureMouseButtons ?? false)
        panel.alphaValue = duration > 0 ? 0 : 1
        if !delegated {
            delegated = true
            SkyLightOperator.shared.delegateWindow(panel)
        }
        guard !closed, transition == token else { return }
        panel.orderFrontRegardless()
        guard !closed, transition == token, duration > 0 else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            panel.animator().alphaValue = 1
        }
    }

    func disableInput() {
        panel.ignoresMouseEvents = true
    }

    func fadeOut(duration: TimeInterval, completion: @escaping @MainActor () -> Void) {
        guard !closed else { completion(); return }
        disableInput()
        let token = UUID()
        transition = token
        guard duration > 0 else { panel.alphaValue = 0; completion(); return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.closed, self.transition == token else { return }
                completion()
            }
        }
    }

    func close() {
        guard !closed else { return }
        closed = true
        transition = UUID()
        panel.ignoresMouseEvents = true
        panel.contentViewController = nil
        panel.contentView = nil
        if delegated {
            SkyLightOperator.shared.undelegateWindow(panel)
            delegated = false
        }
        panel.orderOut(nil)
        panel.close()
    }
}

extension LockScreenWidgetSecurePresentationController {
    static func appController() -> LockScreenWidgetSecurePresentationController {
        LockScreenWidgetSecurePresentationController(registry: .shared, center: .shared, snapshot: {
            let configuration = (try? LockScreenWidgetConfigurationStore.load()) ?? .init()
            return LockScreenWidgetPresentationResolver.resolve(configuration: configuration,
                offerings: LockScreenWidgetRegistry.shared.offerings,
                display: LockScreenWidgetDisplayAdapter.selectedDisplay(),
                policy: .provisional, capabilities: .current)
        }, makeHost: { LockScreenWidgetPanelHost() })
    }

    func startAppObservation() {
        let changes = Defaults.publisher(.lockScreenWidgetConfiguration).map { _ in () }
            .merge(with: NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
                .map { _ in () })
            .eraseToAnyPublisher()
        start(changes: changes)
    }
}
#endif
