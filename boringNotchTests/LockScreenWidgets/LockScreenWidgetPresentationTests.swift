// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Harsh Vardhan Goswami (@theboringhumane).
// Attribution applies to the extension platform contributions.

import AppKit
import XCTest
@testable import boringNotch

final class LockScreenWidgetPresentationTests: XCTestCase {
    private let policy = LockScreenWidgetGeometryPolicy.provisional
    private let capabilities = LockScreenWidgetMaterialCapabilities(liquidGlass: false, frostedGlass: false)
    private let uuid = UUID().uuidString

    private func display(frame: CGRect = CGRect(x: -1200, y: -300, width: 1000, height: 1000),
                         id: UInt32 = 1, builtIn: Bool = false, main: Bool = false) -> LockScreenWidgetDisplay {
        .init(displayUUID: uuid, displayID: id, isBuiltIn: builtIn, isMain: main, frame: frame)
    }

    private func placement(_ id: String, x: Double = 0.2, y: Double = 0.5) -> LockScreenWidgetPlacement {
        .init(providerID: "test", widgetID: id, variantID: "small", center: .init(x: x, y: y))
    }

    private func offering(_ id: String, width: Double = 100, height: Double = 80,
                          generation: UUID = UUID()) -> LockScreenWidgetOffering {
        .init(id: .init(providerID: "test", widgetID: id),
              descriptor: .init(id: id, title: id, variants: [
                .init(id: "small", title: "Small", width: width, height: height)
              ]), generations: ["small": generation])
    }

    private func resolve(_ placements: [LockScreenWidgetPlacement], offerings: [LockScreenWidgetOffering],
                         display: LockScreenWidgetDisplay? = nil, enabled: Bool = true) -> LockScreenWidgetPresentationSnapshot {
        LockScreenWidgetPresentationResolver.resolve(
            configuration: .init(enabled: enabled, placements: placements), offerings: offerings,
            display: display, policy: policy, capabilities: capabilities)
    }

    func testDisplaySelectionOrderAndInvalidSelectedDisplay() {
        let first = display(id: 1), main = display(id: 2, main: true), cgMain = display(id: 3)
        let builtIn = display(id: 4, builtIn: true)
        XCTAssertEqual(LockScreenWidgetDisplayResolver.resolve([first, main, cgMain, builtIn], mainDisplayID: 3), builtIn)
        XCTAssertEqual(LockScreenWidgetDisplayResolver.resolve([first, main, cgMain], mainDisplayID: 3), cgMain)
        XCTAssertEqual(LockScreenWidgetDisplayResolver.resolve([first, main], mainDisplayID: 3), main)
        XCTAssertEqual(LockScreenWidgetDisplayResolver.resolve([first], mainDisplayID: 3), first)
        XCTAssertNil(LockScreenWidgetDisplayResolver.resolve([], mainDisplayID: 3))
        XCTAssertEqual(resolve([placement("a")], offerings: [offering("a")]).placements[0].reasons, [.noDisplay])
        for frame in [CGRect(x: 0, y: 0, width: 0, height: 100),
                      CGRect(x: 0, y: 0, width: -1, height: 100),
                      CGRect(x: Double.nan, y: 0, width: 100, height: 100)] {
            let invalid = display(frame: frame, builtIn: true)
            XCTAssertFalse(invalid.isValid)
            XCTAssertEqual(LockScreenWidgetDisplayResolver.resolve([first, invalid], mainDisplayID: 1)?.isBuiltIn, true)
            XCTAssertEqual(resolve([placement("a")], offerings: [offering("a")], display: invalid)
                .placements[0].reasons, [.invalidDisplay])
        }
        let noUUID = LockScreenWidgetDisplay(displayUUID: nil, displayID: 1, isBuiltIn: false,
                                             isMain: false, frame: first.frame)
        XCTAssertFalse(noUUID.isValid)
    }

