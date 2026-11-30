// SPDX-License-Identifier: GPL-3.0-only
// Stage4 native manager seam: no windows, hardware, media services or polling.
import AppKit
import Combine

@MainActor
final class MusicManager: ObservableObject {
    static let shared = MusicManager()
    var songTitle = ""
    let artistName = "", album = ""
    let songDuration = 0.0, playbackRate = 0.0
    let isPlaying = false, isPlayerIdle = true, isFavoriteTrack = false, canFavoriteTrack = false
    let albumArt = NSImage(size: NSSize(width: 1, height: 1))
    func estimatedPlaybackPosition() -> Double { 0 }
    func playPause() {}
    func nextTrack() {}
    func previousTrack() {}
    func toggleFavoriteTrack() {}
    func seek(to: Double) {}
}

private struct Failure: Error { let message: String }
@main
struct ManagerSmoke {
    @MainActor static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let suite = "org.example.peek.manager-smoke.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let manager = ExtensionManager(defaults: defaults)
        let store = LowerSneakPeekStore.shared
        var eligibility = ExtensionManager.SneakPeekEligibility(hostedDisplays: ["one", "two"])
        manager.sneakPeekEligibility = { eligibility }
        manager.sneakPeekEligibilityDidChange()
        manager.start()
        defer { manager.stop() }
        await drain()
        let a = manager.installed.first { $0.id.hasSuffix("manager-a") }!
        let b = manager.installed.first { $0.id.hasSuffix("manager-b") }!
        func symbol(_ target: String, _ name: String) -> UnsafeMutableRawPointer {
            let path = ProcessInfo.processInfo.environment["BN_EXTENSION_TEST_DIRECTORY"]! +
                "/org.example.peek.manager-\(target).bnplugin/Contents/MacOS/Fixture"
            return dlsym(dlopen(path, RTLD_NOW | RTLD_LOCAL)!, name)!
        }
        func reads(_ target: String) -> Int32 {
            unsafeBitCast(symbol(target, "peek_fixture_snapshot_reads"), to: (@convention(c) () -> Int32).self)()
        }
        func require(_ condition: Bool, _ message: String) throws {
            if !condition { throw Failure(message: message) }
        }
        func request(_ target: String, _ sequence: Int, displays: [String]? = nil, content: String = "peek") {
            var peek: [String: Any] = ["id": content]
            if let displays { peek["displays"] = displays }
            let data = try! JSONSerialization.data(withJSONObject: ["sequence": sequence, "sneakPeek": peek])
            control(target, String(decoding: data, as: UTF8.self))
        }
        func control(_ target: String, _ snapshot: String) {
            let publish = unsafeBitCast(symbol(target, "peek_fixture_publish"),
                                       to: (@convention(c) (UnsafePointer<CChar>) -> Void).self)
            snapshot.withCString { publish($0) }
        }
        func sequence(_ display: String = "one") -> UInt64? { store.publication(for: display)?.sequence }

