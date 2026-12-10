// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Harsh Vardhan Goswami (@theboringhumane).
// Attribution applies to the extension platform contributions.

import AppKit
import XCTest
@testable import boringNotch

final class LockScreenWidgetSnappingTests: XCTestCase {
    private let display = CGRect(x: -1000, y: 200, width: 1000, height: 1000)

    func testQuantizationIsCenteredScaleIndependentAndMatchesBackground() throws {
        for frame in [display, CGRect(x: 210, y: -1200, width: 1440, height: 900)] {
            for scale in [0.25, 0.5, 1.5] {
                let transform = try XCTUnwrap(LockScreenWidgetCanvasTransform(
                    displayFrame: frame, canvasOrigin: CGPoint(x: 17, y: 29), scale: scale))
                let grid = LockScreenWidgetGrid(transform: transform)
                XCTAssertEqual(grid.snap(.init(x: 0.5, y: 0.5)), .init(x: 0.5, y: 0.5))
                let snapped = grid.snap(.init(x: 0.5 + 73 / frame.width, y: 0.5 - 70 / frame.height))
                XCTAssertEqual(snapped.x, 0.5 + 96 / frame.width, accuracy: 1e-12)
                XCTAssertEqual(snapped.y, 0.5 - 48 / frame.height, accuracy: 1e-12)
                let canvas = transform.canvasPoint(fromGlobal: CGPoint(
                    x: frame.minX + snapped.x * frame.width, y: frame.minY + snapped.y * frame.height))
                XCTAssertTrue(grid.canvasPoints().contains { hypot($0.x - canvas.x, $0.y - canvas.y) < 1e-9 })
                // Every dot represents a fixed point of quantization, including the Y flip.
                for dot in grid.canvasPoints() {
                    let global = transform.globalPoint(fromCanvas: dot)
                    let raw = LockScreenWidgetCenter(x: (global.x - frame.minX) / frame.width,
                                                     y: (global.y - frame.minY) / frame.height)
                    XCTAssertEqual(grid.snap(raw).x, raw.x, accuracy: 1e-12)
                    XCTAssertEqual(grid.snap(raw).y, raw.y, accuracy: 1e-12)
                }
                // Crossing half a cell rounds outward, independent of global origin.
                XCTAssertEqual(grid.snap(.init(x: 0.5 - 24.01 / frame.width, y: 0.5)).x,
                               0.5 - 48 / frame.width, accuracy: 1e-12)
                XCTAssertLessThan(grid.snap(.init(x: -0.1, y: 0.5)).x, 0) // no clamping
            }
        }
    }

