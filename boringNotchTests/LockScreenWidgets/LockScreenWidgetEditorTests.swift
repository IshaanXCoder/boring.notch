// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Harsh Vardhan Goswami (@theboringhumane).
// Attribution applies to the extension platform contributions.

import AppKit
import XCTest
#if canImport(Defaults)
import Defaults
import SwiftUI
#endif
@testable import boringNotch

@MainActor
private final class EditorStorage {
    var data: Data?
    var writes = 0
    var failSave = false
    init(_ value: LockScreenWidgetConfiguration = .init(enabled: true)) throws {
        data = try value.encodedForStorage()
    }
    func load() throws -> LockScreenWidgetConfiguration { try .decodeStored(data) }
    func save(_ value: LockScreenWidgetConfiguration) throws {
        if failSave { throw LockScreenWidgetValidationError.invalidValue }
        data = try value.encodedForStorage()
        writes += 1
    }
}

@MainActor
private final class EditorProvider: LockScreenWidgetProvider {
    var returnsContent = true
    func lockScreenWidgetController(id: String, context: LockScreenWidgetContext,
                                    expected: LockScreenWidgetDescriptor) -> NSViewController? {
        returnsContent ? NSViewController() : nil
    }
}

@MainActor
final class LockScreenWidgetEditorTests: XCTestCase {
    private let identity = LockScreenWidgetIdentity(providerID: "provider", widgetID: "widget")
    private let center = LockScreenWidgetCenter(x: 0.15, y: 0.5)

    @MainActor
    private func fixture(storage: EditorStorage, noDisplay: Bool = false)
        -> (LockScreenWidgetEditor, LockScreenWidgetRegistry, EditorProvider) {
        let registry = LockScreenWidgetRegistry()
        let provider = EditorProvider()
        publish(registry, provider)
        let display = LockScreenWidgetDisplay(displayUUID: UUID().uuidString, displayID: 1,
            isBuiltIn: true, isMain: true, frame: CGRect(x: -1000, y: 200, width: 1000, height: 1000))
        let editor = LockScreenWidgetEditor(registry: registry,
            capabilities: .init(liquidGlass: false, frostedGlass: true),
            display: { noDisplay ? nil : display }, load: { try storage.load() }, save: { try storage.save($0) })
        return (editor, registry, provider)
    }

    @MainActor
    private func publish(_ registry: LockScreenWidgetRegistry, _ provider: EditorProvider) {
        registry.replace(providerID: identity.providerID, snapshot: .init(lockScreenWidgets: [
            .init(id: identity.widgetID, title: "Widget", variants: [
                .init(id: "small", title: "Small", width: 100, height: 80),
                .init(id: "large", title: "Large", width: 480, height: 280)
            ])
        ]), source: provider, provenance: .extension)
    }

    @MainActor
    private func add(_ editor: LockScreenWidgetEditor) throws {
        let token = try XCTUnwrap(editor.beginDrag(identity: identity, variantID: "small", moving: false))
        XCTAssertTrue(editor.drop(token: token, center: center))
    }

    func testNamedGlassChoicePersistsReloadsAndSurvivesNonGlassToggles() throws {
        let storage = try EditorStorage()
        let (editor, _, _) = fixture(storage: storage)
        var appearance = try XCTUnwrap(editor.configuration).requestedAppearance
        appearance.material = .liquidGlass
        for variant in [5, 11, 19] {
            appearance.liquidGlassVariant = variant
            editor.setAppearance(appearance)
            XCTAssertEqual(try storage.load().requestedAppearance, appearance)
            for material in LockScreenWidgetMaterial.allCases {
                appearance.material = material
                editor.setAppearance(appearance)
                editor.reload()
                XCTAssertEqual(editor.configuration?.requestedAppearance, appearance)
                XCTAssertEqual(try storage.load().requestedAppearance.liquidGlassVariant, variant)
            }
            appearance.material = .liquidGlass
            editor.setAppearance(appearance)
        }
        let (reloaded, _, _) = fixture(storage: storage)
        XCTAssertEqual(reloaded.configuration?.requestedAppearance, appearance)
        XCTAssertGreaterThan(storage.writes, 3)
    }

    func testPickerClickAddsExactCenterRejectsDuplicateAndFullNoFitLeavesArrangementUntouched() async throws {
        try await MainActor.run {
            let storage = try EditorStorage()
            let (editor, registry, provider) = fixture(storage: storage)
            let descriptor = LockScreenWidgetDescriptor(id: "widget", title: "Now Playing", variants: [
                .init(id: "standard", title: "Standard", width: 320, height: 112)
            ])
            registry.replace(providerID: identity.providerID,
                             snapshot: .init(lockScreenWidgets: [descriptor]), source: provider)
            XCTAssertNil(LockScreenWidgetPicker.add(identity: identity, variantID: "standard", editor: editor))
            XCTAssertEqual(try storage.load().placements.first?.center, .init(x: 0.5, y: 0.5))
            XCTAssertEqual(storage.writes, 1)
            XCTAssertEqual(editor.selection, identity)
            XCTAssertNil(editor.activeToken)
            XCTAssertNotNil(LockScreenWidgetPicker.add(identity: identity, variantID: "standard", editor: editor))
            XCTAssertEqual(storage.writes, 1)

            let other = LockScreenWidgetIdentity(providerID: "other", widgetID: "widget")
            registry.replace(providerID: other.providerID,
                             snapshot: .init(lockScreenWidgets: [descriptor]), source: provider)
            let before = storage.data
            let error = LockScreenWidgetPicker.add(identity: other, variantID: "standard", editor: editor)
            XCTAssertTrue(error?.contains("Overlaps another widget") == true)
            XCTAssertEqual(storage.writes, 1)
            XCTAssertNil(editor.activeToken)
            XCTAssertEqual(storage.data, before)
            XCTAssertEqual(try storage.load().placements.count, 1)
        }
    }