        let before = reads("a")
        request("a", 2)
        request("a", 3, content: "latest")
        await drain()
        try require(sequence() == 3 && store.publication(for: "one")?.contentID == "latest", "coalesced latest publication")
        try require(reads("a") == before + 1, "six commands coalesce to one snapshot read")
        request("b", 2)
        await drain()
        try require(store.publication(for: "one")?.owner.providerID == b.id, "B replaces A")
        request("a", 3, displays: ["one"], content: "changed-same-seq")
        await drain()
        try require(store.publication(for: "one")?.owner.providerID == b.id, "same sequence cannot reclaim or retarget")
        control("a", "null")
        await drain()
        try require(sequence() == 2, "invalid A cannot clear B")
        control("b", "not json")
        await drain()
        try require(sequence() == nil, "invalid B clears B")
        request("b", 2)
        await drain()
        try require(sequence() == nil, "invalid snapshot retains watermark")
        request("b", 3)
        await drain()
        control("a", #"{"sequence":3,"sneakPeek":null}"#)
        await drain()
        try require(store.publication(for: "one")?.owner.providerID == b.id, "A withdrawal cannot clear B")
        control("b", #"{"sequence":3,"sneakPeek":null}"#)
        await drain()
        try require(sequence() == nil, "B withdrawal leaves empty, never restores A")
        request("a", 2)
        await drain()
        try require(sequence() == nil, "lower sequence is stale")
        request("a", 4, displays: ["one", "nonhosted"])
        await drain()
        try require(sequence() == 4 && sequence("nonhosted") == nil && sequence("two") == nil, "explicit targets intersect hosted")
        eligibility.hostedDisplays = ["two"]
        manager.sneakPeekEligibilityDidChange()
        try require(sequence() == nil, "display departure clears")
        eligibility.hostedDisplays = ["one", "two"]
        manager.sneakPeekEligibilityDidChange()
        try require(sequence() == nil, "display return never replays")
        eligibility.hostedDisplays = []
        manager.sneakPeekEligibilityDidChange()
        request("a", 5)
        await drain()
        eligibility.hostedDisplays = ["one", "two"]
        manager.sneakPeekEligibilityDidChange()
        try require(sequence() == nil, "zero-target publication consumed")
        request("a", 6)
        await drain()
        try require(sequence() == 6 && sequence("two") == 6, "omitted targets use hosted displays")
        eligibility.fullscreenSuppressedDisplays = ["one", "two"]
        manager.sneakPeekEligibilityDidChange()
        try require(sequence() == nil, "fullscreen clears")
        request("a", 7)
        // Enable before queued reconciliation: request must be consumed under old policy.
        manager.setShowSneakPeeksInFullscreen(true, for: a.id)
        await drain()
        try require(sequence() == nil, "enabling fullscreen never replays pending request")
        try require(defaults.bool(forKey: "extensionSneakPeeksInFullscreen.\(a.id)"), "fullscreen preference persisted")
        request("a", 8)
        await drain()
        try require(sequence() == 8, "fullscreen opt-in independent of media opt-out")
        manager.setShowSneakPeeksInFullscreen(false, for: a.id)
        eligibility.fullscreenSuppressedDisplays = []
        manager.sneakPeekEligibilityDidChange()
        try require(sequence() == nil, "unsuppress does not replay")

        for (off, on) in [("sleep", "wake"), ("session-inactive", "session-active"), ("lock", "unlock")] {
            func session(_ event: String) {
                if event == "lock" {
                    manager.setScreenLocked(true)
                    eligibility.hostedDisplays = []
                    manager.sneakPeekEligibilityDidChange()
                    return
                }
                if event == "unlock" {
                    manager.setScreenLocked(false) {
                        eligibility.hostedDisplays = ["one", "two"]
                        manager.sneakPeekEligibilityDidChange()
                    }
                    return
                }
                let names: [String: Notification.Name] = [
                    "sleep": NSWorkspace.screensDidSleepNotification, "wake": NSWorkspace.screensDidWakeNotification,
                    "session-inactive": NSWorkspace.sessionDidResignActiveNotification,
                    "session-active": NSWorkspace.sessionDidBecomeActiveNotification]
                NSWorkspace.shared.notificationCenter.post(name: names[event]!, object: nil)
            }
            request("a", 10 + (off == "sleep" ? 0 : off == "lock" ? 4 : 2))
            await drain()
            session(off)
            try require(sequence() == nil, "\(off) clears")
            // Request while unavailable, then restore before its queued callback.
            let seq = off == "sleep" ? 11 : off == "lock" ? 15 : 13
            request("a", seq)
            session(on)
            await drain()
            try require(sequence() == nil, "\(on) cannot replay unavailable request")
        }

        // Simulate real restoration timing: hosts disappear while locked and
        // return only after the synchronous unlock event has been delivered.
        for (index, pair) in [("sleep", "wake"), ("session-inactive", "session-active"), ("lock", "unlock")].enumerated() {
            let (off, on) = pair
            let base = 30 + index * 10
            let names: [String: Notification.Name] = [
                "sleep": NSWorkspace.screensDidSleepNotification, "wake": NSWorkspace.screensDidWakeNotification,
                "session-inactive": NSWorkspace.sessionDidResignActiveNotification,
                "session-active": NSWorkspace.sessionDidBecomeActiveNotification]
            if off == "lock" {
                manager.setScreenLocked(true)
                eligibility.hostedDisplays = []
                manager.sneakPeekEligibilityDidChange()
            } else {
                NSWorkspace.shared.notificationCenter.post(name: names[off]!, object: nil)
            }
            request("a", base) // Old unavailable request still has its callback queued.
            let arm = unsafeBitCast(symbol("a", "peek_fixture_publish_on_event"),
                to: (@convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>) -> Void).self)
            let count = unsafeBitCast(symbol("a", "peek_fixture_event_publications"),
                to: (@convention(c) () -> Int32).self)
            let beforeEvents = count()
            let fresh = "{\"sequence\":\(base + 1),\"sneakPeek\":{\"id\":\"from-\(on)\"}}"
            on.withCString { event in fresh.withCString { arm(event, $0) } }
            if on == "unlock" {
                var deliveredBeforeRestore = false
                manager.setScreenLocked(false) {
                    deliveredBeforeRestore = count() == beforeEvents + 1 && eligibility.hostedDisplays.isEmpty
                    eligibility.hostedDisplays = ["one", "two"]
                    // A synchronous host notification must not drain under the old empty cache.
                    manager.sneakPeekEligibilityDidChange()
                }
                try require(deliveredBeforeRestore, "unlock event precedes secure UI removal / desktop restoration")
            } else {
                NSWorkspace.shared.notificationCenter.post(name: names[on]!, object: nil)
            }
            await drain()
            try require(count() == beforeEvents + 1, "\(on) publishes synchronously once")
            try require(sequence() == UInt64(base + 1) && sequence("two") == UInt64(base + 1),
                        "fresh \(on) publication survives coalesced unavailable callback")
            try require(store.publication(for: "one")?.contentID == "from-\(on)", "fresh lifecycle content accepted")
            let accepted = store.publication(for: "one")
            manager.sneakPeekEligibilityDidChange()
            await drain()
            try require(store.publication(for: "one") == accepted, "\(on) publication accepted only once")
        }

        // Stage6: the real manager/runtime resolver must reject changes before
        // their queued reconciliation, including same-ID higher sequence/targets.
        request("a", 90)
        await drain()
        let layout = ExtensionSneakPeekLayoutContext(displayID: "one", contentSize: CGSize(width: 148, height: 15))
        let accepted = store.publication(for: "one")!
        let mount = manager.sneakPeekMount(publication: accepted, context: layout)!
        let wasActive = NSApp.isActive
        autoreleasepool {
            let child = manager.sneakPeekController(for: mount)!
            let container = ExtensionSneakPeekContainer(content: child)
            container.view.frame = CGRect(x: 0, y: 0, width: 148, height: 15)
            container.viewDidLayout()
            precondition(child.view.frame.size == CGSize(width: 148, height: 15))
            precondition(container.view.layer?.masksToBounds == true)
            let button = child.view.subviews.compactMap { $0 as? NSButton }.first!
            button.performClick(nil)
            let label = child.view.subviews.compactMap { $0 as? NSTextField }.first!
            precondition(label.stringValue == "clicked")
            let slider = child.view.subviews.compactMap { $0 as? NSSlider }.first!
            slider.doubleValue = 0.7
            slider.sendAction(slider.action!, to: slider.target)
            precondition(label.stringValue == "slider-0.7")
        }
        try require(NSApp.isActive == wasActive, "native mount and direct control action dispatch do not activate")
        request("a", 91)
        try require(manager.sneakPeekController(for: mount) == nil, "same-ID higher sequence cannot mount before reconciliation")
        try require(store.publication(for: "one") == accepted, "factory authorization does not reconcile")
        await drain()
        let targetMount = manager.sneakPeekMount(publication: store.publication(for: "one")!, context: layout)!
        request("a", 91, displays: ["two"])
        try require(manager.sneakPeekController(for: targetMount) == nil, "same-sequence changed targets cannot mount")
        await drain()
        request("a", 92, content: "null-factory")
        await drain()
        let nullMount = manager.sneakPeekMount(publication: store.publication(for: "one")!, context: layout)!
        try require(manager.sneakPeekController(for: nullMount) == nil && sequence() == 92, "NULL factory leaves accepted slot, no fallback")

        request("a", 100)
        manager.setShowSneakPeeksInFullscreen(true, for: a.id)
        // Leave old generation callbacks queued across disable/re-enable.
        manager.disable(a)
        try require(defaults.stringArray(forKey: "disabledExtensions") == [a.id], "disabled IDs persisted in isolated suite")
        try require(sequence() == nil, "disable clears before destroy")
        manager.enable(a)
        await drain()
        try require(sequence() == 1, "fresh runtime has fresh owner/watermark")
        try require(manager.sneakPeekController(for: mount) == nil, "old runtime mount cannot construct replacement content")
        try require(manager.showSneakPeeksInFullscreen(for: a.id), "fullscreen preference survives runtime replacement")
        try require(reads("a") == 1, "old queued callback must not reconcile replacement or remove its pending key")
        manager.stop()
        try require(sequence() == nil && sequence("two") == nil, "stop clears all owned slots")
        try require(!manager.showSneakPeeksInFullscreen(for: b.id), "fullscreen defaults off")
        print("PASS: Stage4 manager coalescing, ownership, invalid snapshots, generation-safe teardown, session/display/fullscreen consumption, persistence and media opt-out; Stage6 exact native authorization, clipping, direct button/slider action dispatch (not pointer input) and support advertisement; real pointer validation remains Stage7")
    }

    @MainActor static func drain() async {
        // Two bounded FIFO turns cover callbacks queued by callbacks; no timers/polls.
        for _ in 0..<2 {
            await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
        }
    }
}