    func testFractionalGlobalGeometryAndCanvasRoundTrip() throws {
        let screen = display(frame: CGRect(x: -1200.25, y: -300.5, width: 1000.5, height: 800.25))
        let frame = LockScreenWidgetGeometry.frame(center: .init(x: 0.2, y: 0.5),
                                                   size: .init(width: 100.5, height: 80.25), on: screen)
        XCTAssertEqual(frame.midX, -1000.15, accuracy: 0.000001)
        XCTAssertEqual(frame.midY, 99.625, accuracy: 0.000001)
        XCTAssertEqual(frame.width, 100.5)
        let transform = try XCTUnwrap(LockScreenWidgetCanvasTransform(displayFrame: screen.frame,
                                      canvasOrigin: CGPoint(x: 17.5, y: 30.25), scale: 0.375))
        XCTAssertEqual(transform.canvasPoint(fromGlobal: CGPoint(x: screen.frame.minX, y: screen.frame.maxY)),
                       CGPoint(x: 17.5, y: 30.25))
        let canvas = transform.canvasRect(fromGlobal: frame)
        XCTAssertEqual(canvas.width, frame.width * 0.375)
        let restored = transform.globalRect(fromCanvas: canvas)
        XCTAssertEqual(restored.minX, frame.minX, accuracy: 0.000001)
        XCTAssertEqual(restored.minY, frame.minY, accuracy: 0.000001)
        XCTAssertEqual(restored.size, frame.size)
        let point = CGPoint(x: -123.5, y: 50.25)
        XCTAssertEqual(transform.globalPoint(fromCanvas: transform.canvasPoint(fromGlobal: point)), point)
        XCTAssertNil(LockScreenWidgetCanvasTransform(displayFrame: screen.frame, canvasOrigin: .zero, scale: 0))
    }

    func testProvisionalGuidesTouchingAndGapEndpoints() {
        let screen = display(frame: CGRect(x: 0, y: 0, width: 1000, height: 1000))
        XCTAssertEqual(policy.allowedFrame(on: screen), CGRect(x: 24.5, y: 77, width: 951, height: 825))
        let exclusions = policy.predictedExclusions(on: screen)
        XCTAssertEqual(exclusions[0].minX, 325)
        XCTAssertEqual(exclusions[0].minY, 699, accuracy: 0.000001)
        XCTAssertEqual(exclusions[0].width, 350)
        XCTAssertEqual(exclusions[0].maxY, 881, accuracy: 0.000001)
        XCTAssertEqual(exclusions[1].minX, 360)
        XCTAssertEqual(exclusions[1].minY, 91, accuracy: 0.000001)
        XCTAssertEqual(exclusions[1].width, 280)
        XCTAssertEqual(exclusions[1].maxY, 329, accuracy: 0.000001)
        XCTAssertEqual(policy.gap(on: screen), 15)
        let boundary = CGRect(x: 24.5, y: 400, width: 100, height: 80)
        for rect in [boundary, CGRect(x: 875.5, y: 400, width: 100, height: 80),
                     CGRect(x: 100, y: 77, width: 100, height: 80),
                     CGRect(x: 100, y: 822, width: 100, height: 80)] {
            XCTAssertTrue(LockScreenWidgetGeometry.reasons(for: rect, on: screen, policy: policy).isEmpty)
        }
        XCTAssertEqual(policy.gap(on: display(frame: CGRect(x: 0, y: 0, width: 1000, height: 600))), 9)
        XCTAssertEqual(LockScreenWidgetGeometry.reasons(for: boundary.offsetBy(dx: -0.001, dy: 0), on: screen,
                                                       policy: policy), [.outOfBounds])
        let touching = CGRect(x: exclusions[0].minX - 100, y: 700, width: 100, height: 80)
        XCTAssertFalse(LockScreenWidgetGeometry.overlaps(touching, exclusions[0]))
        XCTAssertTrue(LockScreenWidgetGeometry.overlaps(touching.offsetBy(dx: 0.001, dy: 0), exclusions[0]))
        let a = CGRect(x: 0, y: 0, width: 100, height: 80)
        XCTAssertFalse(LockScreenWidgetGeometry.conflicts(a, a.offsetBy(dx: 115, dy: 0), gap: 15))
        XCTAssertTrue(LockScreenWidgetGeometry.conflicts(a, a.offsetBy(dx: 114.999, dy: 0), gap: 15))
        XCTAssertFalse(LockScreenWidgetGeometry.conflicts(a, a.offsetBy(dx: 0, dy: 95), gap: 15))
        XCTAssertTrue(LockScreenWidgetGeometry.conflicts(a, a.offsetBy(dx: 112, dy: 92), gap: 15))
        XCTAssertFalse(LockScreenWidgetGeometry.conflicts(a, a.offsetBy(dx: 100, dy: 0), gap: 0))
    }

