// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Harsh Vardhan Goswami (@theboringhumane).
// Attribution applies to the extension platform contributions.

import Foundation
import XCTest
@testable import boringNotch

@MainActor
final class LowerSneakPeekStoreTests: XCTestCase {
    func testReplacementAndWithdrawalNeverRestoreOverwrittenContent() throws {
        let store = LowerSneakPeekStore()
        let a = store.register(providerID: "a")
        let b = store.register(providerID: "b")
        store.publish(owner: a, sequence: 1, contentID: "A", displays: ["main"])
        let first = try XCTUnwrap(store.publication(for: "main"))
        store.publish(owner: b, sequence: 1, contentID: "B", displays: ["main"])
        let second = try XCTUnwrap(store.publication(for: "main"))
        XCTAssertEqual(second.owner, b)
        store.withdraw(first)
        store.publish(owner: a, sequence: 1, contentID: nil)
        XCTAssertEqual(store.publication(for: "main"), second)
        store.withdraw(second)
        XCTAssertNil(store.publication(for: "main"))
        XCTAssertFalse(store.publish(owner: a, sequence: 1, contentID: "A", displays: ["main"]))
        XCTAssertFalse(store.publish(owner: b, sequence: 1, contentID: "B", displays: ["main"]))
        XCTAssertNil(store.publication(for: "main"))
    }

    func testStaleSameOwnerTimerCannotWithdrawRepublication() throws {
        let store = LowerSneakPeekStore()
        let owner = store.register(providerID: "builtin")
        store.publish(owner: owner, sequence: 1, contentID: "volume", displays: ["main"])
        let old = try XCTUnwrap(store.publication(for: "main"))
        store.publish(owner: owner, sequence: 2, contentID: "volume", displays: ["main"])
        let current = store.publication(for: "main")
        store.withdraw(old)
        XCTAssertEqual(store.publication(for: "main"), current)
        XCTAssertFalse(store.publish(owner: owner, sequence: 1, contentID: nil))
        XCTAssertEqual(store.publication(for: "main"), current)
    }

    func testTargetChangesClearOnlyPriorProviderOwnedSlots() {
        let store = LowerSneakPeekStore()
        let a = store.register(providerID: "a")
        let b = store.register(providerID: "b")
        store.publish(owner: a, sequence: 1, contentID: "A", displays: ["main", "external", nil])
        store.publish(owner: b, sequence: 1, contentID: "B", displays: ["external"])
        XCTAssertEqual(store.publication(for: "main")?.owner, a)
        XCTAssertEqual(store.publication(for: "external")?.owner, b)
        store.publish(owner: a, sequence: 2, contentID: "A2", displays: ["third"])
        XCTAssertNil(store.publication(for: "main"))
        XCTAssertNil(store.publication(for: nil))
        XCTAssertEqual(store.publication(for: "external")?.owner, b)
        XCTAssertEqual(store.publication(for: "third")?.contentID, "A2")
        store.clear(displayID: "third")
        XCTAssertEqual(store.publication(for: "external")?.owner, b)
    }

    func testSameSequenceCannotChangeContentOrTargetsOrReclaimReplacement() {
        let store = LowerSneakPeekStore()
        let a = store.register(providerID: "a")
        let b = store.register(providerID: "b")
        store.publish(owner: a, sequence: 3, contentID: "A", displays: ["main"])
        let revision = store.revision
        XCTAssertFalse(store.publish(owner: a, sequence: 3, contentID: "changed", displays: ["other"]))
        XCTAssertEqual(store.revision, revision)
        XCTAssertEqual(store.publication(for: "main")?.contentID, "A")
        XCTAssertNil(store.publication(for: "other"))
        store.publish(owner: b, sequence: 1, contentID: "B", displays: ["main"])
        XCTAssertFalse(store.publish(owner: a, sequence: 3, contentID: "A", displays: ["main"]))
        XCTAssertFalse(store.publish(owner: a, sequence: 2, contentID: "stale", displays: ["other"]))
        XCTAssertEqual(store.publication(for: "main")?.owner, b)
        XCTAssertNil(store.publication(for: "other"))
    }

    func testClearingDoesNotForgetConsumedSequence() {
        let store = LowerSneakPeekStore()
        let owner = store.register(providerID: "extension")
        for sequence: UInt64 in 1...3 {
            XCTAssertTrue(store.publish(owner: owner, sequence: sequence, contentID: "peek", displays: ["main"]))
            switch sequence {
            case 1: store.clear(displayID: "main")
            case 2: store.clear(owner: owner)
            default: store.clearAll()
            }
            XCTAssertFalse(store.publish(owner: owner, sequence: sequence, contentID: "peek", displays: ["main"]))
            XCTAssertFalse(store.publish(owner: owner, sequence: sequence - 1, contentID: "peek", displays: ["main"]))
            XCTAssertNil(store.publication(for: "main"))
        }
    }