    func testPickerFallbackUsesFreshOccupancyAfterMoveAndRemoveAndNeverMovesExisting() throws {
        let storage = try EditorStorage()
        let (editor, registry, provider) = fixture(storage: storage)
        let other = LockScreenWidgetIdentity(providerID: "other", widgetID: "widget")
        registry.replace(providerID: other.providerID, snapshot: .init(lockScreenWidgets: [
            .init(id: other.widgetID, title: "Other", variants: [
                .init(id: "small", title: "Small", width: 100, height: 80)
            ])
        ]), source: provider)
        XCTAssertNil(LockScreenWidgetPicker.add(identity: identity, variantID: "small", editor: editor))
        XCTAssertNil(LockScreenWidgetPicker.add(identity: other, variantID: "small", editor: editor))
        XCTAssertEqual(editor.configuration?.placements.last?.center, .init(x: 0.5, y: 0.404))
        let cached = try XCTUnwrap(editor.pickerPositions.positions(for: XCTUnwrap(editor.selectedDisplay).frame))
        let before = editor.configuration
        let move = try XCTUnwrap(editor.beginDrag(identity: identity, variantID: "small", moving: true))
        XCTAssertFalse(editor.drop(token: move, center: .init(x: 0.5, y: 0.404)), "A over B remains rejected, not auto-placed")
        XCTAssertEqual(editor.configuration, before)
        let moving = try XCTUnwrap(editor.beginDrag(identity: identity, variantID: "small", moving: true))
        XCTAssertTrue(editor.drop(token: moving, center: center))
        let removal = try XCTUnwrap(editor.beginDrag(identity: other, variantID: "small", moving: true))
        XCTAssertTrue(editor.trash(token: removal))
        XCTAssertNil(LockScreenWidgetPicker.add(identity: other, variantID: "small", editor: editor))
        XCTAssertEqual(editor.configuration?.placements.last?.center, .init(x: 0.5, y: 0.5))
        let removalAgain = try XCTUnwrap(editor.beginDrag(identity: other, variantID: "small", moving: true))
        XCTAssertTrue(editor.trash(token: removalAgain))
        let returnToCenter = try XCTUnwrap(editor.beginDrag(identity: identity, variantID: "small", moving: true))
        XCTAssertTrue(editor.drop(token: returnToCenter, center: .init(x: 0.5, y: 0.5)))
        XCTAssertNil(LockScreenWidgetPicker.add(identity: other, variantID: "small", editor: editor))
        XCTAssertEqual(editor.configuration?.placements.last?.center, .init(x: 0.5, y: 0.404))
        XCTAssertTrue(cached === editor.pickerPositions.positions(for: try XCTUnwrap(editor.selectedDisplay).frame))
    }

    func testPickerExclusionFallbackAndNoFitAcrossNativeSizesAndShortNarrowDisplays() throws {
        for (width, height, widgetWidth, widgetHeight) in [
            (1440.0, 450.0, 400.0, 168.0), (1440, 450, 220, 100),
            (450, 900, 320, 112), (1000, 1000, 480, 280), (80, 80, 100, 80)
        ] {
            let storage = try EditorStorage()
            let registry = LockScreenWidgetRegistry()
            let provider = EditorProvider()
            registry.replace(providerID: identity.providerID, snapshot: .init(lockScreenWidgets: [
                .init(id: identity.widgetID, title: "Widget", variants: [
                    .init(id: "size", title: "Size", width: widgetWidth, height: widgetHeight)
                ])
            ]), source: provider)
            let frame = CGRect(x: -1440.25, y: -200.75, width: width, height: height)
            let display = LockScreenWidgetDisplay(displayUUID: UUID().uuidString, displayID: 1,
                isBuiltIn: true, isMain: true, frame: frame)
            let editor = LockScreenWidgetEditor(registry: registry, display: { display },
                load: { try storage.load() }, save: { try storage.save($0) })
            let token = try XCTUnwrap(editor.beginDrag(identity: identity, variantID: "size", moving: false))
            let candidates = [.init(x: 0.5, y: 0.5)] + (try XCTUnwrap(editor.pickerPositions.positions(for: frame))).centers
            let expected = candidates.first { editor.evaluate(token: token, center: $0)?.eligible != nil }
            editor.cancelDrag(token: token)
            let before = storage.data
            let error = LockScreenWidgetPicker.add(identity: identity, variantID: "size", editor: editor)
            XCTAssertEqual(error == nil, expected != nil)
            XCTAssertEqual(editor.configuration?.placements.first?.center, expected)
            XCTAssertEqual(storage.writes, expected == nil ? 0 : 1)
            if expected == nil { XCTAssertEqual(storage.data, before) }
            XCTAssertNil(editor.activeToken)
        }
    }

    func testPickerFallbackRevocationAndSupersedingTokenDoNotWriteOrCancelNewDrag() throws {
        for (change, mutationRead) in [("revoke", 3), ("replace", 3), ("token", 3),
                                       ("revoke", 12), ("replace", 12), ("token", 12)] {
            let storage = try EditorStorage(.init(enabled: true, placements: [
                .init(providerID: identity.providerID, widgetID: identity.widgetID,
                      variantID: "small", center: .init(x: 0.5, y: 0.5))
            ]))
            let (_, registry, provider) = fixture(storage: storage)
            let other = LockScreenWidgetIdentity(providerID: "other", widgetID: "widget")
            let snapshot = LockScreenWidgetSnapshot(lockScreenWidgets: [
                .init(id: "widget", title: "Other", variants: [
                    .init(id: "small", title: "Small", width: 100, height: 80)
                ])
            ])
            registry.replace(providerID: other.providerID, snapshot: snapshot, source: provider)
            let display = LockScreenWidgetDisplay(displayUUID: UUID().uuidString, displayID: 1,
                isBuiltIn: true, isMain: true, frame: CGRect(x: -1000.25, y: -200.75, width: 1000, height: 1000))
            var reads = 0
            var newer: UUID?
            var editor: LockScreenWidgetEditor!
            editor = LockScreenWidgetEditor(registry: registry, display: {
                reads += 1
                // Reads 1/2 are center evaluation/cache geometry; 3 is the first
                // fallback, 12 is the first accepted fallback (0, -96 points).
                // Mutating there must still be rejected by the final guarded drop.
                if reads == mutationRead {
                    if change == "revoke" { registry.remove(providerID: other.providerID) }
                    if change == "replace" {
                        registry.replace(providerID: other.providerID, snapshot: snapshot, source: EditorProvider())
                    }
                    if change == "token" {
                        newer = editor.beginDrag(identity: other, variantID: "small", moving: false)
                    }
                }
                return display
            }, load: { try storage.load() }, save: { try storage.save($0) })
            let before = storage.data
            XCTAssertNotNil(LockScreenWidgetPicker.add(identity: other, variantID: "small", editor: editor))
            XCTAssertEqual(storage.data, before)
            XCTAssertEqual(storage.writes, 0)
            XCTAssertEqual(editor.activeToken, newer)
            if change == "token" { XCTAssertNotNil(newer) }
        }
    }