    func testPickerPositionCacheReusesGeometryAndInvalidatesPointDimensionsAndOrigin() throws {
        let cache = LockScreenWidgetPickerPositions()
        for frame in [CGRect(x: -1000.25, y: -200.75, width: 1000, height: 1000),
                      CGRect(x: -1440.25, y: 200.5, width: 1440, height: 450),
                      CGRect(x: 0, y: 0, width: 40, height: 70)] {
            let entry = try XCTUnwrap(cache.positions(for: frame))
            XCTAssertTrue(entry === cache.positions(for: frame))
            let transform = try XCTUnwrap(LockScreenWidgetCanvasTransform(displayFrame: frame, canvasOrigin: .zero, scale: 1))
            let grid = LockScreenWidgetGrid(transform: transform)
            XCTAssertEqual(entry.centers.count, grid.canvasPoints().count - 1)
            XCTAssertTrue(grid.centers().filter { $0 != .init(x: 0.5, y: 0.5) }.allSatisfy { entry.centers.contains($0) })
            if frame.width >= 96 && frame.height >= 96 {
                XCTAssertEqual(Array(entry.centers.prefix(4)), [
                    .init(x: 0.5 - 48 / frame.width, y: 0.5),
                    .init(x: 0.5, y: 0.5 - 48 / frame.height),
                    .init(x: 0.5, y: 0.5 + 48 / frame.height),
                    .init(x: 0.5 + 48 / frame.width, y: 0.5)
                ])
            }
            for changed in [CGRect(x: frame.minX, y: frame.minY, width: frame.width + 1, height: frame.height),
                            CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height + 1),
                            frame.offsetBy(dx: 0.25, dy: -0.5)] {
                XCTAssertFalse(entry === cache.positions(for: changed))
            }
        }
        XCTAssertNil(cache.positions(for: .zero))
    }

    func testFeedbackTransitionsWithoutPhysicalSideEffects() {
        var feedback = LockScreenWidgetGridFeedback()
        let a = UUID(), b = UUID()
        let first = LockScreenWidgetCenter(x: 0.5, y: 0.5)
        let next = LockScreenWidgetCenter(x: 0.548, y: 0.5)
        XCTAssertFalse(feedback.update(token: a, center: first, time: 0)) // entry
        XCTAssertFalse(feedback.update(token: a, center: first, time: 1)) // same cell
        XCTAssertTrue(feedback.update(token: a, center: next, time: 2))
        XCTAssertFalse(feedback.update(token: a, center: first, time: 2.01)) // throttle
        XCTAssertFalse(feedback.update(token: a, center: first, time: 3)) // no delayed chatter
        XCTAssertTrue(feedback.update(token: a, center: next, time: 4))
        XCTAssertFalse(feedback.update(token: b, center: first, time: 5)) // new token
        XCTAssertFalse(feedback.update(token: b, center: nil, time: 6)) // invalid/trash/exit/drop
        XCTAssertFalse(feedback.update(token: b, center: next, time: 7)) // reentry baseline
        XCTAssertFalse(feedback.update(token: nil, center: nil, time: 8)) // cancel
        XCTAssertFalse(feedback.update(token: a, center: first, time: 9))
    }

    @MainActor
    private final class Provider: LockScreenWidgetProvider {
        func lockScreenWidgetController(id: String, context: LockScreenWidgetContext,
                                        expected: LockScreenWidgetDescriptor) -> NSViewController? { nil }
    }

    func testSettingsPathPreservesGrabHoverDropParityAndRejectsInvalidGridPoints() async throws {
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
                for invalid in [false, true] {
                    let token = try XCTUnwrap(editor.beginDrag(identity: identity, variantID: "small",
                                                              moving: true, pointerOffset: offset))
                    let staleTransform = try XCTUnwrap(LockScreenWidgetCanvasTransform(
                        displayFrame: display.offsetBy(dx: 1, dy: 0), canvasOrigin: .zero, scale: scale))
                    XCTAssertNil(LockScreenWidgetSnapping.center(editor: editor, token: token,
                        canvasPointer: .zero, transform: staleTransform, trash: false))
                    // The second position snaps into the clock exclusion; never fall back to raw.
                    let point = invalid ? CGPoint(x: -497, y: 900) : CGPoint(x: -880, y: 703)
                    let pointer = transform.canvasPoint(fromGlobal: CGPoint(
                        x: point.x + offset.width, y: point.y + offset.height))
                    let raw = try XCTUnwrap(editor.center(token: token, canvasPointer: pointer, transform: transform))
                    let hover = try XCTUnwrap(LockScreenWidgetSnapping.center(editor: editor, token: token,
                        canvasPointer: pointer, transform: transform, trash: false))
                    XCTAssertEqual(hover, LockScreenWidgetGrid(transform: transform).snap(raw))
                    if !invalid {
                        XCTAssertEqual(hover.x, 0.116, accuracy: 1e-12)
                        XCTAssertEqual(hover.y, 0.5, accuracy: 1e-12)
                    }
                    editor.updateHover(center: hover)
                    XCTAssertEqual(editor.hover?.eligible == nil, invalid)
                    if invalid { XCTAssertTrue(editor.hover?.reasons.contains(.predictedClock) == true) }
                    XCTAssertEqual(LockScreenWidgetSnapping.center(editor: editor, token: token,
                        canvasPointer: pointer, transform: transform, trash: true), raw)
                    let drop = try XCTUnwrap(LockScreenWidgetSnapping.center(editor: editor, token: token,
                        canvasPointer: pointer, transform: transform, trash: false))
                    XCTAssertEqual(hover, drop)
                    let before = stored
                    XCTAssertTrue(editor.beginDrop(token: token))
                    editor.completeDrop(token: token, data: try JSONEncoder().encode(LockScreenWidgetDragPayload(token: token)),
                                        error: nil, center: drop, trash: false)
                    if invalid {
                        XCTAssertEqual(stored, before)
                        XCTAssertNotNil(editor.error)
                    } else {
                        XCTAssertEqual(stored.placements.first?.center, hover)
                    }
                    XCTAssertEqual(writes, 1)
                    XCTAssertNil(LockScreenWidgetSnapping.center(editor: editor, token: token,
                        canvasPointer: pointer, transform: transform, trash: false)) // retired token
                }
            }
            withExtendedLifetime(provider) {}
        }
    }
}
