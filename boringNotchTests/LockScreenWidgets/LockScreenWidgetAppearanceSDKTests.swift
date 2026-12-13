// SPDX-License-Identifier: GPL-3.0-only
import XCTest
import SwiftUI
@testable import boringNotch

final class LockScreenWidgetAppearanceSDKTests: XCTestCase {
    func testHostContextAndAdapterMatchSourceSDKJSON() throws {
        struct ProviderContext: Decodable { let appearance: WidgetAppearance }
        XCTAssertEqual(WidgetAppearance.Material.allCases.map(\.rawValue),
                       LockScreenWidgetMaterial.allCases.map(\.rawValue))
        for material in LockScreenWidgetMaterial.allCases {
            let host = LockScreenWidgetAppearance(material: material,
                tint: .init(red: 0.2, green: 0.4, blue: 0.8, alpha: 0.3))
            let context = LockScreenWidgetContext(variantID: "small", purpose: .preview, displayID: nil,
                contentSize: .init(width: 100, height: 50), appearance: host)
            let decoded = try JSONDecoder().decode(ProviderContext.self, from: JSONEncoder().encode(context))
            XCTAssertEqual(decoded.appearance, try host.swiftUIAppearance())
            let roundTrip = try JSONDecoder().decode(LockScreenWidgetAppearance.self,
                from: JSONEncoder().encode(decoded.appearance))
            XCTAssertEqual(roundTrip, host)
        }
    }

    func testLiquidGlassVariantRangeDefaultAndClamping() {
        XCTAssertEqual(LiquidGlassVariant.defaultVariant, .v11)
        XCTAssertEqual(LiquidGlassVariant.supportedRange, 0...19)
        XCTAssertEqual(LiquidGlassVariant.allCases.map(\.rawValue), Array(0...19))
        XCTAssertEqual(LiquidGlassVariant.clamped(Int.min), .v0)
        XCTAssertEqual(LiquidGlassVariant.clamped(Int.max), .v19)
        for variant in LiquidGlassVariant.allCases {
            XCTAssertEqual(LiquidGlassVariant.clamped(variant.rawValue), variant)
        }
    }

    func testNamedGlassStylesMapToRendererVariantsWithoutNewWireMaterials() {
        XCTAssertEqual(LiquidGlassStyle.allCases.map(\.variant), [.v5, .v11, .v19])
        XCTAssertEqual(LiquidGlassStyle.tinted.variant, .v5)
        XCTAssertEqual(LiquidGlassStyle.liquid.variant, .v11)
        XCTAssertEqual(LiquidGlassStyle.soft.variant, .v19)
        let wireMaterials = ["liquidGlass", "frostedGlass", "blur", "solid", "clear"]
        XCTAssertEqual(WidgetAppearance.Material.allCases.map(\.rawValue), wireMaterials)
        XCTAssertEqual(LockScreenWidgetMaterial.allCases.map(\.rawValue), wireMaterials)
        XCTAssertEqual(LiquidGlassVariant.defaultVariant, .v11)
    }