    func testPickerFallbackFinalCommitRejectsConcurrentStorageAndSaveFailure() throws {
        for failure in ["save", "stale", "corrupt"] {
            let storage = try EditorStorage()
            let (editor, registry, provider) = fixture(storage: storage)
            XCTAssertNil(LockScreenWidgetPicker.add(identity: identity, variantID: "small", editor: editor))
            let other = LockScreenWidgetIdentity(providerID: "other", widgetID: "widget")
            registry.replace(providerID: other.providerID, snapshot: .init(lockScreenWidgets: [
                .init(id: "widget", title: "Other", variants: [
                    .init(id: "small", title: "Small", width: 100, height: 80)
                ])
            ]), source: provider)
            if failure == "save" { storage.failSave = true }
            if failure == "stale" {
                var external = try storage.load()
                external.requestedAppearance.material = .solid
                storage.data = try external.encodedForStorage()
            }
            if failure == "corrupt" { storage.data = Data("corrupt".utf8) }
            let before = storage.data
            XCTAssertNotNil(LockScreenWidgetPicker.add(identity: other, variantID: "small", editor: editor))
            XCTAssertEqual(storage.data, before)
            XCTAssertEqual(storage.writes, 1)
            XCTAssertNil(editor.activeToken)
        }
    }

    func testPickerCenterHonorsDisplayGeometryAndSaveFailure() async throws {
        try await MainActor.run {
            for height in [900.0, 1120.0, 600.0, 450.0] {
                let storage = try EditorStorage()
                let registry = LockScreenWidgetRegistry()
                let provider = EditorProvider()
                registry.replace(providerID: identity.providerID, snapshot: .init(lockScreenWidgets: [
                    .init(id: identity.widgetID, title: "Now Playing", variants: [
                        .init(id: "standard", title: "Standard", width: 320, height: 112)
                    ])
                ]), source: provider)
                let display = LockScreenWidgetDisplay(displayUUID: UUID().uuidString, displayID: 1,
                    isBuiltIn: true, isMain: true, frame: CGRect(x: -1440, y: 200, width: 1440, height: height))
                let editor = LockScreenWidgetEditor(registry: registry, display: { display },
                    load: { try storage.load() }, save: { try storage.save($0) })
                let error = LockScreenWidgetPicker.add(identity: identity, variantID: "standard", editor: editor)
                XCTAssertNil(error, "320 × 112 must fit the center on a 1440 × \(height) display")
                XCTAssertEqual(try storage.load().placements.first?.center, .init(x: 0.5, y: 0.5))
                XCTAssertEqual(storage.writes, 1)
                XCTAssertNil(editor.activeToken)
            }
            let storage = try EditorStorage()
            let (editor, _, _) = fixture(storage: storage, noDisplay: true)
            XCTAssertTrue(LockScreenWidgetPicker.add(identity: identity, variantID: "small", editor: editor)?
                .contains("No selected display") == true)
            XCTAssertEqual(storage.writes, 0)
            XCTAssertNil(editor.activeToken)

            let (savingEditor, _, _) = fixture(storage: storage)
            storage.failSave = true
            XCTAssertTrue(LockScreenWidgetPicker.add(identity: identity, variantID: "small", editor: savingEditor)?
                .contains("Cannot save") == true)
            XCTAssertEqual(storage.writes, 0)
            XCTAssertNil(savingEditor.activeToken)
        }
    }

    func testValidDropPersistsAndMoveKeepsIdentity() async throws {
        try await MainActor.run {
            let storage = try EditorStorage()
            let (editor, registry, _) = fixture(storage: storage)
            XCTAssertEqual(registry.offerings.first?.provenance, .extension)
            try add(editor)
            XCTAssertEqual(storage.writes, 1)
            XCTAssertEqual(try storage.load().placements.first?.center, center)
            let token = try XCTUnwrap(editor.beginDrag(identity: identity, variantID: "small", moving: true))
            let next = LockScreenWidgetCenter(x: 0.16, y: 0.5)
            XCTAssertTrue(editor.evaluate(token: token, center: next)?.reasons.isEmpty == true,
                          "Moving must exclude the old footprint")
            XCTAssertTrue(editor.drop(token: token, center: next))
            XCTAssertEqual(try storage.load().placements.count, 1)
            XCTAssertEqual(try storage.load().placements.first?.center, next)
        }
    }