    func testUnavailableAndEmptyTargetsConsumeWithoutVisibilityOrReplay() {
        let store = LowerSneakPeekStore()
        let owner = store.register(providerID: "extension")
        store.publish(owner: owner, sequence: 1, contentID: "visible", displays: ["main"])
        XCTAssertTrue(store.publish(owner: owner, sequence: 2, contentID: "suppressed", displays: []))
        XCTAssertNil(store.publication(for: "main"))
        XCTAssertFalse(store.publish(owner: owner, sequence: 2, contentID: "suppressed", displays: ["main"]))
        XCTAssertFalse(store.publish(owner: owner, sequence: 1, contentID: "visible", displays: ["main"]))
        XCTAssertNil(store.publication(for: "main"))
        XCTAssertTrue(store.publish(owner: owner, sequence: 3, contentID: "new", displays: ["main"]))
    }

    func testCurrentAndHigherNullWithdrawalAreTerminalForTheirSequence() {
        let store = LowerSneakPeekStore()
        let owner = store.register(providerID: "extension")
        XCTAssertTrue(store.publish(owner: owner, sequence: 0, contentID: nil))
        XCTAssertFalse(store.publish(owner: owner, sequence: 0, contentID: "invalid", displays: ["main"]))
        store.publish(owner: owner, sequence: 1, contentID: "peek", displays: ["main"])
        XCTAssertTrue(store.publish(owner: owner, sequence: 1, contentID: nil))
        XCTAssertNil(store.publication(for: "main"))
        XCTAssertFalse(store.publish(owner: owner, sequence: 1, contentID: "peek", displays: ["main"]))
        store.publish(owner: owner, sequence: 2, contentID: "peek", displays: ["main"])
        XCTAssertTrue(store.publish(owner: owner, sequence: 5, contentID: nil))
        XCTAssertFalse(store.publish(owner: owner, sequence: 4, contentID: nil))
        XCTAssertFalse(store.publish(owner: owner, sequence: 5, contentID: "peek", displays: ["main"]))
        XCTAssertNil(store.publication(for: "main"))
    }

    func testReloadIsolatesSequenceAndRejectsOldGenerationTeardownAndCallbacks() throws {
        let store = LowerSneakPeekStore()
        let old = store.register(providerID: "extension")
        let other = store.register(providerID: "other")
        store.publish(owner: old, sequence: 100, contentID: "old", displays: ["main", "external"])
        let stale = try XCTUnwrap(store.publication(for: "main"))
        store.publish(owner: other, sequence: 1, contentID: "other", displays: ["external"])
        let new = store.register(providerID: "extension")
        XCTAssertNotEqual(old, new)
        XCTAssertNil(store.publication(for: "main"))
        XCTAssertEqual(store.publication(for: "external")?.owner, other)
        XCTAssertTrue(store.publish(owner: new, sequence: 1, contentID: "new", displays: ["main"]))
        store.remove(old)
        store.clear(owner: old)
        store.withdraw(stale)
        XCTAssertFalse(store.publish(owner: old, sequence: 101, contentID: "late", displays: ["main"]))
        XCTAssertFalse(store.publish(owner: old, sequence: 101, contentID: nil))
        XCTAssertEqual(store.publication(for: "main")?.owner, new)
        XCTAssertFalse(store.publish(owner: new, sequence: 1, contentID: "replay", displays: ["external"]))
        store.remove(new)
        XCTAssertNil(store.publication(for: "main"))
        XCTAssertEqual(store.publication(for: "external")?.owner, other)
        XCTAssertFalse(store.publish(owner: new, sequence: 2, contentID: "removed", displays: ["main"]))
    }

    func testSequenceLimitRejectionPreservesPublicationAndWatermark() {
        let store = LowerSneakPeekStore()
        let owner = store.register(providerID: "extension")
        store.publish(owner: owner, sequence: 1, contentID: "original", displays: ["main"])
        let original = store.publication(for: "main")
        let revision = store.revision
        let maximum: UInt64 = 9_007_199_254_740_991
        XCTAssertFalse(store.publish(owner: owner, sequence: maximum + 1, contentID: nil))
        XCTAssertFalse(store.publish(owner: owner, sequence: maximum + 1, contentID: "invalid", displays: ["main"]))
        XCTAssertEqual(store.publication(for: "main"), original)
        XCTAssertEqual(store.revision, revision)
        XCTAssertTrue(store.publish(owner: owner, sequence: maximum, contentID: "last", displays: ["main"]))
        XCTAssertEqual(store.publication(for: "main")?.sequence, maximum)
    }

    func testClearingOneDisplayPreservesOtherDisplayWithoutReplay() {
        let store = LowerSneakPeekStore()
        let owner = store.register(providerID: "extension")
        store.publish(owner: owner, sequence: 1, contentID: "peek", displays: ["main", "external"])
        let external = store.publication(for: "external")
        store.clear(displayID: "main")
        XCTAssertNil(store.publication(for: "main"))
        XCTAssertEqual(store.publication(for: "external"), external)
        XCTAssertFalse(store.publish(owner: owner, sequence: 1, contentID: "peek", displays: ["main", "external"]))
        XCTAssertNil(store.publication(for: "main"))
        XCTAssertEqual(store.publication(for: "external"), external)
    }

    func testNoAutomaticExpiry() async throws {
        let store = LowerSneakPeekStore()
        let owner = store.register(providerID: "extension")
        store.publish(owner: owner, sequence: 1, contentID: "persistent", displays: ["main"])
        let publication = store.publication(for: "main")
        let revision = store.revision
        // Allow scheduled work to run: the store has no deadline or timer API.
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(store.publication(for: "main"), publication)
        XCTAssertEqual(store.revision, revision)
    }
}