    @MainActor
    func testOldAndDynamicRendererAPIsDoNotChangeAppearanceWireShape() throws {
        let tint = try WidgetAppearance.Tint(red: 0.2, green: 0.4, blue: 0.8, alpha: 0.3)
        let appearance = WidgetAppearance(material: .liquidGlass, tint: tint)
        // Compile the old trailing-closure constructor and modifier unchanged.
        _ = WidgetAppearanceView(material: appearance.material, tint: tint,
            shape: Capsule()) { Text("Old API") }
        _ = Text("Old modifier").widgetAppearance(material: appearance.material, tint: tint, shape: Capsule())
        // Renderer-only variant/radius arguments are optional; no context fields.
        _ = WidgetAppearanceView(material: appearance.material, tint: tint,
            shape: Capsule(), liquidGlassVariant: .v19,
            liquidGlassCornerRadius: .infinity) { Text("Dynamic API") }
        _ = Text("Dynamic modifier").widgetAppearance(material: appearance.material, tint: tint,
            shape: Capsule(), liquidGlassVariant: .v0, liquidGlassCornerRadius: .infinity)
        // Named styles use the same APIs and renderer, without additional overloads.
        _ = WidgetAppearanceView(material: appearance.material, tint: tint,
            shape: Capsule(), liquidGlassVariant: LiquidGlassStyle.liquid.variant) { Text("Named API") }
        _ = Text("Named modifier").widgetAppearance(material: appearance.material, tint: tint,
            shape: Capsule(), liquidGlassVariant: LiquidGlassStyle.tinted.variant)
        let data = try JSONEncoder().encode(appearance)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["material", "tint"])
        let tintObject = try XCTUnwrap(object["tint"] as? [String: Any])
        XCTAssertEqual(Set(tintObject.keys), ["red", "green", "blue", "alpha"])
        XCTAssertEqual(try JSONDecoder().decode(WidgetAppearance.self, from: data), appearance)
    }

    func testNamedAppearanceWireValidationAndCompatibility() throws {
        let legacy = #"{"material":"liquidGlass","tint":{"red":0,"green":1,"blue":0.5,"alpha":0.2}}"#
        for suffix in ["", ",\"liquidGlassVariant\":null", ",\"liquidGlassVariant\":5",
                       ",\"liquidGlassVariant\":11", ",\"liquidGlassVariant\":19"] {
            let data = Data((String(legacy.dropLast()) + suffix + "}").utf8)
            let host = try JSONDecoder().decode(LockScreenWidgetAppearance.self, from: data)
            let sdk = try JSONDecoder().decode(WidgetAppearance.self, from: data)
            XCTAssertEqual(try host.swiftUIAppearance(), sdk)
            XCTAssertEqual(sdk.effectiveLiquidGlassVariant.rawValue, host.liquidGlassVariant ?? 11)
            XCTAssertEqual(try JSONDecoder().decode(LockScreenWidgetAppearance.self,
                from: JSONEncoder().encode(host)), host)
            XCTAssertEqual(try JSONDecoder().decode(WidgetAppearance.self,
                from: JSONEncoder().encode(sdk)), sdk)
            let hostWire = try JSONSerialization.jsonObject(with: JSONEncoder().encode(host)) as! NSDictionary
            let sdkWire = try JSONSerialization.jsonObject(with: JSONEncoder().encode(sdk)) as! NSDictionary
            XCTAssertEqual(hostWire, sdkWire)
            if host.liquidGlassVariant == nil { XCTAssertNil(hostWire["liquidGlassVariant"]) }
            XCTAssertEqual(sdk.resolved(liquidGlassAvailable: false).liquidGlassVariant, sdk.liquidGlassVariant)
            XCTAssertEqual(LockScreenWidgetMaterialCapabilities(liquidGlass: false, frostedGlass: false)
                .resolve(host).liquidGlassVariant, host.liquidGlassVariant)
        }
        for invalid in ["0", "4", "12", "20", "-1", "5.5", "\"5\"", "true", "[]", "{}"] {
            let data = Data((String(legacy.dropLast()) + ",\"liquidGlassVariant\":" + invalid + "}").utf8)
            XCTAssertThrowsError(try JSONDecoder().decode(LockScreenWidgetAppearance.self, from: data), invalid)
            XCTAssertThrowsError(try JSONDecoder().decode(WidgetAppearance.self, from: data), invalid)
        }
        let tint = try WidgetAppearance.Tint(red: 0, green: 1, blue: 0.5, alpha: 0.2)
        XCTAssertEqual(WidgetAppearance(material: .liquidGlass, tint: tint).effectiveLiquidGlassVariant, .v11)
        for invalid in [0, 12, 20] {
            XCTAssertThrowsError(try WidgetAppearance(material: .clear, tint: tint, liquidGlassVariant: invalid))
            let host = LockScreenWidgetAppearance(material: .clear, tint: .init(red: 0, green: 1, blue: 0.5, alpha: 0.2),
                                                  liquidGlassVariant: invalid)
            XCTAssertFalse(host.isValid)
            XCTAssertThrowsError(try host.swiftUIAppearance())
        }
    }

    func testTintValidationInInitializerAndDecoder() throws {
        for invalid in [-0.01, 1.01, Double.infinity, -.infinity, .nan] {
            for component in 0..<4 {
                var values = [0.0, 1.0, 0.5, 0.3]
                values[component] = invalid
                XCTAssertThrowsError(try WidgetAppearance.Tint(red: values[0], green: values[1],
                    blue: values[2], alpha: values[3]))
            }
        }
        for tint in ["{}", "{\"red\":-0.1,\"green\":0,\"blue\":1,\"alpha\":1}",
                     "{\"red\":0,\"green\":0,\"blue\":1,\"alpha\":1.1}"] {
            XCTAssertThrowsError(try JSONDecoder().decode(WidgetAppearance.Tint.self, from: Data(tint.utf8)))
        }
        XCTAssertThrowsError(try JSONDecoder().decode(WidgetAppearance.self,
            from: Data(#"{"material":"glass","tint":{"red":0,"green":0,"blue":0,"alpha":0}}"#.utf8)))
        let invalidHost = LockScreenWidgetAppearance(material: .solid,
            tint: .init(red: .nan, green: 0, blue: 0, alpha: 0))
        XCTAssertThrowsError(try invalidHost.swiftUIAppearance())
    }

    func testEffectiveBackgroundAndFallbackPreserveRequestedValues() throws {
        let tint = try WidgetAppearance.Tint(red: 0, green: 1, blue: 0.5, alpha: 0.2)
        for material in WidgetAppearance.Material.allCases {
            let requested = WidgetAppearance(material: material, tint: tint)
            let fallback = requested.resolved(liquidGlassAvailable: false)
            XCTAssertEqual(fallback.material, material == .liquidGlass ? .blur : material)
            XCTAssertEqual(fallback.tint, tint)
            XCTAssertEqual(requested.material, material)
            XCTAssertEqual(requested.resolved(liquidGlassAvailable: true), requested)
            XCTAssertEqual(requested.hasBackground, material != .clear)
            XCTAssertEqual(requested.effectiveTint?.alpha, material == .clear ? nil : material == .solid ? 0.95 : 0.2)
            if material != .clear {
                XCTAssertEqual(requested.effectiveTint?.red, tint.red)
                XCTAssertEqual(requested.effectiveTint?.green, tint.green)
                XCTAssertEqual(requested.effectiveTint?.blue, tint.blue)
            }
        }
    }
}