    func testOffcenterMoveUsesSameAnchorForHoverAndAsyncDropAtEveryScale() async throws {
        try await MainActor.run {
            // Left/bottom inset and clock edge: exact touching is valid, crossing is not.
            let cases: [(LockScreenWidgetCenter, Bool)] = [
                (.init(x: 0.0745, y: 0.5), true), (.init(x: 0.0735, y: 0.5), false),
                (.init(x: 0.15, y: 0.117), true), (.init(x: 0.15, y: 0.116), false),
                (.init(x: 0.5, y: 0.659), true), (.init(x: 0.5, y: 0.660), false)
            ]
            for scale in [0.25, 0.5, 1.5] {
                for (target, valid) in cases {
                    let storage = try EditorStorage()
                    let (editor, _, _) = fixture(storage: storage)
                    try add(editor)
                    let frame = try XCTUnwrap(editor.selectedDisplay).frame
                    let transform = try XCTUnwrap(LockScreenWidgetCanvasTransform(
                        displayFrame: frame, canvasOrigin: CGPoint(x: 17, y: 29), scale: scale))
                    // Grab 30 display points right and 20 above center. In Y-down
                    // source/canvas points this is (+30 * scale, -20 * scale).
                    let sourceGrab = CGSize(width: 30 * scale, height: -20 * scale)
                    let offset = CGSize(width: sourceGrab.width / scale, height: -sourceGrab.height / scale)
                    let token = try XCTUnwrap(editor.beginDrag(identity: identity, variantID: "small",
                                                             moving: true, pointerOffset: offset))
                    let pointer = transform.canvasPoint(fromGlobal: CGPoint(
                        x: frame.minX + target.x * frame.width + offset.width,
                        y: frame.minY + target.y * frame.height + offset.height))
                    let hoverCenter = try XCTUnwrap(editor.center(token: token, canvasPointer: pointer, transform: transform))
                    XCTAssertEqual(hoverCenter.x, target.x, accuracy: 1e-12)
                    XCTAssertEqual(hoverCenter.y, target.y, accuracy: 1e-12)
                    editor.updateHover(center: hoverCenter)
                    let hover = try XCTUnwrap(editor.hover)
                    XCTAssertEqual(hover.eligible != nil, valid)
                    let commitCenter = try XCTUnwrap(editor.center(token: token, canvasPointer: pointer, transform: transform))
                    XCTAssertEqual(editor.evaluate(token: token, center: commitCenter), hover)
                    XCTAssertTrue(editor.beginDrop(token: token))
                    editor.dragSessionEnded(token: token)
                    editor.completeDrop(token: token,
                        data: try JSONEncoder().encode(LockScreenWidgetDragPayload(token: token)), error: nil,
                        center: commitCenter, trash: false)
                    let saved = try XCTUnwrap(storage.load().placements.first).center
                    XCTAssertEqual(saved.x, valid ? target.x : center.x, accuracy: 1e-12)
                    XCTAssertEqual(saved.y, valid ? target.y : center.y, accuracy: 1e-12)
                    XCTAssertEqual(storage.writes, valid ? 2 : 1)
                    XCTAssertNil(editor.activeToken)
                    XCTAssertNil(editor.hover)
                    XCTAssertNil(editor.center(token: token, canvasPointer: pointer, transform: transform))
                }
            }
        }
    }

    func testShelfAddIsCenterAnchoredRegardlessOfThumbnailGrabAndCanvasScale() async throws {
        try await MainActor.run {
            for scale in [0.25, 0.5, 1.5] {
                let storage = try EditorStorage()
                let (editor, _, _) = fixture(storage: storage)
                let frame = try XCTUnwrap(editor.selectedDisplay).frame
                let transform = try XCTUnwrap(LockScreenWidgetCanvasTransform(
                    displayFrame: frame, canvasOrigin: .zero, scale: scale))
                let token = try XCTUnwrap(editor.beginDrag(identity: identity, variantID: "small",
                    moving: false, pointerOffset: CGSize(width: 50, height: -30)))
                let pointer = transform.canvasPoint(fromGlobal: CGPoint(
                    x: frame.minX + center.x * frame.width, y: frame.minY + center.y * frame.height))
                let resolved = try XCTUnwrap(editor.center(token: token, canvasPointer: pointer, transform: transform))
                XCTAssertEqual(resolved.x, center.x, accuracy: 1e-12)
                XCTAssertEqual(resolved.y, center.y, accuracy: 1e-12)
                editor.updateHover(center: resolved)
                XCTAssertNotNil(editor.hover?.eligible)
                XCTAssertTrue(editor.drop(token: token, center: resolved))
                XCTAssertEqual(try storage.load().placements.first?.center, resolved)
            }
        }
    }

    func testInvalidDropAndCancelLeaveStorageUntouched() async throws {
        try await MainActor.run {
            let storage = try EditorStorage()
            let (editor, _, _) = fixture(storage: storage)
            let before = storage.data
            let token = try XCTUnwrap(editor.beginDrag(identity: identity, variantID: "small", moving: false))
            let invalid = LockScreenWidgetCenter(x: 0.5, y: 0.8)
            editor.updateHover(center: invalid)
            XCTAssertTrue(editor.hover?.reasons.contains(.predictedClock) == true)
            XCTAssertFalse(editor.drop(token: token, center: invalid))
            XCTAssertEqual(storage.data, before)
            XCTAssertEqual(storage.writes, 0)
            let canceled = try XCTUnwrap(editor.beginDrag(identity: identity, variantID: "small", moving: false))
            editor.dismiss()
            XCTAssertFalse(editor.drop(token: canceled, center: center))
            XCTAssertFalse(editor.drop(token: UUID(), center: center))
            XCTAssertEqual(storage.writes, 0)
        }
    }

    func testNativeSessionEndClearsHoverAndRejectsOldToken() async throws {
        try await MainActor.run {
            let storage = try EditorStorage()
            let (editor, _, _) = fixture(storage: storage)
            // Both Escape and an outside/unhandled release arrive at the same source callback.
            for _ in 0..<2 {
                let token = try XCTUnwrap(editor.beginDrag(identity: identity, variantID: "small", moving: false))
                editor.updateHover(center: center)
                XCTAssertNotNil(editor.hover)
                editor.dragSessionEnded(token: token)
                XCTAssertNil(editor.activeToken)
                XCTAssertNil(editor.hover)
                XCTAssertFalse(editor.drop(token: token, center: center))
            }
            XCTAssertEqual(storage.writes, 0)
        }
    }

