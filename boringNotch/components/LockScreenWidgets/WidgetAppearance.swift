// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Harsh Vardhan Goswami (@theboringhumane).
// Attribution applies to the extension platform contributions.

import Foundation
import SwiftUI
import AppKit
import ObjectiveC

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
    /// Optional named host request. Missing/null means 11; other renderer values are not wire presets.
    public let liquidGlassVariant: Int?

    public init(material: Material, tint: Tint) {
        self.material = material
        self.tint = tint
        self.liquidGlassVariant = nil
    }

    public init(material: Material, tint: Tint, liquidGlassVariant: Int?) throws {
        guard liquidGlassVariant.map({ [5, 11, 19].contains($0) }) ?? true else {
            throw DecodingError.dataCorrupted(.init(codingPath: [],
                debugDescription: "Named glass variant must be 5, 11 or 19"))
        }
        self.material = material
        self.tint = tint
        self.liquidGlassVariant = liquidGlassVariant
    }

    private enum CodingKeys: String, CodingKey { case material, tint, liquidGlassVariant }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(material: values.decode(Material.self, forKey: .material),
                      tint: values.decode(Tint.self, forKey: .tint),
                      liquidGlassVariant: values.decodeIfPresent(Int.self, forKey: .liquidGlassVariant))
    }

    public var effectiveLiquidGlassVariant: LiquidGlassVariant {
        // Construction and decoding validate the optional named request.
        LiquidGlassVariant(rawValue: liquidGlassVariant ?? 11)!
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
        // The receiver's named request is already validated; preserve it through fallback.
        try! Self(material: material == .liquidGlass && !liquidGlassAvailable ? .blur : material,
                  tint: tint, liquidGlassVariant: liquidGlassVariant)
    }
}

/// Opt-in background composition. Shape, layout, padding and foreground remain provider-owned.
public struct WidgetAppearanceView<Content: View, BackgroundShape: Shape>: View {
    private let appearance: WidgetAppearance
    private let shape: BackgroundShape
    private let content: Content
    private let liquidGlassVariant: LiquidGlassVariant
    private let liquidGlassCornerRadius: CGFloat

    /// Pass the decoded appearance's effectiveLiquidGlassVariant to honor the host request.
    /// Generic variants remain live renderer inputs independent of the named wire presets.
    /// Radius defaults to 12; use the shape's radius for rounded rectangles or
    /// `.infinity` for circles/capsules. Arbitrary shapes get an outer clip only.
    public init(material: WidgetAppearance.Material, tint: WidgetAppearance.Tint,
                shape: BackgroundShape,
                liquidGlassVariant: LiquidGlassVariant = .defaultVariant,
                liquidGlassCornerRadius: CGFloat = 12,
                @ViewBuilder content: () -> Content) {
        self.appearance = WidgetAppearance(material: material, tint: tint)
        self.shape = shape
        self.liquidGlassVariant = liquidGlassVariant
        self.liquidGlassCornerRadius = liquidGlassCornerRadius
        self.content = content()
    }

