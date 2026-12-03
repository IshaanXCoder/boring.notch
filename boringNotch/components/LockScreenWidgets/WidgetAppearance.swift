// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Harsh Vardhan Goswami (@theboringhumane).
// Attribution applies to the extension platform contributions.

import Foundation
import SwiftUI

/// Source SDK: compile this file into the provider, without importing the app.
/// Matches the factory context's appearance object; not a new ABI or preference format.
public struct WidgetAppearance: Codable, Hashable, Sendable {
    public enum Material: String, Codable, CaseIterable, Sendable {
        case liquidGlass, frostedGlass, blur, solid, clear
    }

    public struct Tint: Codable, Hashable, Sendable {
        public let red: Double
        public let green: Double
        public let blue: Double
        public let alpha: Double

        public init(red: Double, green: Double, blue: Double, alpha: Double) throws {
            guard [red, green, blue, alpha].allSatisfy({ $0.isFinite && (0...1).contains($0) }) else {
                throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Tint requires finite sRGB RGBA in 0...1"))
            }
            self.red = red
            self.green = green
            self.blue = blue
            self.alpha = alpha
        }

        private enum CodingKeys: String, CodingKey { case red, green, blue, alpha }

        public init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            try self.init(red: values.decode(Double.self, forKey: .red),
                          green: values.decode(Double.self, forKey: .green),
                          blue: values.decode(Double.self, forKey: .blue),
                          alpha: values.decode(Double.self, forKey: .alpha))
        }

        fileprivate var color: Color {
            Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha)
        }
    }

    public let material: Material
    public let tint: Tint

    public init(material: Material, tint: Tint) {
        self.material = material
        self.tint = tint
    }

    public var hasBackground: Bool { material != .clear }

    /// Derived background tint only; never apply this alpha to foreground content.
    public var effectiveTint: Tint? {
        guard hasBackground else { return nil }
        // All components are already validated; 0.95 is in range.
        return material == .solid
            ? try! Tint(red: tint.red, green: tint.green, blue: tint.blue, alpha: 0.95)
            : tint
    }

    public static var liquidGlassAvailable: Bool {
        if #available(macOS 26.0, *) { return true }
        return false
    }

    /// Pure availability resolution. The receiver retains the requested values.
    public func resolved(liquidGlassAvailable: Bool) -> Self {
        Self(material: material == .liquidGlass && !liquidGlassAvailable ? .blur : material, tint: tint)
    }
}

/// Opt-in background composition. Shape, layout, padding and foreground remain provider-owned.
public struct WidgetAppearanceView<Content: View, BackgroundShape: Shape>: View {
    private let appearance: WidgetAppearance
    private let shape: BackgroundShape
    private let content: Content

    public init(material: WidgetAppearance.Material, tint: WidgetAppearance.Tint,
                shape: BackgroundShape, @ViewBuilder content: () -> Content) {
        self.appearance = WidgetAppearance(material: material, tint: tint)
        self.shape = shape
        self.content = content()
    }

    public var body: some View {
        content.background {
            WidgetAppearanceBackground(appearance: appearance, shape: shape)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

public extension View {
    func widgetAppearance(material: WidgetAppearance.Material, tint: WidgetAppearance.Tint,
                          shape: some Shape) -> some View {
        WidgetAppearanceView(material: material, tint: tint, shape: shape) { self }
    }
}

private struct WidgetAppearanceBackground<S: Shape>: View {
    let appearance: WidgetAppearance
    let shape: S

    @ViewBuilder var body: some View {
        let effective = appearance.resolved(liquidGlassAvailable: WidgetAppearance.liquidGlassAvailable)
        switch effective.material {
        case .clear:
            EmptyView()
        case .solid:
            if let tint = effective.effectiveTint { shape.fill(tint.color) }
        case .liquidGlass:
            if #available(macOS 26.0, *) {
                shape.fill(.clear).glassEffect(.clear.tint(effective.tint.color), in: shape)
            }
        case .frostedGlass:
            shape.fill(.regularMaterial).overlay(shape.fill(effective.tint.color))
        case .blur:
            shape.fill(.thinMaterial).overlay(shape.fill(effective.tint.color))
        }
    }
}