    func testPendingDropSurvivesNativeEndUntilPayloadCallback() async throws {
        try await MainActor.run {
            for endsFirst in [true, false] {
                let storage = try EditorStorage()
                let (editor, _, _) = fixture(storage: storage)
                let token = try XCTUnwrap(editor.beginDrag(identity: identity, variantID: "small", moving: false))
                XCTAssertTrue(editor.beginDrop(token: token))
                if endsFirst {
                    editor.dragSessionEnded(token: token)
                    XCTAssertEqual(editor.activeToken, token)
                }
                editor.completeDrop(token: token,
                    data: try JSONEncoder().encode(LockScreenWidgetDragPayload(token: token)), error: nil,
                    center: center, trash: false)
                if !endsFirst { editor.dragSessionEnded(token: token) }
                XCTAssertNil(editor.activeToken)
                XCTAssertNil(editor.hover)
                XCTAssertEqual(storage.writes, 1)
            }
        }
    }

    func testPayloadFailureRetiresOnlyItsSession() async throws {
        try await MainActor.run {
            let storage = try EditorStorage()
            let (editor, _, _) = fixture(storage: storage)
            let mismatched = try JSONEncoder().encode(LockScreenWidgetDragPayload(token: UUID()))
            for (data, error) in [(nil, nil), (Data("corrupt".utf8), nil), (mismatched, nil),
                                  (mismatched, LockScreenWidgetValidationError.invalidValue)] as [(Data?, Error?)] {
                let token = try XCTUnwrap(editor.beginDrag(identity: identity, variantID: "small", moving: false))
                editor.updateHover(center: center)
                XCTAssertTrue(editor.beginDrop(token: token))
                editor.dragSessionEnded(token: token)
                let loaded = error == nil ? data : try JSONEncoder().encode(LockScreenWidgetDragPayload(token: token))
                editor.completeDrop(token: token, data: loaded, error: error, center: center, trash: false)
                XCTAssertNil(editor.activeToken)
                XCTAssertNil(editor.hover)
            }
            let old = try XCTUnwrap(editor.beginDrag(identity: identity, variantID: "small", moving: false))
            XCTAssertTrue(editor.beginDrop(token: old))
            let newer = try XCTUnwrap(editor.beginDrag(identity: identity, variantID: "small", moving: false))
            editor.updateHover(center: center)
            editor.dragSessionEnded(token: old)
            editor.completeDrop(token: old,
                data: try JSONEncoder().encode(LockScreenWidgetDragPayload(token: old)), error: nil,
                center: center, trash: false)
            editor.completeDrop(token: old, data: nil, error: nil, center: center, trash: false)
            XCTAssertFalse(editor.drop(token: old, center: center))
            XCTAssertFalse(editor.trash(token: old))
            XCTAssertEqual(editor.activeToken, newer)
            XCTAssertNotNil(editor.hover)
            XCTAssertEqual(storage.writes, 0)
        }
    }

    func testUnreadableDataInjectedBeforeEditDisablesEditorWithoutWriting() async throws {
        try await MainActor.run {
            for data in [Data("corrupt".utf8), try JSONEncoder().encode(LockScreenWidgetConfiguration(version: 999))] {
                let storage = try EditorStorage()
                let (editor, _, _) = fixture(storage: storage)
                _ = editor.beginDrag(identity: identity, variantID: "small", moving: false)
                editor.updateHover(center: center)
                storage.data = data
                editor.setEnabled(false)
                XCTAssertNil(editor.configuration)
                XCTAssertNil(editor.activeToken)
                XCTAssertNil(editor.hover)
                XCTAssertTrue(editor.error?.contains("Cannot load widget configuration") == true)
                XCTAssertEqual(storage.data, data)
                XCTAssertEqual(storage.writes, 0)
            }
        }
    }

    func testDuplicateAndStaleSourceRejected() async throws {
        try await MainActor.run {
            let storage = try EditorStorage()
            let (editor, registry, _) = fixture(storage: storage)
            try add(editor)
            XCTAssertNil(editor.beginDrag(identity: identity, variantID: "large", moving: false))
            let token = try XCTUnwrap(editor.beginDrag(identity: identity, variantID: "small", moving: true))
            publish(registry, EditorProvider())
            XCTAssertFalse(editor.drop(token: token, center: center))
            XCTAssertEqual(storage.writes, 1)
            XCTAssertEqual(try storage.load().placements.count, 1)
        }
    }

    func testUnavailablePlacementRetainedSelectableAndRemovableOnlyByTrashDrop() async throws {
        try await MainActor.run {
            let storage = try EditorStorage()
            let (editor, registry, _) = fixture(storage: storage)
            try add(editor)
            registry.remove(providerID: identity.providerID)
            XCTAssertEqual(editor.snapshot().placements.first?.reasons, [.unavailable])
            XCTAssertEqual(storage.writes, 1)
            editor.selection = identity
            XCTAssertEqual(storage.writes, 1, "Selecting alone must not delete")
            let token = try XCTUnwrap(editor.beginDrag(identity: identity, variantID: "small", moving: true))
            XCTAssertTrue(editor.trash(token: token))
            XCTAssertNil(editor.selection)
            XCTAssertTrue(try storage.load().placements.isEmpty)
            XCTAssertEqual(storage.writes, 2)
        }
    }

