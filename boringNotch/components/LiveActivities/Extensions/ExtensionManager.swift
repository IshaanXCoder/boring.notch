// Copyright (c) 2026 Harsh Vardhan Goswami (@theboringhumane).
// Attribution applies to the extension platform contributions.

//
//  ExtensionManager.swift
//  boringNotch
//
//  SPDX-License-Identifier: GPL-3.0-only
//

import AppKit
import Combine
import UniformTypeIdentifiers

@MainActor
final class ExtensionManager: ObservableObject {
    static let shared = ExtensionManager()
    @Published private(set) var installed: [ExtensionManifest] = []
    @Published private(set) var settingsControllers: [String: NSViewController] = [:]
    @Published var message: String?
    @Published private(set) var needsRestart = false
    @Published private(set) var isInstalling = false
    @Published private(set) var enabledIDs = Set<String>()

    private var runtimes: [String: ExtensionRuntime] = [:]
    private var subscriptions = Set<AnyCancellable>()
    private var workspaceObservers: [NSObjectProtocol] = []
    private var locked = false
    private var awake = true
    private var sessionActive = true
    private var artwork: String?
    private var lastArtwork: NSImage?
    private var started = false
    private var restartIDs = Set<String>()
    // Retired contexts stay alive so late cooperative callbacks can be rejected
    // by identity without dereferencing freed memory. Swift code stays loaded.
    private var retiredRuntimes: [ExtensionRuntime] = []
    private var activityRegistrations: [String: [String: NotchActivityRegistration]] = [:]
    private var activityValues: [String: [String: ExtensionActivityDescriptor]] = [:]
    // Plain host inputs keep the runtime adapter independent of windows/hardware.
    struct SneakPeekEligibility {
        var hostedDisplays: Set<String> = []
        var fullscreenSuppressedDisplays: Set<String> = []
    }
    var sneakPeekEligibility: () -> SneakPeekEligibility = { SneakPeekEligibility() }
    private var currentPeekEligibility = SneakPeekEligibility()
    private var restoringDesktop = false
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }
    private let lowerStore = LowerSneakPeekStore.shared
    private var peekOwners: [String: LowerSneakPeekOwner] = [:]
    private var peekTargets: [String: Set<String>] = [:]
    private var acceptedPeeks: [String: ExtensionSneakPeekSnapshot] = [:]

    func sneakPeekMount(publication: LowerSneakPeekPublication,
                        context: ExtensionSneakPeekLayoutContext) -> ExtensionSneakPeekMountID? {
        let id = publication.owner.providerID
        guard context.isValid, let display = context.displayID,
              lowerStore.publication(for: display) == publication,
              peekOwners[id] == publication.owner, let runtime = runtimes[id],
              peekTargets[id]?.contains(display) == true,
              eligiblePeekDisplays(for: id, in: currentPeekEligibility).contains(display) else { return nil }
        return ExtensionSneakPeekMountID(publication: publication, runtime: ObjectIdentifier(runtime), context: context)
    }

    /// Read-only authorization; never reconciles the registry from a view body.
    func sneakPeekController(for mount: ExtensionSneakPeekMountID) -> NSViewController? {
        let publication = mount.publication
        let id = publication.owner.providerID
        guard sneakPeekMount(publication: publication, context: mount.context) == mount,
              let runtime = runtimes[id], let accepted = acceptedPeeks[id],
              accepted.sequence == publication.sequence,
              accepted.sneakPeek?.id == publication.contentID,
              let fresh = try? runtime.sneakPeekSnapshot(), fresh == accepted else { return nil }
        return runtime.sneakPeekController(id: publication.contentID, context: mount.context, expected: accepted)
    }
    private enum Contribution: Hashable { case activities, tabs, sneakPeeks, lockScreenWidgets }
    private struct PendingContribution: Hashable {
        let providerID: String
        let generation: ObjectIdentifier
        let kind: Contribution
    }
    private var pendingContributionUpdates = Set<PendingContribution>()
    private var disabledIDs: Set<String> {
        get { Set(defaults.stringArray(forKey: "disabledExtensions") ?? []) }
        set { defaults.set(Array(newValue).sorted(), forKey: "disabledExtensions") }
    }
    private var artworkDisabled = Set<String>()
    private var inactiveIDs = Set<String>()

    private var directory: URL {
        #if DEBUG
        if ProcessInfo.processInfo.environment["BN_ALLOW_DEVELOPMENT_EXTENSIONS"] == "1",
           let path = ProcessInfo.processInfo.environment["BN_EXTENSION_TEST_DIRECTORY"] {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        #endif
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BoringNotch/Extensions", isDirectory: true)
    }

    func start() {
        guard !started else { return }
        started = true
        refresh()
        for manifest in installed where !disabledIDs.contains(manifest.id) {
            do { try load(manifest) } catch { report(error) }
        }
        MusicManager.shared.objectWillChange
            .debounce(for: .milliseconds(100), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.publishSnapshot() }
            .store(in: &subscriptions)
        for (name, event) in [(NSWorkspace.screensDidSleepNotification, "sleep"),
                              (NSWorkspace.screensDidWakeNotification, "wake"),
                              (NSWorkspace.sessionDidResignActiveNotification, "session-inactive"),
                              (NSWorkspace.sessionDidBecomeActiveNotification, "session-active")] {
            workspaceObservers.append(NSWorkspace.shared.notificationCenter.addObserver(
                forName: name, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    // Consume the latest unavailable snapshot before restoring eligibility.
                    if let self, !self.peeksAvailable { self.reconcileAllSneakPeeks() }
                    switch event {
                    case "wake":
                        self?.awake = true
                        LiveActivityCenter.shared.updateSession(awake: true)
                    case "sleep":
                        self?.awake = false
                        LiveActivityCenter.shared.updateSession(awake: false)
                    case "session-active":
                        self?.sessionActive = true
                        LiveActivityCenter.shared.updateSession(active: true)
                    case "session-inactive":
                        self?.sessionActive = false
                        LiveActivityCenter.shared.updateSession(active: false)
                    default: break
                    }
                    self?.sneakPeekEligibilityDidChange()
                    self?.publishSnapshot(force: true)
                    self?.send(event: event)
                    if let self, !self.peeksAvailable { self.reconcileAllSneakPeeks() }
                }
            })
        }
    }

    func setScreenLocked(_ value: Bool, restoreDesktop: () -> Void = {}) {
        // Consume unavailable requests before flipping the gate. Publications
        // from unlock callbacks belong to the restored desktop, not this cache.
        if !peeksAvailable { reconcileAllSneakPeeks() }
        locked = value
        restoringDesktop = !value
        if value { sneakPeekEligibilityDidChange() }
        if value {
            LiveActivityCenter.shared.updateSession(locked: true)
            publishSnapshot(force: true)
            send(event: "lock")
        } else {
            // Providers may capture their own visible region for an independent
            // exit animation. Keep the secure surface alive through this call.
            send(event: "unlock")
            restoreDesktop()
            LiveActivityCenter.shared.updateSession(locked: false)
            publishSnapshot(force: true)
            restoringDesktop = false
            refreshSneakPeekEligibility()
            reconcileAllSneakPeeks()
        }
        if !peeksAvailable { reconcileAllSneakPeeks() }
    }

    private func send(event: String) {
        runtimes.values.forEach { $0.send(event: event) }
    }

    private func load(_ manifest: ExtensionManifest) throws {
        guard runtimes[manifest.id] == nil else { return }
        guard !restartIDs.contains(manifest.id) else { throw ExtensionError.restartRequired }
        let runtime = try ExtensionRuntime(url: packageURL(manifest.id)) { [weak self] context, command, value in
            guard Thread.isMainThread, let context, let command else { return }
            let name = String(cString: command)
            MainActor.assumeIsolated {
                guard let manager = self,
                      let runtime = manager.runtimes.values.first(where: { $0.ownsCommandContext(context) }),
                      value.isFinite else { return }
                let productID = runtime.manifest.id
                if name == "activities.changed" {
                    manager.scheduleContributionUpdate(.activities, for: productID)
                    return
                }
                if name == "sneakPeeks.changed" {
                    manager.scheduleContributionUpdate(.sneakPeeks, for: productID)
                    return
                }
                if name == "lockScreenWidgets.changed" {
                    manager.scheduleContributionUpdate(.lockScreenWidgets, for: productID)
                    return
                }
                if name == "tabs.changed" {
                    manager.scheduleContributionUpdate(.tabs, for: productID)
                    return
                }
                if name == "presentation.artwork" {
                    manager.setArtworkRequested(value > 0, for: productID)
                    return
                }
                if name == "presentation.active" {
                    manager.setActive(value > 0, for: productID)
                    return
                }
                let music = MusicManager.shared
                switch name {
                case "media.toggle": music.playPause()
                case "media.next": music.nextTrack()
                case "media.previous": music.previousTrack()
                case "media.favorite": music.toggleFavoriteTrack()
                case "media.seek":
                    if value.isFinite { music.seek(to: min(max(0, value), music.songDuration)) }
                default: break
                }
            }
        }
        runtimes[manifest.id] = runtime
        if manifest.capabilities?.contains("sneakPeeks") == true {
            peekOwners[manifest.id] = lowerStore.register(providerID: manifest.id)
        }
        enabledIDs.insert(manifest.id)
        settingsControllers[manifest.id] = runtime.settingsController()
        publishSnapshot(force: true)
        // Establish restrictive session gates before the first lock event so a
        // re-enabled provider cannot briefly show while asleep or inactive.
        runtime.send(event: awake ? "wake" : "sleep")
        runtime.send(event: sessionActive ? "session-active" : "session-inactive")
        runtime.send(event: locked ? "lock" : "unlock")
        scheduleContributionUpdate(.activities, for: manifest.id)
        scheduleContributionUpdate(.tabs, for: manifest.id)
        scheduleContributionUpdate(.sneakPeeks, for: manifest.id)
        scheduleContributionUpdate(.lockScreenWidgets, for: manifest.id)
    }

    private func publishSnapshot(force: Bool = false) {
        let consumers = runtimes.filter { force || $0.value.manifest.receivesUpdates(
            locked: locked, awake: awake, sessionActive: sessionActive, requested: !inactiveIDs.contains($0.key)) }
        guard !consumers.isEmpty else {
            artwork = nil
            lastArtwork = nil
            return
        }
        let music = MusicManager.shared
        let needsArtwork = consumers.keys.contains { !artworkDisabled.contains($0) && !inactiveIDs.contains($0) &&
            runtimes[$0]?.manifest.receivesUpdates(locked: locked, awake: awake, sessionActive: sessionActive, requested: true) == true }
        if !needsArtwork {
            artwork = nil
            lastArtwork = nil
        } else if lastArtwork !== music.albumArt {
            lastArtwork = music.albumArt
            artwork = nil
            if let source = music.albumArt.cgImage(forProposedRect: nil, context: nil, hints: nil),
               let context = CGContext(data: nil, width: 600, height: 600, bitsPerComponent: 8, bytesPerRow: 0,
                                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                context.interpolationQuality = .medium
                context.draw(source, in: CGRect(x: 0, y: 0, width: 600, height: 600))
                if let image = context.makeImage() {
                    artwork = NSBitmapImageRep(cgImage: image)
                        .representation(using: .jpeg, properties: [.compressionFactor: 0.85])?.base64EncodedString()
                }
            }
        }
        let snapshot: [String: Any] = [
            "title": music.songTitle, "artist": music.artistName, "album": music.album,
            "duration": music.songDuration, "elapsed": music.estimatedPlaybackPosition(),
            "timestamp": Date().timeIntervalSince1970, "rate": music.playbackRate,
            "playing": music.isPlaying, "idle": music.isPlayerIdle,
            "artwork": artwork ?? "", "favorite": music.isFavoriteTrack,
            "canFavorite": music.canFavoriteTrack
        ]
        for (id, runtime) in consumers {
            var extensionSnapshot = snapshot
            let presentationAllowed = runtime.manifest.receivesUpdates(
                locked: locked, awake: awake, sessionActive: sessionActive, requested: !inactiveIDs.contains(id))
            extensionSnapshot["presentationAllowed"] = presentationAllowed
            extensionSnapshot["activitySurfaces"] = LiveActivitySurface.allCases.map(\.rawValue)
            extensionSnapshot["sneakPeekVersion"] = 1
            if artworkDisabled.contains(id) || !presentationAllowed {
                extensionSnapshot["artwork"] = ""
            }
            if let data = try? JSONSerialization.data(withJSONObject: extensionSnapshot) { runtime.send(snapshot: data) }
        }
    }

    private func setArtworkRequested(_ requested: Bool, for product: String) {
        let changed = requested ? artworkDisabled.remove(product) != nil : artworkDisabled.insert(product).inserted
        if changed { publishSnapshot(force: true) }
    }

    private func setActive(_ active: Bool, for id: String) {
        let changed = active ? inactiveIDs.remove(id) != nil : inactiveIDs.insert(id).inserted
        if changed { publishSnapshot(force: true) }
    }

    private func approvePublisher(_ publisher: ExtensionPublisher, manifest: ExtensionManifest) -> Bool {
        guard !ExtensionTrustStore.isApproved(publisher, for: manifest.id) else { return true }
        let alert = NSAlert()
        alert.messageText = "Install \(manifest.name)?"
        alert.informativeText = "Publisher: \(publisher.name) (\(publisher.teamID)). Extensions run inside Boring Notch and share its access. Only install extensions from developers you trust."
        alert.addButton(withTitle: "Install")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    func enable(_ manifest: ExtensionManifest) {
        guard !isInstalling else { return }
        do {
            let publisher = try ExtensionPackage.verifySignature(at: packageURL(manifest.id))
            guard approvePublisher(publisher, manifest: manifest) else { return }
            ExtensionTrustStore.approve(publisher, for: manifest.id)
            try load(manifest)
            disabledIDs.remove(manifest.id)
            message = "Extension enabled."
        } catch { report(error) }
    }

    func choosePackage() {
        let panel = NSOpenPanel()
        panel.title = "Install Boring Notch Extension"
        panel.allowedContentTypes = [UTType(importedAs: "theboringteam.bnplugin", conformingTo: .bundle), .zip]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { install(from: url) }
    }

    func install(
        from source: URL,
        expected: ExtensionInstallation.Requirement? = nil,
        completion: @escaping @MainActor () -> Void = {}
    ) {
        guard !isInstalling else {
            message = "Another extension is being installed. Try again when it finishes."
            completion()
            return
        }
        isInstalling = true
        message = nil
        let access = source.startAccessingSecurityScopedResource()
        let destinationDirectory = directory
        Task {
            defer {
                if access { source.stopAccessingSecurityScopedResource() }
                isInstalling = false
                completion()
            }
            do {
                // Keep extraction, copying and signature checks off the UI thread.
                let staged = try await Task.detached(priority: .userInitiated) {
                    try ExtensionInstallation.stage(source: source, directory: destinationDirectory, expected: expected)
                }.value
                defer { staged.cleanup() }
                try installStaged(staged)
            } catch { report(error) }
        }
    }

    private func installStaged(_ staged: ExtensionInstallation.StagedPackage) throws {
        let manifest = staged.manifest
        let publisher = staged.publisher
        let destination = packageURL(manifest.id)
        guard approvePublisher(publisher, manifest: manifest) else { return }
        let wasLoaded = runtimes[manifest.id] != nil || retiredRuntimes.contains { $0.manifest.id == manifest.id }
        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: staged.url)
        } else {
            try FileManager.default.moveItem(at: staged.url, to: destination)
        }
        ExtensionTrustStore.approve(publisher, for: manifest.id)
        disabledIDs.remove(manifest.id)
        refresh()
        if wasLoaded {
            stopRuntime(manifest.id)
            restartIDs.insert(manifest.id)
            needsRestart = true
            message = "Extension updated. Restart Boring Notch to use the new version."
        } else {
            try load(manifest)
            message = "Extension installed."
        }
    }

    func disable(_ manifest: ExtensionManifest) {
        guard !isInstalling else { return }
        disabledIDs.insert(manifest.id)
        stopRuntime(manifest.id)
        message = "Extension disabled."
    }

    func remove(_ manifest: ExtensionManifest) {
        guard !isInstalling else { return }
        do {
            try FileManager.default.trashItem(at: packageURL(manifest.id), resultingItemURL: nil)
            stopRuntime(manifest.id)
            ExtensionTrustStore.remove(manifest.id)
            disabledIDs.remove(manifest.id)
            refresh()
            message = "Extension moved to Trash."
        } catch { message = error.localizedDescription }
    }

    private func scheduleContributionUpdate(_ kind: Contribution, for id: String) {
        guard let runtime = runtimes[id] else { return }
        let contribution = PendingContribution(providerID: id, generation: ObjectIdentifier(runtime), kind: kind)
        guard pendingContributionUpdates.insert(contribution).inserted else { return }
        // Commands can originate during an ABI call. Reconcile after it returns
        // to avoid reentrant lifecycle mutation and to coalesce bursts of updates.
        DispatchQueue.main.async { [weak self] in
            guard let self, let current = self.runtimes[id],
                  ObjectIdentifier(current) == contribution.generation else { return }
            self.pendingContributionUpdates.remove(contribution)
            switch kind {
            case .activities: self.reconcileActivities(for: id)
            case .tabs: self.reconcileTabs(for: id)
            case .sneakPeeks: self.reconcileSneakPeek(for: id)
            case .lockScreenWidgets: self.reconcileLockScreenWidgets(for: id)
            }
        }
    }

    private var peeksAvailable: Bool { !locked && awake && sessionActive }

    func showSneakPeeksInFullscreen(for id: String) -> Bool {
        defaults.bool(forKey: "extensionSneakPeeksInFullscreen.\(id)")
    }

    func setShowSneakPeeksInFullscreen(_ value: Bool, for id: String) {
        // Consume under the old policy before enabling it; never replay a request.
        reconcileSneakPeek(for: id)
        objectWillChange.send()
        defaults.set(value, forKey: "extensionSneakPeeksInFullscreen.\(id)")
        sneakPeekEligibilityDidChange()
    }

    private func eligiblePeekDisplays(for id: String, in eligibility: SneakPeekEligibility) -> Set<String> {
        guard peeksAvailable else { return [] }
        return showSneakPeeksInFullscreen(for: id) ? eligibility.hostedDisplays :
            eligibility.hostedDisplays.subtracting(eligibility.fullscreenSuppressedDisplays)
    }

    /// Policy changes only clear. They never republish an already consumed sequence.
    func sneakPeekEligibilityDidChange() {
        guard !restoringDesktop else { return }
        // Drain before relaxing a gate, even if its deferred command has not run.
        reconcileAllSneakPeeks()
        refreshSneakPeekEligibility()
    }

    private func refreshSneakPeekEligibility() {
        let eligibility = sneakPeekEligibility()
        currentPeekEligibility = eligibility
        for (id, targets) in peekTargets {
            guard let owner = peekOwners[id] else { continue }
            let eligible = eligiblePeekDisplays(for: id, in: eligibility)
            for display in targets.subtracting(eligible) {
                if lowerStore.publication(for: display)?.owner == owner {
                    lowerStore.clear(displayID: display)
                }
            }
            peekTargets[id] = targets.intersection(eligible)
        }
    }

    private func reconcileAllSneakPeeks() {
        for id in Array(peekOwners.keys) { reconcileSneakPeek(for: id) }
    }

    private func reconcileSneakPeek(for id: String) {
        guard !restoringDesktop else { return }
        guard let runtime = runtimes[id], let owner = peekOwners[id] else { return }
        do {
            let snapshot = try runtime.sneakPeekSnapshot()
            let eligible = eligiblePeekDisplays(for: id, in: currentPeekEligibility)
            let targets = snapshot.sneakPeek?.displays.map { Set($0).intersection(eligible) } ?? eligible
            // Always consume, including when no target is eligible or media updates are opted out.
            if lowerStore.publish(owner: owner, sequence: snapshot.sequence,
                                  contentID: snapshot.sneakPeek?.id,
                                  displays: Set(targets.map { Optional($0) })) {
                peekTargets[id] = snapshot.sneakPeek == nil ? [] : targets
                acceptedPeeks[id] = snapshot
            }
        } catch {
            lowerStore.clear(owner: owner)
            peekTargets.removeValue(forKey: id)
            acceptedPeeks.removeValue(forKey: id)
            message = "\(runtime.manifest.name) published an invalid sneak peek."
        }
    }

    private func reconcileLockScreenWidgets(for id: String) {
        guard let runtime = runtimes[id] else { return }
        do {
            let snapshot = try runtime.lockScreenWidgetSnapshot()
            LockScreenWidgetRegistry.shared.replace(providerID: id, snapshot: snapshot, source: runtime,
                                                    provenance: .extension)
        } catch {
            LockScreenWidgetRegistry.shared.remove(providerID: id)
            message = "\(runtime.manifest.name) published invalid lock-screen widgets."
        }
    }

    private func reconcileTabs(for id: String) {
        guard let runtime = runtimes[id] else { return }
        do {
            let snapshot = try runtime.tabSnapshot()
            ExtensionTabRegistry.shared.replace(providerID: id, tabs: snapshot.tabs, runtime: runtime)
        } catch {
            ExtensionTabRegistry.shared.remove(providerID: id)
            message = "\(runtime.manifest.name) published invalid tabs."
        }
    }

    private func reconcileActivities(for id: String) {
        guard let runtime = runtimes[id] else { return }
        do {
            let snapshot = try runtime.activitySnapshot()
            let next = Dictionary(uniqueKeysWithValues: snapshot.activities.map { ($0.id, $0) })
            var registrations = activityRegistrations[id] ?? [:]
            for localID in Array(registrations.keys) where next[localID] == nil {
                registrations.removeValue(forKey: localID)?.unregister()
            }
            for value in snapshot.activities {
                let activity = ExtensionNotchActivity(value: value, runtime: runtime)
                if let registration = registrations[value.id] {
                    if activityValues[id]?[value.id] != value { try registration.update(activity) }
                } else {
                    registrations[value.id] = try LiveActivityCenter.shared.register(activity)
                }
            }
            activityRegistrations[id] = registrations
            activityValues[id] = next
        } catch {
            // Invalid publication withdraws this provider's content; other
            // providers and the extension's own settings remain usable.
            clearActivities(for: id)
            message = "\(runtime.manifest.name) published an invalid live activity."
        }
    }

    private func clearActivities(for id: String) {
        activityRegistrations.removeValue(forKey: id)?.values.forEach { $0.unregister() }
        activityValues.removeValue(forKey: id)
    }

    private func stopRuntime(_ id: String) {
        // Observation is not a teardown barrier: detach tracked native UI now.
        LockScreenWidgetRegistry.shared.remove(providerID: id)
        if let owner = peekOwners.removeValue(forKey: id) { lowerStore.remove(owner) }
        peekTargets.removeValue(forKey: id)
        acceptedPeeks.removeValue(forKey: id)
        clearActivities(for: id)
        ExtensionTabRegistry.shared.remove(providerID: id)
        pendingContributionUpdates = pendingContributionUpdates.filter { $0.providerID != id }
        settingsControllers.removeValue(forKey: id)
        enabledIDs.remove(id)
        inactiveIDs.remove(id)
        artworkDisabled.remove(id)
        if let runtime = runtimes.removeValue(forKey: id) {
            runtime.stop()
            retiredRuntimes.append(runtime)
        }
    }

    private func packageURL(_ id: String) -> URL { directory.appendingPathComponent("\(id).bnplugin") }

    private func report(_ error: Error) {
        if case ExtensionError.restartRequired = error { needsRestart = true }
        message = error.localizedDescription
    }

    private func refresh() {
        installed = ((try? FileManager.default.contentsOfDirectory(at: directory,
            includingPropertiesForKeys: nil)) ?? []).compactMap { url in
                guard let (manifest, _) = try? ExtensionPackage.inspect(url),
                      url.lastPathComponent == "\(manifest.id).bnplugin" else { return nil }
                return manifest
            }.sorted { $0.name < $1.name }
    }

    func stop() {
        subscriptions.removeAll()
        workspaceObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        workspaceObservers.removeAll()
        settingsControllers.removeAll()
        for id in Array(runtimes.keys) { stopRuntime(id) }
        inactiveIDs.removeAll()
        artworkDisabled.removeAll()
        started = false
        artwork = nil
        lastArtwork = nil
    }
}