    public var body: some View {
        content.background {
            WidgetAppearanceBackground(appearance: appearance, shape: shape,
                variant: liquidGlassVariant, cornerRadius: liquidGlassCornerRadius)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

public extension View {
    func widgetAppearance(material: WidgetAppearance.Material, tint: WidgetAppearance.Tint,
                          shape: some Shape,
                          liquidGlassVariant: LiquidGlassVariant = .defaultVariant,
                          liquidGlassCornerRadius: CGFloat = 12) -> some View {
        WidgetAppearanceView(material: material, tint: tint, shape: shape,
            liquidGlassVariant: liquidGlassVariant,
            liquidGlassCornerRadius: liquidGlassCornerRadius) { self }
    }
}

private struct WidgetAppearanceBackground<S: Shape>: View {
    let appearance: WidgetAppearance
    let shape: S
    let variant: LiquidGlassVariant
    let cornerRadius: CGFloat

    @ViewBuilder var body: some View {
        let effective = appearance.resolved(liquidGlassAvailable: WidgetAppearance.liquidGlassAvailable)
        switch effective.material {
        case .clear:
            EmptyView()
        case .solid:
            if let tint = effective.effectiveTint { shape.fill(tint.color) }
        case .liquidGlass:
            if #available(macOS 26.0, *) {
                WidgetLiquidGlassBackground(tint: effective.tint.color,
                    variant: variant, cornerRadius: cornerRadius)
                    .clipShape(shape)
            }
        case .frostedGlass:
            shape.fill(.regularMaterial).overlay(shape.fill(effective.tint.color))
        case .blur:
            shape.fill(.thinMaterial).overlay(shape.fill(effective.tint.color))
        }
    }
}

/*
 * Bridge adapted from Atoll (DynamicIsland), LiquidGlassBackground.swift.
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * This program is free software: you can redistribute it and/or modify it
 * under the terms of the GNU General Public License as published by the Free
 * Software Foundation, either version 3 of the License, or (at your option)
 * any later version. Distributed WITHOUT ANY WARRANTY; without even the
 * implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.
 * See <https://www.gnu.org/licenses/> and the repository LICENSE.
 */

/// Atoll's exposed numeric range, NOT a documented Apple material contract.
/// Private selector/layer behavior may change or fail on future macOS releases.
/// This renderer argument deliberately does not conform to Codable.
public enum LiquidGlassVariant: Int, CaseIterable, Identifiable, Sendable {
    case v0 = 0, v1, v2, v3, v4, v5, v6, v7, v8, v9
    case v10 = 10, v11, v12, v13, v14, v15, v16, v17, v18, v19

    public var id: Int { rawValue }
    public static let supportedRange = 0...19
    public static var defaultVariant: Self { .v11 }

    public static func clamped(_ value: Int) -> Self {
        Self(rawValue: min(max(value, supportedRange.lowerBound), supportedRange.upperBound)) ?? .defaultVariant
    }
}

/// Named presets for the shared renderer; their raw variants are the optional host appearance choices.
/// These are app-chosen names for experimental variants, not Apple optical guarantees.
public enum LiquidGlassStyle: CaseIterable, Sendable {
    case tinted, liquid, soft

    public var variant: LiquidGlassVariant {
        switch self {
        case .tinted: .v5
        case .liquid: .v11
        case .soft: .v19
        }
    }
}

/// Background only: foreground never enters the native glass hierarchy.
/// Uses public typed radius/content properties, but private variant and backdrop
/// KVC/KVO remain unsupported. Missing class -> ordinary blur; missing setter ->
/// system-default glass. Selector checks cannot catch incompatible KVC/ABI changes.
struct WidgetLiquidGlassBackground: NSViewRepresentable {
    var tint: Color
    var variant: LiquidGlassVariant = .defaultVariant
    var cornerRadius: CGFloat = 12

    func makeNSView(context: Context) -> NSView {
        let container = WidgetLiquidGlassContainer(frame: .zero)
        let surface: NSView
        if #available(macOS 26.0, *),
           let glassType = NSClassFromString("NSGlassEffectView") as? NSGlassEffectView.Type {
            let glass = glassType.init(frame: .zero)
            glass.contentView = container.hosting
            container.glassView = glass
            surface = glass
        } else {
            let fallback = NSVisualEffectView(frame: .zero)
            fallback.material = .underWindowBackground
            container.pin(container.hosting, to: fallback)
            surface = fallback
        }
        container.pin(surface, to: container)
        updateNSView(container, context: context)
        return container
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let container = nsView as? WidgetLiquidGlassContainer else { return }
        container.hosting.rootView = AnyView(Color.white.opacity(0.04).overlay(tint))
        container.requestedRadius = cornerRadius
        if #available(macOS 26.0, *), let glass = container.glassView as? NSGlassEffectView {
            let selector = NSSelectorFromString("set_variant:")
            if let method = class_getInstanceMethod(object_getClass(glass), selector) {
                typealias Setter = @convention(c) (AnyObject, Selector, Int) -> Void
                let setter = unsafeBitCast(method_getImplementation(method), to: Setter.self)
                setter(glass, selector, variant.rawValue)
            }
        }
        container.needsLayout = true
        container.scheduleBackdropSetup()
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: ()) {
        (nsView as? WidgetLiquidGlassContainer)?.dismantle()
    }
}

private final class WidgetLiquidGlassContainer: NSView {
    weak var glassView: NSView?
    let hosting = NSHostingView(rootView: AnyView(Color.clear))
    var requestedRadius: CGFloat = 12
    private var setup: DispatchWorkItem?
    private var dismantled = false
    private var observedLayers: [CALayer] = []
    private let keys = ["windowServerAware", "scale"]

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var mouseDownCanMoveWindow: Bool { false }