    func testDirectMoveDragSelectsSourceAndAsyncTrashPersistsWithoutPriorClick() async throws {
        try await MainActor.run {
            let other = LockScreenWidgetPlacement(providerID: "other", widgetID: "widget",
                variantID: "small", center: .init(x: 0.85, y: 0.5))
            for priorSelection in [nil, other.identity] as [LockScreenWidgetIdentity?] {
                let placement = LockScreenWidgetPlacement(providerID: identity.providerID, widgetID: identity.widgetID,
                    variantID: "small", center: center)
                let storage = try EditorStorage(.init(enabled: true, placements: [placement, other]))
                let (editor, _, _) = fixture(storage: storage)
                editor.selection = priorSelection
                let token = try XCTUnwrap(editor.beginDrag(identity: identity, variantID: "small", moving: true))
                XCTAssertEqual(editor.selection, identity)
                XCTAssertEqual(storage.writes, 0, "Starting a move must only change selection")
                XCTAssertTrue(editor.beginDrop(token: token))
                editor.dragSessionEnded(token: token)
                XCTAssertEqual(editor.activeToken, token)
                editor.completeDrop(token: token,
                    data: try JSONEncoder().encode(LockScreenWidgetDragPayload(token: token)), error: nil,
                    center: center, trash: true)
                XCTAssertEqual(try storage.load().placements, [other])
                XCTAssertEqual(editor.configuration?.placements, [other])
                XCTAssertEqual(storage.writes, 1)
                XCTAssertNil(editor.selection)
                XCTAssertNil(editor.activeToken)
            }
        }
    }

    func testFailedDragStartDoesNotChangeSelection() async throws {
        try await MainActor.run {
            let storage = try EditorStorage()
            let (editor, _, _) = fixture(storage: storage)
            try add(editor)
            let other = LockScreenWidgetIdentity(providerID: "other", widgetID: "widget")
            for selection in [nil, identity] as [LockScreenWidgetIdentity?] {
                editor.selection = selection
                XCTAssertNil(editor.beginDrag(identity: identity, variantID: "large", moving: true))
                XCTAssertEqual(editor.selection, selection)
                XCTAssertNil(editor.beginDrag(identity: other, variantID: "small", moving: true))
                XCTAssertEqual(editor.selection, selection)
                XCTAssertNil(editor.beginDrag(identity: identity, variantID: "small", moving: false))
                XCTAssertEqual(editor.selection, selection)
                XCTAssertNil(editor.beginDrag(identity: other, variantID: "small", moving: false))
                XCTAssertEqual(editor.selection, selection)
                XCTAssertNil(editor.activeToken)
            }
            editor.setEnabled(false)
            editor.selection = identity
            XCTAssertNil(editor.beginDrag(identity: identity, variantID: "small", moving: true))
            XCTAssertEqual(editor.selection, identity)
            XCTAssertEqual(storage.writes, 2)
        }
    }

    func testPickerDragStartDoesNotChangeExistingSelection() async throws {
        try await MainActor.run {
            let storage = try EditorStorage()
            let (editor, registry, provider) = fixture(storage: storage)
            try add(editor)
            let other = LockScreenWidgetIdentity(providerID: "other", widgetID: "widget")
            registry.replace(providerID: other.providerID, snapshot: .init(lockScreenWidgets: [
                .init(id: other.widgetID, title: "Other", variants: [
                    .init(id: "small", title: "Small", width: 100, height: 80)
                ])
            ]), source: provider)
            for selection in [nil, identity] as [LockScreenWidgetIdentity?] {
                editor.selection = selection
                let token = try XCTUnwrap(editor.beginDrag(identity: other, variantID: "small", moving: false))
                XCTAssertEqual(editor.selection, selection)
                editor.cancelDrag(token: token)
            }
            XCTAssertEqual(storage.writes, 1)
        }
    }

    func testAsyncTrashOnlyRemovesPlacementOnSuccessfulSelectedDrop() async throws {
        try await MainActor.run {
            // Settings derives its success feedback from this synchronous before/after
            // transition, never from accepting a drop or merely ending a native session.
            for outcome in ["success", "payloadFailure", "deselectedMidDrag", "saveFailure", "cancelled", "superseded", "externalRemoval"] {
                let storage = try EditorStorage()
                let (editor, _, _) = fixture(storage: storage)
                try add(editor)
                let before = try XCTUnwrap(editor.configuration?.placements.first)
                let token = try XCTUnwrap(editor.beginDrag(identity: identity, variantID: "small", moving: true))
                XCTAssertTrue(editor.beginDrop(token: token))
                editor.dragSessionEnded(token: token)
                XCTAssertEqual(editor.activeToken, token)
                var newer: UUID?
                switch outcome {
                case "deselectedMidDrag": editor.selection = nil
                case "saveFailure": storage.failSave = true
                case "cancelled": editor.dismiss()
                case "superseded":
                    newer = try XCTUnwrap(editor.beginDrag(identity: identity, variantID: "small", moving: true))
                case "externalRemoval":
                    var external = try storage.load()
                    external.placements = []
                    storage.data = try external.encodedForStorage()
                default: break
                }
                editor.completeDrop(token: token,
                    data: outcome == "payloadFailure" ? nil : try JSONEncoder().encode(LockScreenWidgetDragPayload(token: token)),
                    error: nil, center: center, trash: true)
                let after = try XCTUnwrap(editor.configuration)
                let removed = !after.placements.contains { $0.identity == before.identity }
                // Concurrent reload can remove the placement, but reports an error:
                // it must not be mistaken for a successful trash transaction.
                XCTAssertEqual(removed && editor.error == nil, outcome == "success", outcome)
                XCTAssertEqual(storage.writes, outcome == "success" ? 2 : 1, outcome)
                XCTAssertEqual(editor.activeToken, newer, outcome)
                if outcome == "success" { XCTAssertNil(editor.selection) }
            }
        }
    }

    func testDisappearanceDuringDragRejectsDropWithoutDeleting() async throws {
        try await MainActor.run {
            let storage = try EditorStorage()
            let (editor, registry, _) = fixture(storage: storage)
            let token = try XCTUnwrap(editor.beginDrag(identity: identity, variantID: "small", moving: false))
            registry.remove(providerID: identity.providerID)
            XCTAssertFalse(editor.drop(token: token, center: center))
            XCTAssertEqual(storage.writes, 0)
        }
    }