    func testFractionalGapAfterNormalizedRoundTrip() {
        for origin in [CGPoint.zero, CGPoint(x: -1920.25, y: -1080.5)] {
            let screen = display(frame: CGRect(origin: origin, size: CGSize(width: 1920, height: 1080)))
            let gap = policy.gap(on: screen)
            let a = placement("a", x: 0.15, y: 0.5)
            let offerings = [offering("a"), offering("b")]
            // Both axes and both ordering directions must retain the exact gap.
            for axis in [0, 1] {
                for direction in [-1.0, 1.0] {
                    for deficit in [0.0, 0.000001] {
                        var b = placement("b", x: a.center.x, y: a.center.y)
                        if axis == 0 {
                            b.center.x += direction * (100 + gap - deficit) / screen.frame.width
                        } else {
                            b.center.y += direction * (80 + gap - deficit) / screen.frame.height
                        }
                        let snapshot = resolve([a, b], offerings: offerings, display: screen)
                        let candidate = LockScreenWidgetPresentationResolver.evaluateCandidate(b,
                            configuration: .init(enabled: true, placements: [a]), offerings: offerings,
                            display: screen, policy: policy, capabilities: capabilities)
                        if deficit == 0 {
                            XCTAssertEqual(snapshot.eligible.count, 2)
                            XCTAssertTrue(candidate.reasons.isEmpty)
                        } else {
                            XCTAssertEqual(snapshot.placements[0].reasons, [.conflict(b.identity)])
                            XCTAssertEqual(snapshot.placements[1].reasons, [.conflict(a.identity)])
                            XCTAssertEqual(candidate.reasons, [.conflict(a.identity)])
                        }
                    }
                }
            }
        }
    }

    func testFractionalInsetAndExclusionEndpointsAfterNormalizedRoundTrip() {
        for origin in [CGPoint.zero, CGPoint(x: -1920.25, y: -1080.5)] {
            let screen = display(frame: CGRect(origin: origin, size: CGSize(width: 1920, height: 1080)))
            let allowed = policy.allowedFrame(on: screen)
            let exclusions = policy.predictedExclusions(on: screen)
            // Each delta points from an exactly allowed endpoint into forbidden space.
            var cases: [(CGRect, Double, Double, LockScreenWidgetResolutionReason)] = [
                (CGRect(x: allowed.minX, y: origin.y + 500, width: 10, height: 10), -1, 0, .outOfBounds),
                (CGRect(x: allowed.maxX - 10, y: origin.y + 500, width: 10, height: 10), 1, 0, .outOfBounds),
                (CGRect(x: origin.x + 200, y: allowed.minY, width: 10, height: 10), 0, -1, .outOfBounds),
                (CGRect(x: origin.x + 200, y: allowed.maxY - 10, width: 10, height: 10), 0, 1, .outOfBounds)
            ]
            for (index, exclusion) in exclusions.enumerated() {
                let reason: LockScreenWidgetResolutionReason = index == 0 ? .predictedClock : .predictedAuthentication
                cases.append((CGRect(x: exclusion.minX - 10, y: exclusion.midY - 5,
                                     width: 10, height: 10), 1, 0, reason))
                cases.append((CGRect(x: exclusion.maxX, y: exclusion.midY - 5,
                                     width: 10, height: 10), -1, 0, reason))
                cases.append((CGRect(x: exclusion.midX - 5, y: exclusion.minY - 10,
                                     width: 10, height: 10), 0, 1, reason))
                cases.append((CGRect(x: exclusion.midX - 5, y: exclusion.maxY,
                                     width: 10, height: 10), 0, -1, reason))
            }
            for (frame, dx, dy, reason) in cases {
                for intrusion in [0.0, 0.000001] {
                    let moved = frame.offsetBy(dx: dx * intrusion, dy: dy * intrusion)
                    let saved = placement("a", x: (moved.midX - origin.x) / screen.frame.width,
                                          y: (moved.midY - origin.y) / screen.frame.height)
                    let offerings = [offering("a", width: 10, height: 10)]
                    let expected: [LockScreenWidgetResolutionReason] = intrusion == 0 ? [] : [reason]
                    XCTAssertEqual(resolve([saved], offerings: offerings, display: screen).placements[0].reasons,
                                   expected)
                    let candidate = LockScreenWidgetPresentationResolver.evaluateCandidate(saved,
                        configuration: .init(enabled: true, placements: []), offerings: offerings,
                        display: screen, policy: policy, capabilities: capabilities)
                    XCTAssertEqual(candidate.reasons, expected)
                }
            }
        }
    }