    func pin(_ child: NSView, to parent: NSView) {
        child.translatesAutoresizingMaskIntoConstraints = false
        parent.addSubview(child)
        NSLayoutConstraint.activate([
            child.leadingAnchor.constraint(equalTo: parent.leadingAnchor),
            child.trailingAnchor.constraint(equalTo: parent.trailingAnchor),
            child.topAnchor.constraint(equalTo: parent.topAnchor),
            child.bottomAnchor.constraint(equalTo: parent.bottomAnchor)
        ])
    }

    override func layout() {
        super.layout()
        if #available(macOS 26.0, *), let glass = glassView as? NSGlassEffectView {
            let limit = max(0, min(bounds.width, bounds.height) / 2)
            glass.cornerRadius = requestedRadius.isNaN ? 12 : min(max(0, requestedRadius), limit)
        }
        scheduleBackdropSetup()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { stopBackdropSetup() } else { scheduleBackdropSetup() }
    }

    override func removeFromSuperview() {
        stopBackdropSetup()
        super.removeFromSuperview()
    }

    isolated deinit { stopBackdropSetup() }

    func dismantle() {
        dismantled = true
        stopBackdropSetup()
    }

    func stopBackdropSetup() {
        setup?.cancel()
        setup = nil
        removeObservers()
    }

    func scheduleBackdropSetup() {
        // No polling/retries while detached or waiting for a layer. Attachment,
        // layout and SwiftUI updates are the only retry triggers.
        guard !dismantled, window != nil, glassView != nil, setup == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.setup = nil
            self.configureBackdropLayers()
        }
        setup = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: work)
    }

    private func configureBackdropLayers() {
        guard !dismantled, window != nil, let root = glassView?.layer else { return }
        var layers: [CALayer] = []
        func collect(_ layer: CALayer) {
            if NSStringFromClass(type(of: layer)).contains("CABackdropLayer") { layers.append(layer) }
            layer.sublayers?.forEach(collect)
        }
        collect(root)
        removeObservers()
        for layer in layers {
            // These internal keys can raise Objective-C exceptions if Apple
            // changes the layer contract. Swift cannot recover with do/catch.
            if (layer.value(forKey: keys[0]) as? Bool) != true {
                layer.setValue(true, forKey: keys[0])
            }
            if (layer.value(forKey: keys[1]) as? NSNumber)?.doubleValue != 1 {
                layer.setValue(1.0, forKey: keys[1])
            }
        }
        observedLayers = layers
        for layer in observedLayers {
            for key in keys { layer.addObserver(self, forKeyPath: key, options: [.new], context: nil) }
        }
    }

    override func observeValue(forKeyPath keyPath: String?, of object: Any?,
                               change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        guard let keyPath, keys.contains(keyPath) else {
            super.observeValue(forKeyPath: keyPath, of: object, change: change, context: context)
            return
        }
        // Avoid reentrant writes/removing observers from inside a KVO callback.
        // System layer notifications are not assumed to arrive on the main thread.
        DispatchQueue.main.async { [weak self] in self?.scheduleBackdropSetup() }
    }

    private func removeObservers() {
        for layer in observedLayers {
            for key in keys { layer.removeObserver(self, forKeyPath: key) }
        }
        observedLayers.removeAll()
    }
}