    func testInvalidEnlargedVariantRejectedAtOriginalPosition() async throws {
        try await MainActor.run {
            let storage = try EditorStorage()
            let (editor, _, _) = fixture(storage: storage)
            try add(editor)
            let before = storage.data
            XCTAssertFalse(editor.changeVariant(identity: identity, variantID: "large"))
            XCTAssertEqual(storage.data, before)
            XCTAssertEqual(editor.configuration?.placements.first?.variantID, "small")
            XCTAssertEqual(editor.configuration?.placements.first?.center, center)
            XCTAssertTrue(editor.error?.contains("Previous variant and position retained") == true)
        }
    }

    func testValidVariantChangePersistsWithoutMoving() async throws {
        try await MainActor.run {
            let storage = try EditorStorage()
            let (editor, _, _) = fixture(storage: storage)
            let token = try XCTUnwrap(editor.beginDrag(identity: identity, variantID: "small", moving: false))
            let position = LockScreenWidgetCenter(x: 0.5, y: 0.52)
            XCTAssertTrue(editor.drop(token: token, center: position))
            XCTAssertTrue(editor.changeVariant(identity: identity, variantID: "large"))
            XCTAssertEqual(try storage.load().placements.first?.variantID, "large")
            XCTAssertEqual(try storage.load().placements.first?.center, position)
            XCTAssertEqual(storage.writes, 2)
        }
    }

    func testSaveFailureLeavesEditorAndStorageUnchanged() async throws {
        try await MainActor.run {
            let storage = try EditorStorage()
            let editor = LockScreenWidgetEditor(registry: LockScreenWidgetRegistry(), display: { nil },
                load: { try storage.load() }, save: { _ in throw LockScreenWidgetValidationError.invalidValue })
            let before = editor.configuration
            editor.setEnabled(false)
            XCTAssertEqual(editor.configuration, before)
            XCTAssertEqual(try storage.load(), before)
            XCTAssertNotNil(editor.error)
            XCTAssertEqual(storage.writes, 0)
        }
    }

    func testCorruptAndFutureDataCannotBeOverwritten() async throws {
        try await MainActor.run {
            for data in [Data("corrupt".utf8), try JSONEncoder().encode(LockScreenWidgetConfiguration(version: 999))] {
                let storage = try EditorStorage()
                storage.data = data
                let (editor, _, _) = fixture(storage: storage)
                XCTAssertNil(editor.configuration)
                XCTAssertNotNil(editor.error)
                editor.setEnabled(true)
                editor.setAppearance(.default)
                XCTAssertNil(editor.beginDrag(identity: identity, variantID: "small", moving: false))
                XCTAssertEqual(storage.writes, 0)
                XCTAssertEqual(storage.data, data)
            }
        }
    }

    #if canImport(Defaults)
    func testDefaultsStorageToggleIndependenceAndCorruptionProtection() async throws {
        try await MainActor.run {
            let name = "LockScreenEditorTests.\(UUID().uuidString)"
            let suite = try XCTUnwrap(UserDefaults(suiteName: name))
            defer { suite.removePersistentDomain(forName: name) }
            let key = Defaults.Key<Data?>("lockScreenWidgetConfiguration", default: nil, suite: suite)
            let notch = Defaults.Key<Bool>("showOnLockScreen", default: false, suite: suite)
            let editor = LockScreenWidgetEditor(registry: LockScreenWidgetRegistry(), display: { nil },
                load: { try LockScreenWidgetConfigurationStore.load(key: key) },
                save: { try LockScreenWidgetConfigurationStore.save($0, key: key) })
            XCTAssertFalse(editor.configuration?.enabled ?? true)
            Defaults[notch] = true
            editor.reload()
            XCTAssertFalse(editor.configuration?.enabled ?? true)
            editor.setEnabled(true)
            XCTAssertTrue(Defaults[notch])
            Defaults[notch] = false
            editor.reload()
            XCTAssertTrue(editor.configuration?.enabled == true)
            editor.setEnabled(false)
            XCTAssertFalse(Defaults[notch])
            for corrupt in ["wrong type", Data("corrupt".utf8)] as [Any] {
                suite.set(corrupt, forKey: key.name)
                editor.reload()
                XCTAssertNil(editor.configuration)
                editor.setEnabled(true)
                if let expected = corrupt as? Data {
                    XCTAssertEqual(suite.data(forKey: key.name), expected)
                } else {
                    XCTAssertEqual(suite.string(forKey: key.name), "wrong type")
                }
            }
        }
    }
    #endif

    func testGlobalOffPersistsArrangementAndDoesNotTouchNotchPreference() async throws {
        try await MainActor.run {
            let storage = try EditorStorage()
            let (editor, _, _) = fixture(storage: storage)
            try add(editor)
            let placements = editor.configuration?.placements
            // Notch preference deliberately has no route through the widget transaction.
            editor.setEnabled(false)
            XCTAssertEqual(editor.configuration?.placements, placements)
            XCTAssertTrue(editor.snapshot().placements.first?.reasons.contains(.disabled) == true)
            XCTAssertNil(editor.beginDrag(identity: identity, variantID: "small", moving: true))
            editor.setEnabled(true)
            XCTAssertEqual(editor.configuration?.placements, placements)
            XCTAssertEqual(storage.writes, 3)
            XCTAssertFalse(LockScreenWidgetConfiguration().enabled)
        }
    }

    func testExternalChangeReloadAndConcurrentWriteProtection() async throws {
        try await MainActor.run {
            let storage = try EditorStorage()
            let (editor, _, _) = fixture(storage: storage)
            var external = try storage.load()
            external.requestedAppearance.material = .solid
            storage.data = try external.encodedForStorage()
            editor.setEnabled(false)
            XCTAssertEqual(editor.configuration, external)
            XCTAssertEqual(storage.writes, 0)
            storage.data = Data("bad".utf8)
            editor.reload()
            XCTAssertNil(editor.configuration)
            XCTAssertEqual(storage.writes, 0)
        }
    }

