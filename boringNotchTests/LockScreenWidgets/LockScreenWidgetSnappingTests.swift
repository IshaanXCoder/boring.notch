// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Harsh Vardhan Goswami (@theboringhumane).
// Attribution applies to the extension platform contributions.

import AppKit
import XCTest
@testable import boringNotch

final class LockScreenWidgetSnappingTests: XCTestCase {
    private let display = CGRect(x: -1000, y: 200, width: 1000, height: 1000)
    private let permitted = CGRect(x: -965, y: 310, width: 930, height: 750)

    private func snap(_ point: CGPoint, scale: Double = 1, others: [CGRect] = [],
                      valid: (LockScreenWidgetCenter) -> Bool = { _ in true }) throws -> LockScreenWidgetCenter {
        let transform = try XCTUnwrap(LockScreenWidgetCanvasTransform(
            displayFrame: display, canvasOrigin: CGPoint(x: 17, y: 29), scale: scale))
        let raw = LockScreenWidgetCenter(x: (point.x - display.minX) / display.width,
                                         y: (point.y - display.minY) / display.height)
        return LockScreenWidgetSnapping.snap(raw: raw,
            frame: CGRect(x: point.x - 50, y: point.y - 40, width: 100, height: 80),
            transform: transform, permittedFrame: permitted, otherFrames: others, isValid: valid)
    }

    func testScreenCenterlinesAndCanvasThresholdAtDifferentScales() throws {
        for scale in [0.25, 0.5, 1.5] {
            let inside = try snap(CGPoint(x: -500 + 5.9 / scale, y: 700 - 5.9 / scale), scale: scale)
            XCTAssertEqual(inside.x, 0.5, accuracy: 1e-12)
            XCTAssertEqual(inside.y, 0.5, accuracy: 1e-12)
            let outside = try snap(CGPoint(x: -500 + 6.1 / scale, y: 700 - 6.1 / scale), scale: scale)
            XCTAssertEqual(outside.x, 0.5 + 6.1 / scale / 1000, accuracy: 1e-12)
            XCTAssertEqual(outside.y, 0.5 - 6.1 / scale / 1000, accuracy: 1e-12)
        }
        XCTAssertEqual(try snap(CGPoint(x: -494, y: 694)), .init(x: 0.5, y: 0.5))
    }

    func testAllPermittedFrameEdges() throws {
        let bottomLeft = try snap(CGPoint(x: -912, y: 353))
        XCTAssertEqual(bottomLeft.x, 0.085, accuracy: 1e-12)
        XCTAssertEqual(bottomLeft.y, 0.15, accuracy: 1e-12)
        let topRight = try snap(CGPoint(x: -88, y: 1017))
        XCTAssertEqual(topRight.x, 0.915, accuracy: 1e-12)
        XCTAssertEqual(topRight.y, 0.82, accuracy: 1e-12)
    }

    func testOtherWidgetMatchingEdgesAndCenters() throws {
        let other = CGRect(x: -800, y: 800, width: 200, height: 160)
        for target in [CGPoint(x: -750, y: 840), CGPoint(x: -700, y: 880), CGPoint(x: -650, y: 920)] {
            let result = try snap(CGPoint(x: target.x + 3, y: target.y - 4), others: [other])
            XCTAssertEqual(result.x, (target.x + 1000) / 1000, accuracy: 1e-12)
            XCTAssertEqual(result.y, (target.y - 200) / 1000, accuracy: 1e-12)
        }
    }

    func testTiesDoNotDependOnOtherWidgetOrder() throws {
        let a = CGRect(x: -754, y: 800, width: 100, height: 80)
        let b = CGRect(x: -746, y: 800, width: 100, height: 80)
        let point = CGPoint(x: -700, y: 600)
        XCTAssertEqual(try snap(point, others: [a, b]), try snap(point, others: [b, a]))
        XCTAssertEqual(try snap(point, others: [a, b]).x, 0.296, accuracy: 1e-12)
    }

    func testInvalidCombinedSnapTriesIndividualAxesThenRaw() throws {
        let point = CGPoint(x: -496, y: 697)
        let yOnly = try snap(point) { $0.x != 0.5 }
        XCTAssertEqual(yOnly.x, 0.504, accuracy: 1e-12)
        XCTAssertEqual(yOnly.y, 0.5, accuracy: 1e-12)
        let xOnly = try snap(point) { $0.y != 0.5 }
        XCTAssertEqual(xOnly.x, 0.5, accuracy: 1e-12)
        XCTAssertEqual(xOnly.y, 0.497, accuracy: 1e-12)
        let raw = try snap(point) { _ in false }
        XCTAssertEqual(raw.x, 0.504, accuracy: 1e-12)
        XCTAssertEqual(raw.y, 0.497, accuracy: 1e-12)
    }