    func testNativeWidgetFootprintsAtCenterAndOffCenterAcrossScreenSizes() {
        let screens: [(Double, Double)] = [(1440, 450), (1440, 600), (1440, 900), (800, 600), (500, 600)]
        for origin in [CGPoint.zero, CGPoint(x: -1440.25, y: -300.5)] {
            for (width, height) in screens {
                let screen = display(frame: CGRect(origin: origin, size: CGSize(width: width, height: height)))
                for (widgetWidth, widgetHeight) in [(400.0, 168.0), (220.0, 100.0)] {
                    for x in [0.5, 0.2] {
                        let saved = placement("a", x: x)
                        let offerings = [offering("a", width: widgetWidth, height: widgetHeight)]
                        let expected: [LockScreenWidgetResolutionReason]
                        if x == 0.2 && (width == 500 || (width == 800 && widgetWidth == 400)) {
                            expected = [.outOfBounds]
                        } else if x == 0.5 && height == 450 && widgetWidth == 400 {
                            expected = [.predictedAuthentication]
                        } else {
                            expected = []
                        }
                        let result = resolve([saved], offerings: offerings, display: screen).placements[0]
                        XCTAssertEqual(result.reasons, expected,
                            "\(widgetWidth)×\(widgetHeight) at x=\(x) on \(width)×\(height), origin \(origin)")
                        XCTAssertEqual(result.presentation?.globalFrame.size,
                                       CGSize(width: widgetWidth, height: widgetHeight))
                        let candidate = LockScreenWidgetPresentationResolver.evaluateCandidate(saved,
                            configuration: .init(placements: []), offerings: offerings, display: screen,
                            policy: policy, capabilities: capabilities)
                        XCTAssertEqual(candidate.reasons, expected)
                    }
                }
            }
        }
    }

    func testNewlyEligibleSavedPlacementsRevalidateWithoutChangingConfiguration() throws {
        let oldPolicy = LockScreenWidgetGeometryPolicy(horizontalInset: 0.035, topInset: 0.14,
            bottomInset: 0.11, predictedClock: CGRect(x: 0.25, y: 0.08, width: 0.5, height: 0.26),
            predictedAuthentication: CGRect(x: 0.3, y: 0.62, width: 0.4, height: 0.34), gapFraction: 0.015)
        let screen = display()
        let saved = [placement("left", x: 0.08), placement("right", x: 0.92),
                     placement("top", x: 0.15, y: 0.85), placement("bottom", x: 0.15, y: 0.12),
                     placement("clock", x: 0.27, y: 0.8), placement("auth", x: 0.3, y: 0.2)]
        for entry in saved {
            let config = LockScreenWidgetConfiguration(enabled: true, placements: [entry])
            let bytes = try config.encodedForStorage()
            let offerings = [offering(entry.widgetID)]
            let old = LockScreenWidgetPresentationResolver.resolve(configuration: config, offerings: offerings,
                display: screen, policy: oldPolicy, capabilities: capabilities)
            XCTAssertTrue(old.eligible.isEmpty)
            let updated = resolve(config.placements, offerings: offerings, display: screen)
            XCTAssertEqual(updated.eligible.map(\.identity), [entry.identity])
            XCTAssertEqual(updated.placements.map(\.placement), config.placements)
            XCTAssertEqual(try config.encodedForStorage(), bytes)
        }
        // The formerly out-of-bounds entry now reserves space: neither saved order wins.
        let pair = [saved[0], placement("neighbor", x: 0.18)]
        let config = LockScreenWidgetConfiguration(enabled: true, placements: pair)
        let bytes = try config.encodedForStorage()
        let offerings = pair.map { offering($0.widgetID) }
        let old = LockScreenWidgetPresentationResolver.resolve(configuration: config, offerings: offerings,
            display: screen, policy: oldPolicy, capabilities: capabilities)
        XCTAssertEqual(old.eligible.map(\.identity), [pair[1].identity])
        for entries in [pair, Array(pair.reversed())] {
            let updated = resolve(entries, offerings: offerings, display: screen)
            XCTAssertTrue(updated.eligible.isEmpty)
            for result in updated.placements {
                let other = pair.first { $0.identity != result.placement.identity }!
                XCTAssertEqual(result.reasons, [.conflict(other.identity)])
            }
        }
        let candidate = LockScreenWidgetPresentationResolver.evaluateCandidate(pair[0], configuration: config,
            offerings: offerings, display: screen, policy: policy, capabilities: capabilities)
        XCTAssertEqual(candidate.reasons, [.conflict(pair[1].identity)])
        XCTAssertEqual(try config.encodedForStorage(), bytes)
    }