    func testNoDisplayNeverPermitsDrop() async throws {
        try await MainActor.run {
            let storage = try EditorStorage()
            let (editor, _, _) = fixture(storage: storage, noDisplay: true)
            let token = try XCTUnwrap(editor.beginDrag(identity: identity, variantID: "small", moving: false))
            XCTAssertEqual(editor.evaluate(token: token, center: center)?.reasons, [.noDisplay])
            XCTAssertFalse(editor.drop(token: token, center: center))
            XCTAssertEqual(storage.writes, 0)
        }
    }

    func testEditorAndFutureConsumerShareSnapshotAndMountIdentityIncludingNullFactory() async throws {
        try await MainActor.run {
            let storage = try EditorStorage()
            let (editor, registry, provider) = fixture(storage: storage)
            try add(editor)
            let saved = try storage.load()
            let consumer = LockScreenWidgetPresentationResolver.resolve(configuration: saved,
                offerings: registry.offerings, display: editor.selectedDisplay, policy: editor.policy,
                capabilities: editor.capabilities)
            XCTAssertEqual(editor.snapshot(), consumer)
            let presentation = try XCTUnwrap(editor.snapshot(preview: true).eligible.first)
            let previewID = try XCTUnwrap(presentation.mountIdentity(in: registry, purpose: .preview))
            let lockedID = try XCTUnwrap(consumer.eligible.first?.mountIdentity(in: registry, purpose: .lockScreen))
            XCTAssertEqual(previewID.widget, lockedID.widget)
            XCTAssertEqual(previewID.generation, lockedID.generation)
            XCTAssertEqual(previewID.context.contentSize, lockedID.context.contentSize)
            XCTAssertEqual(previewID.context.appearance, lockedID.context.appearance)
            provider.returnsContent = false
            let container = registry.mount(previewID)
            XCTAssertNil(container.content)
            XCTAssertEqual(storage.writes, 1)
            XCTAssertEqual(try storage.load(), saved)
        }
    }

    #if canImport(Defaults)
    // The dependency-free package omits Settings; exercise its native source in
    // the app test target, where the actual representable is available.
    func testHostedNativeDragSourceReceivesShelfAndCanvasClicks() async throws {
        try await MainActor.run {
            _ = NSApplication.shared
            let storage = try EditorStorage()
            let (editor, _, _) = fixture(storage: storage)
            for moving in [false, true] {
                var selections = 0
                let source = WidgetDragSource(editor: editor, identity: identity,
                    variantID: "small", moving: moving, select: { selections += 1 })
                let card = Color.gray.allowsHitTesting(false)
                    .frame(width: 140, height: 100)
                    .contentShape(Rectangle()).overlay { source }
                let host = NSHostingView(rootView: Form {
                    Section {
                        if moving {
                            ZStack { Color.black; card }
                                .frame(height: 160)
                        } else {
                            ScrollView(.horizontal) {
                                LazyHStack { card }
                            }.frame(height: 125)
                        }
                    }
                }.formStyle(.grouped))
                let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 500, height: 400),
                    styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.isMovableByWindowBackground = true
                window.contentView = host
                defer { window.close() }
                host.layoutSubtreeIfNeeded()

                func sources(in view: NSView) -> [WidgetDragSource.SourceView] {
                    (view as? WidgetDragSource.SourceView).map { [$0] }
                        ?? view.subviews.flatMap { sources(in: $0) }
                }
                let view = try XCTUnwrap(sources(in: host).first)
                XCTAssertEqual(view.bounds.size, CGSize(width: 140, height: 100))
                XCTAssertFalse(view.isOpaque)
                XCTAssertFalse(view.mouseDownCanMoveWindow)
                let center = NSPoint(x: view.bounds.midX, y: view.bounds.midY)
                let hit = host.hitTest(view.convert(center, to: host.superview))
                XCTAssertTrue(hit === view, "The entire SwiftUI hosting boundary must route to the source")
                let location = view.convert(center, to: nil)
                func event(_ type: NSEvent.EventType) throws -> NSEvent {
                    try XCTUnwrap(NSEvent.mouseEvent(with: type, location: location,
                        modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
                }
                // Dispatch to the resolved receiver, not directly to a manually sized source.
                hit?.mouseDown(with: try event(.leftMouseDown))
                hit?.mouseDragged(with: try event(.leftMouseDragged)) // Below threshold; no native session.
                XCTAssertNil(editor.activeToken)
                hit?.mouseUp(with: try event(.leftMouseUp))
                XCTAssertEqual(selections, 1)
                XCTAssertEqual(storage.writes, 0)
            }
        }
    }
    #endif

    func testContinuousAppearanceChangesDebouncePreviewOnly() async throws {
        let (editor, storage) = try await MainActor.run {
            let storage = try EditorStorage()
            let (editor, _, _) = fixture(storage: storage)
            var appearance = LockScreenWidgetAppearance.default
            appearance.material = .liquidGlass
            editor.setAppearance(appearance)
            appearance.tint = .init(red: 0.2, green: 0.3, blue: 0.4, alpha: 0.5)
            editor.setAppearance(appearance)
            XCTAssertEqual(editor.previewAppearance, .default)
            XCTAssertEqual(editor.configuration?.requestedAppearance, appearance)
            return (editor, storage)
        }
        try await Task.sleep(for: .milliseconds(350))
        try await MainActor.run {
            XCTAssertEqual(editor.previewAppearance, try storage.load().requestedAppearance)
            XCTAssertEqual(editor.capabilities.resolve(editor.previewAppearance).material, .blur)
            XCTAssertEqual(try storage.load().requestedAppearance.material, .liquidGlass)
            XCTAssertEqual(storage.writes, 2)
        }
    }
}