    @MainActor
    private final class Provider: LockScreenWidgetProvider {
        func lockScreenWidgetController(id: String, context: LockScreenWidgetContext,
                                        expected: LockScreenWidgetDescriptor) -> NSViewController? { nil }
    }

    func testSettingsPathPreservesGrabAndMatchesHoverAndDropWhileTrashBypasses() async throws {
        try await MainActor.run {
            let identity = LockScreenWidgetIdentity(providerID: "provider", widgetID: "widget")
            let registry = LockScreenWidgetRegistry()
            let provider = Provider()
            registry.replace(providerID: identity.providerID, snapshot: .init(lockScreenWidgets: [
                .init(id: identity.widgetID, title: "Widget", variants: [
                    .init(id: "small", title: "Small", width: 100, height: 80)
                ])
            ]), source: provider, provenance: .extension)
            let selectedDisplay = LockScreenWidgetDisplay(displayUUID: "00000000-0000-0000-0000-000000000001", displayID: 1,
                isBuiltIn: true, isMain: true, frame: display)
            for scale in [0.25, 0.5, 1.5] {
                var stored = LockScreenWidgetConfiguration(enabled: true, placements: [
                    .init(providerID: identity.providerID, widgetID: identity.widgetID,
                          variantID: "small", center: .init(x: 0.15, y: 0.5))
                ])
                var writes = 0
                let editor = LockScreenWidgetEditor(registry: registry, display: { selectedDisplay },
                    load: { stored }, save: { stored = $0; writes += 1 })
                let transform = try XCTUnwrap(LockScreenWidgetCanvasTransform(
                    displayFrame: display, canvasOrigin: CGPoint(x: 17, y: 29), scale: scale))
                let offset = CGSize(width: 30, height: -20)
                let token = try XCTUnwrap(editor.beginDrag(identity: identity, variantID: "small",
                                                          moving: true, pointerOffset: offset))
                // A centerline snap inside the predicted clock must not override validation.
                let blockedPointer = transform.canvasPoint(fromGlobal: CGPoint(
                    x: -500 + 3 / scale + offset.width, y: 850 + offset.height))
                let blockedRaw = try XCTUnwrap(editor.center(token: token, canvasPointer: blockedPointer, transform: transform))
                XCTAssertEqual(LockScreenWidgetSnapping.center(editor: editor, token: token,
                    canvasPointer: blockedPointer, transform: transform, trash: false), blockedRaw)
                XCTAssertTrue(editor.evaluate(token: token, center: blockedRaw)?.reasons.contains(.predictedClock) == true)
                // Near the permitted left edge, well away from predicted exclusions.
                let pointer = transform.canvasPoint(fromGlobal: CGPoint(
                    x: -915 + 3 / scale + offset.width, y: 700 + offset.height))
                let raw = try XCTUnwrap(editor.center(token: token, canvasPointer: pointer, transform: transform))
                let hover = try XCTUnwrap(LockScreenWidgetSnapping.center(editor: editor, token: token,
                    canvasPointer: pointer, transform: transform, trash: false))
                XCTAssertEqual(hover.x, 0.085, accuracy: 1e-12)
                XCTAssertEqual(hover.y, 0.5, accuracy: 1e-12)
                editor.updateHover(center: hover)
                XCTAssertNotNil(editor.hover?.eligible)
                XCTAssertEqual(writes, 0)
                XCTAssertEqual(LockScreenWidgetSnapping.center(editor: editor, token: token,
                    canvasPointer: pointer, transform: transform, trash: true), raw)
                let drop = try XCTUnwrap(LockScreenWidgetSnapping.center(editor: editor, token: token,
                    canvasPointer: pointer, transform: transform, trash: false))
                XCTAssertEqual(hover, drop)
                XCTAssertTrue(editor.beginDrop(token: token))
                editor.completeDrop(token: token, data: try JSONEncoder().encode(LockScreenWidgetDragPayload(token: token)),
                                    error: nil, center: drop, trash: false)
                XCTAssertEqual(stored.placements.first?.center, hover)
                XCTAssertEqual(writes, 1)
            }
            withExtendedLifetime(provider) {}
        }
    }
}