    func testAllConflictParticipantsRetainedWithoutGreedyWinner() {
        let placements = [placement("a", x: 0.2), placement("b", x: 0.31), placement("c", x: 0.42)]
        let offerings = [offering("a"), offering("b"), offering("c")]
        let snapshot = resolve(placements, offerings: offerings, display: display())
        XCTAssertTrue(snapshot.eligible.isEmpty)
        XCTAssertEqual(snapshot.placements.map(\.placement), placements)
        XCTAssertEqual(snapshot.placements[0].reasons, [.conflict(placements[1].identity)])
        XCTAssertEqual(snapshot.placements[1].reasons, [.conflict(placements[0].identity), .conflict(placements[2].identity)])
        XCTAssertEqual(snapshot.placements[2].reasons, [.conflict(placements[1].identity)])
        let reversed = resolve(placements.reversed(), offerings: offerings, display: display())
        XCTAssertTrue(reversed.eligible.isEmpty)
        XCTAssertEqual(Set(reversed.placements.map { $0.reasons.count }), Set([1, 2]))
    }

    func testUnavailableMissingVariantAndInvalidGeometryDoNotReserveSpace() {
        var missing = placement("missing")
        missing.variantID = "removed"
        let placements = [placement("a"), placement("gone"), missing,
                          placement("outside", x: 0), placement("clock", x: 0.5, y: 0.75)]
        let offerings = [offering("a"), offering("missing"), offering("outside", width: 480), offering("clock")]
        let snapshot = resolve(placements, offerings: offerings, display: display())
        XCTAssertEqual(snapshot.eligible.map(\.identity), [placements[0].identity])
        XCTAssertEqual(snapshot.placements[1].reasons, [.unavailable])
        XCTAssertEqual(snapshot.placements[2].reasons, [.missingVariant])
        XCTAssertEqual(snapshot.placements[3].reasons, [.outOfBounds])
        XCTAssertEqual(snapshot.placements[4].reasons, [.predictedClock])
        let disabled = resolve(placements, offerings: offerings, display: display(), enabled: false)
        XCTAssertTrue(disabled.eligible.isEmpty)
        XCTAssertEqual(disabled.placements.count, placements.count)
        XCTAssertTrue(disabled.placements.allSatisfy { $0.reasons.contains(.disabled) })
    }

    func testExcludedPlacementsDoNotSuppressNearbyValidPlacements() {
        // Ten points apart (<15), but the clock participant is individually excluded.
        let saved = [placement("valid", x: 0.35, y: 0.65), placement("clock", x: 0.35, y: 0.74)]
        let snapshot = resolve(saved, offerings: [offering("valid"), offering("clock")], display: display())
        XCTAssertEqual(snapshot.eligible.map(\.identity), [saved[0].identity])
        XCTAssertEqual(snapshot.placements[1].reasons, [.predictedClock])
        let auth = resolve([placement("auth", x: 0.5, y: 0.2)], offerings: [offering("auth")], display: display())
        XCTAssertEqual(auth.placements[0].reasons, [.predictedAuthentication])
    }

