// SPDX-License-Identifier: GPL-3.0-only
import XCTest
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
