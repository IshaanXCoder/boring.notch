// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Harsh Vardhan Goswami (@theboringhumane).
// Attribution applies to the extension platform contributions.

import Foundation

enum LockScreenWidgetMaterial: String, Codable, CaseIterable, Sendable {
    case liquidGlass, frostedGlass, blur, solid, clear
}

struct LockScreenWidgetTint: Codable, Hashable, Sendable {
    let red: Double
    let green: Double
    let blue: Double
    let alpha: Double

    var isValid: Bool {
        [red, green, blue, alpha].allSatisfy { $0.isFinite && (0...1).contains($0) }
    }
}

/// Requested preferences are persisted; effective background values are not.
/// RGB is sRGB. No value here changes foreground/content opacity.
struct LockScreenWidgetAppearance: Codable, Hashable, Sendable {
    var material: LockScreenWidgetMaterial
    var tint: LockScreenWidgetTint
    var liquidGlassVariant: Int? = nil

    init(material: LockScreenWidgetMaterial, tint: LockScreenWidgetTint, liquidGlassVariant: Int? = nil) {
        self.material = material
        self.tint = tint
        self.liquidGlassVariant = liquidGlassVariant
    }

    private enum CodingKeys: String, CodingKey { case material, tint, liquidGlassVariant }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        material = try values.decode(LockScreenWidgetMaterial.self, forKey: .material)
        tint = try values.decode(LockScreenWidgetTint.self, forKey: .tint)
        liquidGlassVariant = try values.decodeIfPresent(Int.self, forKey: .liquidGlassVariant)
        guard isValid else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                debugDescription: "Appearance requires valid tint and a named glass variant (5, 11 or 19)"))
        }
    }

    // Neutral white follows Constants.swift's white slider-color default.
    // Zero tint alpha leaves the default blur untinted.
    static let `default` = Self(material: .blur,
                                tint: LockScreenWidgetTint(red: 1, green: 1, blue: 1, alpha: 0))

    var isValid: Bool { tint.isValid && (liquidGlassVariant.map { [5, 11, 19].contains($0) } ?? true) }

    /// Source-SDK adapter; does not alter persisted or factory-context values.
    func swiftUIAppearance() throws -> WidgetAppearance {
        let sdkMaterial: WidgetAppearance.Material
        switch material {
        case .liquidGlass: sdkMaterial = .liquidGlass
        case .frostedGlass: sdkMaterial = .frostedGlass
        case .blur: sdkMaterial = .blur
        case .solid: sdkMaterial = .solid
        case .clear: sdkMaterial = .clear
        }
        return try WidgetAppearance(material: sdkMaterial,
                                    tint: .init(red: tint.red, green: tint.green, blue: tint.blue, alpha: tint.alpha),
                                    liquidGlassVariant: liquidGlassVariant)
    }

    /// Clear has no background at all, rather than a transparent material.
    var hasBackground: Bool { material != .clear }

    var effectiveTint: LockScreenWidgetTint? {
        guard hasBackground else { return nil }
        return LockScreenWidgetTint(red: tint.red, green: tint.green, blue: tint.blue,
                                    alpha: material == .solid ? 0.95 : tint.alpha)
    }
}

/// Availability only; this does not establish physical secure-window rendering.
struct LockScreenWidgetMaterialCapabilities {
    let liquidGlass: Bool
    let frostedGlass: Bool

    static var current: Self {
        if #available(macOS 26, *) {
            return Self(liquidGlass: true, frostedGlass: true)
        }
        return Self(liquidGlass: false, frostedGlass: true)
    }

    func resolve(_ requested: LockScreenWidgetAppearance) -> LockScreenWidgetAppearance {
        var resolved = requested
        if (requested.material == .liquidGlass && !liquidGlass)
            || (requested.material == .frostedGlass && !frostedGlass) {
            resolved.material = .blur
        }
        return resolved
    }
}

/// Factory data shared by preview and native mounting. Appearance is resolved by
/// the host; provider-owned native styling may ignore these preferences.
struct LockScreenWidgetContext: Codable, Hashable, Sendable {
    enum Purpose: String, Codable, Sendable { case preview, lockScreen }

    struct ContentSize: Codable, Hashable, Sendable {
        let width: Double
        let height: Double
    }

    let variantID: String
    let purpose: Purpose
    let displayID: String?
    let contentSize: ContentSize
    let appearance: LockScreenWidgetAppearance

    init(variantID: String, purpose: Purpose, displayID: String?,
         contentSize: ContentSize, appearance: LockScreenWidgetAppearance) {
        self.variantID = variantID
        self.purpose = purpose
        self.displayID = displayID
        self.contentSize = contentSize
        self.appearance = appearance
    }

    private enum CodingKeys: String, CodingKey { case variantID, purpose, displayID, contentSize, appearance }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        variantID = try values.decode(String.self, forKey: .variantID)
        purpose = try values.decode(Purpose.self, forKey: .purpose)
        // Required even when explicitly null for an unassigned preview.
        displayID = try values.decode(String?.self, forKey: .displayID)
        contentSize = try values.decode(ContentSize.self, forKey: .contentSize)
        appearance = try values.decode(LockScreenWidgetAppearance.self, forKey: .appearance)
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(variantID, forKey: .variantID)
        try values.encode(purpose, forKey: .purpose)
        try values.encode(displayID, forKey: .displayID)
        try values.encode(contentSize, forKey: .contentSize)
        try values.encode(appearance, forKey: .appearance)
    }

    func validate(for variant: LockScreenWidgetVariant) throws {
        try variant.validate()
        guard variantID == variant.id, appearance.isValid,
              contentSize.width == variant.width, contentSize.height == variant.height,
              displayID.map({ UUID(uuidString: $0) != nil }) ?? (purpose == .preview) else {
            throw LockScreenWidgetValidationError.invalidValue
        }
    }
}