    func testCandidateSelfExclusionAndConflictsWithSuppressedParticipantsNoMutations() throws {
        let a = placement("a"), b = placement("b", x: 0.5), c = placement("c", x: 0.6)
        let config = LockScreenWidgetConfiguration(placements: [a, b, c])
        let before = try LockScreenWidgetConfiguration.decodeStored(config.encodedForStorage())
        let offerings = [offering("a"), offering("b"), offering("c")]
        func evaluate(_ candidate: LockScreenWidgetPlacement) -> LockScreenWidgetPlacementResolution {
            LockScreenWidgetPresentationResolver.evaluateCandidate(candidate, configuration: config,
                offerings: offerings, display: display(), policy: policy, capabilities: capabilities)
        }
        XCTAssertTrue(evaluate(a).reasons.isEmpty)
        var moved = a
        moved.center.x = 0.4
        XCTAssertEqual(evaluate(moved).reasons, [.conflict(b.identity)])
        moved.center.x = 0
        XCTAssertTrue(evaluate(moved).reasons.contains(.outOfBounds))
        XCTAssertEqual(config, before)
        XCTAssertEqual(config.placements, [a, b, c])
    }

    func testAppearanceFallbackPreservesIntentAndOnlyChangesUnsupportedGlass() {
        let tint = LockScreenWidgetTint(red: 0.2, green: 0.4, blue: 0.6, alpha: 0.3)
        for material in LockScreenWidgetMaterial.allCases {
            let requested = LockScreenWidgetAppearance(material: material, tint: tint)
            let resolved = capabilities.resolve(requested)
            let glass = material == .liquidGlass || material == .frostedGlass
            XCTAssertEqual(resolved.material, glass ? .blur : material)
            XCTAssertEqual(resolved.tint, tint)
            XCTAssertEqual(LockScreenWidgetMaterialCapabilities(liquidGlass: true, frostedGlass: true)
                .resolve(requested), requested)
            if material == .solid { XCTAssertEqual(resolved.effectiveTint?.alpha, 0.95) }
            if material == .clear { XCTAssertNil(resolved.effectiveTint) }
        }
    }

    @MainActor
    func testDimensionUpdatesAndReauthorizationRejectStaleSnapshots() throws {
        final class Provider: LockScreenWidgetProvider {
            func lockScreenWidgetController(id: String, context: LockScreenWidgetContext,
                                            expected: LockScreenWidgetDescriptor) -> NSViewController? { nil }
        }
        let registry = LockScreenWidgetRegistry(), provider = Provider()
        let saved = LockScreenWidgetConfiguration(enabled: true, requestedAppearance: .init(material: .liquidGlass,
            tint: .init(red: 1, green: 1, blue: 1, alpha: 0.2)), placements: [placement("a")])
        let before = try LockScreenWidgetConfiguration.decodeStored(saved.encodedForStorage())
        func publish(_ width: Double) {
            registry.replace(providerID: "test", snapshot: .init(lockScreenWidgets: [offering("a", width: width).descriptor]),
                             source: provider)
        }
        func snapshot() -> LockScreenWidgetPresentationSnapshot {
            LockScreenWidgetPresentationResolver.resolve(configuration: saved, offerings: registry.offerings,
                display: display(), policy: policy, capabilities: capabilities)
        }
        publish(100)
        let old = try XCTUnwrap(snapshot().eligible.first)
        XCTAssertEqual(old.resolvedAppearance.material, .blur)
        let mount = try XCTUnwrap(old.mountIdentity(in: registry, purpose: .lockScreen))
        XCTAssertEqual(mount.context.displayID, uuid)
        XCTAssertEqual(mount.context.contentSize.width, 100)
        publish(120.5)
        XCTAssertNil(old.mountIdentity(in: registry, purpose: .preview))
        let updated = try XCTUnwrap(snapshot().eligible.first)
        XCTAssertEqual(updated.globalFrame.width, 120.5)
        XCTAssertEqual(updated.globalFrame.midX, old.globalFrame.midX)
        XCTAssertNotEqual(updated.sourceGeneration, old.sourceGeneration)
        XCTAssertNotNil(updated.mountIdentity(in: registry, purpose: .preview))
        // New dimensions can invalidate an unchanged saved center; never relocate it.
        publish(480)
        XCTAssertTrue(snapshot().eligible.isEmpty)
        XCTAssertEqual(snapshot().placements[0].reasons, [.outOfBounds])
        registry.remove(providerID: "test")
        XCTAssertNil(updated.mountIdentity(in: registry, purpose: .lockScreen))
        XCTAssertEqual(snapshot().placements[0].reasons, [.unavailable])
        XCTAssertEqual(saved, before)
    }
}
