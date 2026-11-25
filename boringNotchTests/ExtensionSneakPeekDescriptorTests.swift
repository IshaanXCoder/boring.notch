// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Harsh Vardhan Goswami (@theboringhumane).
// Attribution applies to the extension platform contributions.

import XCTest
@testable import boringNotch

final class ExtensionSneakPeekDescriptorTests: XCTestCase {
    private func snapshot(_ json: String) throws -> ExtensionSneakPeekSnapshot {
        let value = try JSONDecoder().decode(ExtensionSneakPeekSnapshot.self, from: Data(json.utf8))
        try value.validate()
        return value
    }

    func testSequenceBoundsAndRequiredFields() throws {
        for sequence in ["0", "1", "9007199254740991"] {
            XCTAssertNil(try snapshot("{\"sequence\":\(sequence),\"sneakPeek\":null}").sneakPeek)
        }
        for sequence in ["-1", "1.5", "9007199254740992", "18446744073709551616", "true", "\"1\"", "null"] {
            XCTAssertThrowsError(try snapshot("{\"sequence\":\(sequence),\"sneakPeek\":null}"))
        }
        for json in [#"{"sneakPeek":null}"#, #"{"sequence":1}"#,
                     #"{"sequence":0,"sneakPeek":{"id":"peek"}}"#] {
            XCTAssertThrowsError(try snapshot(json))
        }
        // Decoder has no ordering state; same and lower sequence rereads remain valid.
        for sequence in [9, 9, 1] {
            XCTAssertEqual(try snapshot("{\"sequence\":\(sequence),\"sneakPeek\":{\"id\":\"peek\"}}").sequence,
                           UInt64(sequence))
        }
    }

    func testDescriptorLimitsAndForwardCompatibility() throws {
        let value = try snapshot(#"{"sequence":1,"sneakPeek":{"id":"a-Z_0.1","displays":[],"future":true},"future":42}"#)
        XCTAssertEqual(value.sneakPeek?.displays, [])
        XCTAssertNil(try snapshot(#"{"sequence":1,"sneakPeek":{"id":"peek"}}"#).sneakPeek?.displays)
        for id in ["", ".peek", "../peek", "peek/x", "peek\n", "é", String(repeating: "a", count: 101)] {
            XCTAssertThrowsError(try ExtensionSneakPeekDescriptor(id: id).validate())
        }
        XCTAssertNoThrow(try ExtensionSneakPeekDescriptor(id: String(repeating: "a", count: 100),
                                                        displays: Array(repeating: String(repeating: "é", count: 64), count: 32)).validate())
        for displays in [[""], [String(repeating: "é", count: 65)], Array(repeating: "display", count: 33)] {
            XCTAssertThrowsError(try ExtensionSneakPeekDescriptor(id: "peek", displays: displays).validate())
        }
        XCTAssertThrowsError(try snapshot(#"{"sequence":1,"sneakPeek":{"id":"peek","displays":1}}"#))
    }

    func testFinitePositiveActualBoundsAndExplicitNullDisplay() throws {
        let context = ExtensionSneakPeekLayoutContext(displayID: nil, contentSize: CGSize(width: 217, height: 31))
        XCTAssertTrue(context.isValid)
        let data = try JSONEncoder().encode(context)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertTrue(object["displayID"] is NSNull)
        XCTAssertEqual(try JSONDecoder().decode(ExtensionSneakPeekLayoutContext.self, from: data), context)
        for size in [CGSize(width: 0, height: 28), CGSize(width: 200, height: -1),
                     CGSize(width: CGFloat.infinity, height: 28), CGSize(width: 200, height: CGFloat.nan)] {
            XCTAssertFalse(ExtensionSneakPeekLayoutContext(displayID: "display", contentSize: size).isValid)
        }
        for id in ["", String(repeating: "x", count: 129)] {
            XCTAssertFalse(ExtensionSneakPeekLayoutContext(displayID: id, contentSize: CGSize(width: 200, height: 28)).isValid)
        }
    }
}
