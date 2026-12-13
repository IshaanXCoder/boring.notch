// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Harsh Vardhan Goswami (@theboringhumane).
// Attribution applies to the extension platform contributions.

import Foundation

enum LockScreenWidgetResolutionReason: Equatable {
    case disabled
    case invalidConfiguration
    case unavailable
    case missingVariant
    case noDisplay
    case invalidDisplay
    case outOfBounds
    case predictedClock
    case predictedAuthentication
    case conflict(LockScreenWidgetIdentity)
}

struct LockScreenWidgetResolvedPresentation: Equatable {
    let identity: LockScreenWidgetIdentity
    let variantID: String
    let sourceGeneration: UUID
    let displayUUID: String
    let contentSize: LockScreenWidgetContext.ContentSize
    let globalFrame: CGRect
    let resolvedAppearance: LockScreenWidgetAppearance

    /// Reauthorize against the live registry; a saved snapshot is never mount authority.
    @MainActor
    func mountIdentity(in registry: LockScreenWidgetRegistry,
                       purpose: LockScreenWidgetContext.Purpose) -> LockScreenWidgetMountID? {
        let context = LockScreenWidgetContext(variantID: variantID, purpose: purpose,
                                              displayID: displayUUID, contentSize: contentSize,
                                              appearance: resolvedAppearance)
        guard let current = registry.mountIdentity(for: identity, context: context),
              current.generation == sourceGeneration else { return nil }
        return current
    }
}

struct LockScreenWidgetPlacementResolution: Equatable {
    let placement: LockScreenWidgetPlacement
    let presentation: LockScreenWidgetResolvedPresentation?
    var reasons: [LockScreenWidgetResolutionReason]

    var eligible: LockScreenWidgetResolvedPresentation? { reasons.isEmpty ? presentation : nil }
}

struct LockScreenWidgetPresentationSnapshot: Equatable {
    let display: LockScreenWidgetDisplay?
    let placements: [LockScreenWidgetPlacementResolution]

    var eligible: [LockScreenWidgetResolvedPresentation] { placements.compactMap(\.eligible) }
}

/// Value-only resolution. No storage writes, controller creation, or session gate.
enum LockScreenWidgetPresentationResolver {
    static func resolve(configuration: LockScreenWidgetConfiguration,
                        offerings: [LockScreenWidgetOffering], display: LockScreenWidgetDisplay?,
                        policy: LockScreenWidgetGeometryPolicy,
                        capabilities: LockScreenWidgetMaterialCapabilities) -> LockScreenWidgetPresentationSnapshot {
        guard (try? configuration.validate()) != nil else {
            return .init(display: display, placements: configuration.placements.map {
                .init(placement: $0, presentation: nil, reasons: [.invalidConfiguration])
            })
        }
        let appearance = capabilities.resolve(configuration.requestedAppearance)
        var results = configuration.placements.map { placement -> LockScreenWidgetPlacementResolution in
            func rejected(_ reason: LockScreenWidgetResolutionReason) -> LockScreenWidgetPlacementResolution {
                .init(placement: placement, presentation: nil, reasons: [reason])
            }
            guard let offering = offerings.first(where: { $0.id == placement.identity }) else {
                return rejected(.unavailable)
            }
            guard let variant = offering.descriptor.variants.first(where: { $0.id == placement.variantID }),
                  let generation = offering.generations[variant.id] else { return rejected(.missingVariant) }
            guard let display else { return rejected(.noDisplay) }
            guard display.isValid, let uuid = display.displayUUID else { return rejected(.invalidDisplay) }
            let size = LockScreenWidgetContext.ContentSize(width: variant.width, height: variant.height)
            let frame = LockScreenWidgetGeometry.frame(center: placement.center, size: size, on: display)
            let presentation = LockScreenWidgetResolvedPresentation(identity: placement.identity,
                variantID: variant.id, sourceGeneration: generation, displayUUID: uuid,
                contentSize: size, globalFrame: frame, resolvedAppearance: appearance)
            return .init(placement: placement, presentation: presentation,
                         reasons: LockScreenWidgetGeometry.reasons(for: frame, on: display, policy: policy))
        }
        // Freeze the individually valid set BEFORE adding pairwise conflicts.
        // Every participant is suppressed, including all nodes in an A-B-C chain.
        let valid = results.indices.filter { results[$0].reasons.isEmpty }
        if let display {
            for (offset, i) in valid.enumerated() {
                for j in valid.dropFirst(offset + 1) {
                    guard let a = results[i].presentation, let b = results[j].presentation,
                          LockScreenWidgetGeometry.conflicts(a.globalFrame, b.globalFrame,
                                                            gap: policy.gap(on: display)) else { continue }
                    results[i].reasons.append(.conflict(b.identity))
                    results[j].reasons.append(.conflict(a.identity))
                }
            }
        }
        // Disabled is a neutral global eligibility gate, not loss of saved entries
        // or a substitute for geometry diagnostics. The secure controller owns session activation.
        if !configuration.enabled {
            for index in results.indices { results[index].reasons.append(.disabled) }
        }
        return .init(display: display, placements: results)
    }

    /// Prospective arrangement replaces the moving identity's old footprint.
    /// Existing conflicts do not grant permission to silently displace any participant.
    /// Editor validity is independent of the global enabled toggle.
    static func evaluateCandidate(_ candidate: LockScreenWidgetPlacement,
                                  configuration: LockScreenWidgetConfiguration,
                                  offerings: [LockScreenWidgetOffering], display: LockScreenWidgetDisplay?,
                                  policy: LockScreenWidgetGeometryPolicy,
                                  capabilities: LockScreenWidgetMaterialCapabilities) -> LockScreenWidgetPlacementResolution {
        var prospective = configuration
        prospective.enabled = true
        prospective.placements.removeAll { $0.identity == candidate.identity }
        prospective.placements.append(candidate)
        return resolve(configuration: prospective, offerings: offerings, display: display,
                       policy: policy, capabilities: capabilities).placements.last!
    }
}
