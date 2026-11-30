import XCTest
@testable import boringNotch

@MainActor
final class BuiltinLowerSneakPeekAdapterTests: XCTestCase {
    private let standard = BuiltinLowerSneakPeekPolicy(standardMusic: true, inlineOSD: false, osdEnabled: true)

    func testManualStandardMusicRequestNeedsNoPlaybackChangeEnablement() {
        let store = LowerSneakPeekStore()
        let adapter = BuiltinLowerSneakPeekAdapter(store: store)
        // The playback-change preference is intentionally not an adapter input:
        // MusicManager gates automatic events; shortcuts publish directly.
        _ = adapter.begin(on: "main", type: .music, policy: standard)
        XCTAssertTrue(adapter.isCurrent(on: "main"))
        XCTAssertEqual(store.publication(for: "main")?.contentID, "music")
    }

    func testBroadcastThenTargetedUpdateAndHideAreIndependent() {
        let store = LowerSneakPeekStore()
        let adapter = BuiltinLowerSneakPeekAdapter(store: store)
        let requests = ["main", "external"].map { adapter.begin(on: $0, type: .music, policy: standard) }
        let external = store.publication(for: "external")
        let volume = adapter.begin(on: "main", type: .volume, policy: standard)
        XCTAssertFalse(adapter.end(requests[0]), "a stale timer must not expire newer raw OSD")
        XCTAssertEqual(store.publication(for: "external"), external)
        XCTAssertTrue(adapter.end(volume))
        XCTAssertNil(store.publication(for: "main"))
        XCTAssertTrue(adapter.isCurrent(on: "external"))
        adapter.hide(on: "main")
        XCTAssertEqual(store.publication(for: "external"), external)
    }

    func testOSDThenMusicReplacementRejectsStaleRawExpiryAndWithdrawal() {
        let store = LowerSneakPeekStore()
        let adapter = BuiltinLowerSneakPeekAdapter(store: store)
        let osd = adapter.begin(on: "main", type: .brightness, policy: standard)
        let music = adapter.begin(on: "main", type: .music, policy: standard)
        let current = store.publication(for: "main")
        XCTAssertFalse(adapter.end(osd))
        XCTAssertEqual(store.publication(for: "main"), current)
        XCTAssertTrue(adapter.isCurrent(on: "main"))
        XCTAssertTrue(adapter.end(music))
        XCTAssertNil(store.publication(for: "main"))
        XCTAssertFalse(adapter.end(music))
    }

    func testExtensionReplacementPreservesRawLifetimeButBuiltinExpiryCannotWithdrawIt() {
        let store = LowerSneakPeekStore()
        let adapter = BuiltinLowerSneakPeekAdapter(store: store)
        let request = adapter.begin(on: "main", type: .volume, policy: standard)
        let owner = store.register(providerID: "com.example.extension")
        store.publish(owner: owner, sequence: 1, contentID: "peek", displays: ["main"])
        let replacement = store.publication(for: "main")
        XCTAssertFalse(adapter.isCurrent(on: "main"))
        // True authorizes raw expiry only at the original deadline; replacement
        // itself did not end the raw request used by the open header.
        XCTAssertTrue(adapter.end(request))
        XCTAssertEqual(store.publication(for: "main"), replacement)
        adapter.hide(on: "main")
        XCTAssertEqual(store.publication(for: "main"), replacement)
    }

    func testInlineRequestsDoNotReplaceExtensionAndStillHaveRawExpiryIdentity() {
        let store = LowerSneakPeekStore()
        let adapter = BuiltinLowerSneakPeekAdapter(store: store)
        let owner = store.register(providerID: "com.example.extension")
        store.publish(owner: owner, sequence: 1, contentID: "peek", displays: ["main"])
        let replacement = store.publication(for: "main")
        var inline = standard
        inline.inlineOSD = true
        let osd = adapter.begin(on: "main", type: .brightness, policy: inline)
        XCTAssertFalse(adapter.isCurrent(on: "main"))
        XCTAssertEqual(store.publication(for: "main"), replacement)
        XCTAssertTrue(adapter.end(osd))
        inline.standardMusic = false
        let music = adapter.begin(on: "main", type: .music, policy: inline)
        XCTAssertEqual(store.publication(for: "main"), replacement)
        XCTAssertTrue(adapter.end(music))
    }

    func testPreferencesWithdrawWithoutReplayOrEndingRawRequest() {
        for type in [SneakContentType.music, .volume, .brightness] {
            let store = LowerSneakPeekStore()
            let adapter = BuiltinLowerSneakPeekAdapter(store: store)
            let request = adapter.begin(on: "main", type: type, policy: standard)
            var disabled = standard
            disabled.standardMusic = false
            disabled.osdEnabled = false
            adapter.reconcile(policy: disabled)
            XCTAssertNil(store.publication(for: "main"))
            adapter.reconcile(policy: standard)
            XCTAssertNil(store.publication(for: "main"))
            XCTAssertTrue(adapter.end(request))
        }
    }

    func testStyleAndInlineWithdrawalCannotClearExtension() {
        let store = LowerSneakPeekStore()
        let adapter = BuiltinLowerSneakPeekAdapter(store: store)
        _ = adapter.begin(on: "main", type: .music, policy: standard)
        var inline = standard
        inline.standardMusic = false
        adapter.reconcile(policy: inline)
        adapter.reconcile(policy: standard)
        XCTAssertNil(store.publication(for: "main"))
        _ = adapter.begin(on: "main", type: .volume, policy: standard)
        let owner = store.register(providerID: "com.example.extension")
        store.publish(owner: owner, sequence: 1, contentID: "peek", displays: ["main"])
        inline.inlineOSD = true
        adapter.reconcile(policy: inline)
        XCTAssertEqual(store.publication(for: "main")?.owner, owner)
    }

    func testCloseAndDisplayCleanupDoNotReclaimOrClearOtherOwners() {
        let store = LowerSneakPeekStore()
        let adapter = BuiltinLowerSneakPeekAdapter(store: store)
        let old = adapter.begin(on: "main", type: .volume, policy: standard)
        let owner = store.register(providerID: "com.example.extension")
        store.publish(owner: owner, sequence: 1, contentID: "peek", displays: ["main", "external"])
        adapter.consumeClose(on: "main", wasOpen: false)
        XCTAssertNotNil(store.publication(for: "main"))
        adapter.consumeClose(on: "main", wasOpen: true)
        XCTAssertNil(store.publication(for: "main"))
        XCTAssertNotNil(store.publication(for: "external"))
        adapter.removeDisplays(except: [])
        XCTAssertFalse(adapter.end(old))
        adapter.reconcile(policy: standard)
        XCTAssertNil(store.publication(for: "main"))
        XCTAssertNotNil(store.publication(for: "external"))
        let fresh = adapter.begin(on: "main", type: .music, policy: standard)
        XCTAssertFalse(adapter.end(old))
        XCTAssertTrue(adapter.isCurrent(on: "main"))
        XCTAssertTrue(adapter.end(fresh))
    }

    func testUnavailableAndBatteryRequestsHaveRawIdentityButNoLowerSlot() {
        let store = LowerSneakPeekStore()
        let adapter = BuiltinLowerSneakPeekAdapter(store: store)
        let unavailable = adapter.begin(on: "main", type: .music, policy: standard, available: false)
        XCTAssertNil(store.publication(for: "main"))
        XCTAssertTrue(adapter.end(unavailable))
        let battery = adapter.begin(on: "main", type: .battery, policy: standard)
        XCTAssertNil(store.publication(for: "main"))
        XCTAssertTrue(adapter.end(battery))
    }
}
