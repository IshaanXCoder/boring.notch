// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Harsh Vardhan Goswami (@theboringhumane).
// Attribution applies to the extension platform contributions.

import XCTest
#if canImport(Defaults)
import Defaults
#endif
#if SWIFT_PACKAGE
@testable import LockScreenWidgetModels
#else
@testable import boringNotch
#endif

final class LockScreenWidgetTests: XCTestCase {
    private let variant = LockScreenWidgetVariant(id: "compact", title: "Compact", width: 220.5, height: 100)

    private func publication(_ widgets: String) throws -> LockScreenWidgetSnapshot {
        try LockScreenWidgetSnapshot.decode(Data("{\"lockScreenWidgets\":\(widgets),\"future\":true}".utf8))
    }

    private func widget(_ id: String = "clock") -> String {
        """
        {"id":"\(id)","title":"Clock","variants":[
        {"id":"compact","title":"Compact","width":220.5,"height":100,"future":0}]}
        """
    }

    func testPublicationRequiredFieldsLimitsAndAtomicValidation() throws {
        XCTAssertEqual(try publication("[]").lockScreenWidgets, [])
        XCTAssertEqual(try publication("[\(widget())]").lockScreenWidgets.first?.variants.first, variant)
        XCTAssertNoThrow(try publication("[" + (0..<4).map { widget("clock\($0)") }.joined(separator: ",") + "]"))
        for json in ["{}", "null", "{\"lockScreenWidgets\":null}", "{\"lockScreenWidgets\":{}}"] {
            XCTAssertThrowsError(try LockScreenWidgetSnapshot.decode(Data(json.utf8)))
        }
        for widgets in ["[\(widget()),\(widget())]", "[" + (0..<5).map { widget("c\($0)") }.joined(separator: ",") + "]",
                        "[{\"id\":\"c\",\"title\":\"Clock\",\"variants\":[]}]",
                        "[{\"id\":\"c\",\"variants\":[]}]", "[\(widget()),{}]"] {
            XCTAssertThrowsError(try publication(widgets))
        }
        let valid = Data("{\"lockScreenWidgets\":[]}".utf8)
        XCTAssertNoThrow(try LockScreenWidgetSnapshot.decode(valid + Data(repeating: 32, count: 65_536 - valid.count)))
        XCTAssertThrowsError(try LockScreenWidgetSnapshot.decode(valid + Data(repeating: 32, count: 65_537 - valid.count)))
    }

    func testLocalIDsTitlesVariantUniquenessAndBounds() throws {
        for id in ["", ".clock", "clock/x", "é", "clock\n", String(repeating: "a", count: 101)] {
            XCTAssertThrowsError(try LockScreenWidgetVariant(id: id, title: "OK", width: 1, height: 1).validate())
        }
        for title in ["", " \n", String(repeating: "é", count: 33)] {
            XCTAssertThrowsError(try LockScreenWidgetVariant(id: "ok", title: title, width: 1, height: 1).validate())
        }
        XCTAssertNoThrow(try LockScreenWidgetVariant(id: String(repeating: "a", count: 100),
                                                    title: String(repeating: "é", count: 32), width: 480, height: 280).validate())
        for size in [(0.0, 1.0), (-1, 1), (480.1, 1), (1, 280.1), (.infinity, 1), (1, .nan)] {
            XCTAssertThrowsError(try LockScreenWidgetVariant(id: "ok", title: "OK", width: size.0, height: size.1).validate())
        }
        for variants in [[variant, variant], Array(repeating: variant, count: 5)] {
            XCTAssertThrowsError(try LockScreenWidgetDescriptor(id: "ok", title: "OK", variants: variants).validate())
        }
        XCTAssertNoThrow(try LockScreenWidgetDescriptor(id: "ok", title: "OK", variants: [variant]).validate())
    }

    func testFiveMaterialsAndBackgroundOnlyEffectiveTint() throws {
        XCTAssertEqual(LockScreenWidgetMaterial.allCases.map(\.rawValue),
                       ["liquidGlass", "frostedGlass", "blur", "solid", "clear"])
        let tint = LockScreenWidgetTint(red: 0.2, green: 0.4, blue: 0.8, alpha: 0.1)
        for material in LockScreenWidgetMaterial.allCases {
            let appearance = LockScreenWidgetAppearance(material: material, tint: tint)
            XCTAssertTrue(appearance.isValid)
            XCTAssertEqual(appearance.tint.alpha, 0.1) // Requested alpha is never rewritten.
            XCTAssertEqual(appearance.hasBackground, material != .clear)
            XCTAssertEqual(appearance.effectiveTint?.alpha, material == .clear ? nil : (material == .solid ? 0.95 : 0.1))
            XCTAssertEqual(try JSONDecoder().decode(LockScreenWidgetAppearance.self,
                                                    from: JSONEncoder().encode(appearance)), appearance)
        }
        for component in [-0.1, 1.1, Double.infinity, -.infinity, .nan] {
            for tint in [LockScreenWidgetTint(red: component, green: 0, blue: 0, alpha: 0),
                         LockScreenWidgetTint(red: 0, green: component, blue: 0, alpha: 0),
                         LockScreenWidgetTint(red: 0, green: 0, blue: component, alpha: 0),
                         LockScreenWidgetTint(red: 0, green: 0, blue: 0, alpha: component)] {
                XCTAssertFalse(tint.isValid)
            }
        }
        XCTAssertTrue(LockScreenWidgetTint(red: 0, green: 1, blue: 0, alpha: 1).isValid)
    }

    func testContextRequiredNullDisplayAndMatchingVariant() throws {
        let context = LockScreenWidgetContext(variantID: "compact", purpose: .preview, displayID: nil,
                                             contentSize: .init(width: 220.5, height: 100), appearance: .default)
        XCTAssertNoThrow(try context.validate(for: variant))
        let data = try JSONEncoder().encode(context)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertTrue(object["displayID"] is NSNull)
        XCTAssertEqual(try JSONDecoder().decode(LockScreenWidgetContext.self, from: data), context)
        for key in ["variantID", "purpose", "displayID", "contentSize", "appearance"] {
            var incomplete = object
            incomplete.removeValue(forKey: key)
            XCTAssertThrowsError(try JSONDecoder().decode(LockScreenWidgetContext.self,
                                                          from: JSONSerialization.data(withJSONObject: incomplete)))
        }
        object["purpose"] = "lockScreen"
        var decoded = try JSONDecoder().decode(LockScreenWidgetContext.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertThrowsError(try decoded.validate(for: variant))
        object["displayID"] = "A9CF0F92-60D1-46B1-89AD-3AFC57B96F6B"
        decoded = try JSONDecoder().decode(LockScreenWidgetContext.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNoThrow(try decoded.validate(for: variant))
        XCTAssertThrowsError(try decoded.validate(for: .init(id: "other", title: "Other", width: 220.5, height: 100)))
        XCTAssertThrowsError(try decoded.validate(for: .init(id: "compact", title: "Compact", width: 220, height: 100)))
    }

    func testContextAssignedDisplayRequiresUUIDForBothPurposes() throws {
        for purpose in [LockScreenWidgetContext.Purpose.preview, .lockScreen] {
            for displayID in ["", " \n", "display-uuid", "A9CF0F92-60D1-46B1-89AD-3AFC57B96F6Z"] {
                let context = LockScreenWidgetContext(variantID: "compact", purpose: purpose, displayID: displayID,
                                                     contentSize: .init(width: 220.5, height: 100), appearance: .default)
                XCTAssertThrowsError(try context.validate(for: variant))
            }
            let context = LockScreenWidgetContext(variantID: "compact", purpose: purpose,
                                                 displayID: "A9CF0F92-60D1-46B1-89AD-3AFC57B96F6B",
                                                 contentSize: .init(width: 220.5, height: 100), appearance: .default)
            XCTAssertNoThrow(try context.validate(for: variant))
        }
    }

    func testEmptyDefaultsAndPersistedIntentRoundTripWithoutCatalogue() throws {
        var config = try LockScreenWidgetConfiguration.decodeStored(nil)
        XCTAssertFalse(config.enabled)
        XCTAssertTrue(config.placements.isEmpty)
        XCTAssertEqual(config.requestedAppearance, .default)
        config.enabled = true
        config.requestedAppearance.material = .solid
        config.requestedAppearance.tint = .init(red: 1, green: 1, blue: 1, alpha: 0.2)
        config.placements = [.init(providerID: "missing.provider", widgetID: "missing-widget", variantID: "missing-variant",
                                   center: .init(x: 0, y: 1))]
        let bytes = try config.encodedForStorage()
        XCTAssertEqual(try LockScreenWidgetConfiguration.decodeStored(bytes), config)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["version", "enabled", "requestedAppearance", "placements"])
        XCTAssertEqual(config.requestedAppearance.tint.alpha, 0.2)
        XCTAssertEqual(config.requestedAppearance.effectiveTint?.alpha, 0.95)
    }

    func testNormalizedCentersAndProviderWidgetTupleUniqueness() throws {
        let placement = LockScreenWidgetPlacement(providerID: "provider", widgetID: "clock", variantID: "compact",
                                                  center: .init(x: 0.5, y: 0.5))
        var config = LockScreenWidgetConfiguration()
        config.placements = [placement, placement]
        XCTAssertThrowsError(try config.encodedForStorage())
        config.placements[1].variantID = "expanded"
        XCTAssertThrowsError(try config.encodedForStorage())
        config.placements = [placement, .init(providerID: "other", widgetID: "clock", variantID: "compact", center: .init(x: 1, y: 0))]
        XCTAssertNoThrow(try config.encodedForStorage())
        for value in [-0.001, 1.001, Double.infinity, .nan] {
            XCTAssertFalse(LockScreenWidgetCenter(x: value, y: 0.5).isValid)
            XCTAssertFalse(LockScreenWidgetCenter(x: 0.5, y: value).isValid)
        }
    }

    #if canImport(Defaults)
    func testDefaultsStoreExplicitSavesAndNonDestructiveReads() throws {
        let suiteName = "LockScreenWidgetDefaultsTests.\(UUID().uuidString)"
        let suite = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { suite.removePersistentDomain(forName: suiteName) }
        let key = Defaults.Key<Data?>("lockScreenWidgetConfiguration", default: nil, suite: suite)
        XCTAssertEqual(try LockScreenWidgetConfigurationStore.load(key: key), LockScreenWidgetConfiguration())
        XCTAssertNil(suite.object(forKey: key.name))
        var config = LockScreenWidgetConfiguration()
        config.enabled = true
        try LockScreenWidgetConfigurationStore.save(config, key: key)
        XCTAssertEqual(try LockScreenWidgetConfigurationStore.load(key: key), config)
        var future = config
        future.version = 2
        for bytes in [Data("broken".utf8), try JSONEncoder().encode(future)] {
            Defaults[key] = bytes
            XCTAssertThrowsError(try LockScreenWidgetConfigurationStore.load(key: key))
            XCTAssertEqual(Defaults[key], bytes)
            XCTAssertThrowsError(try LockScreenWidgetConfigurationStore.save(future, key: key))
            XCTAssertEqual(Defaults[key], bytes)
        }
    }

    func testDefaultsStoreRejectsRawNonDataStorageWithoutChangingIt() throws {
        let suiteName = "LockScreenWidgetDefaultsTests.\(UUID().uuidString)"
        let suite = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { suite.removePersistentDomain(forName: suiteName) }
        let key = Defaults.Key<Data?>("lockScreenWidgetConfiguration", default: nil, suite: suite)
        for raw in ["broken" as NSObject, ["version": 1] as NSDictionary] {
            suite.set(raw, forKey: key.name)
            XCTAssertThrowsError(try LockScreenWidgetConfigurationStore.load(key: key))
            XCTAssertEqual(suite.object(forKey: key.name) as? NSObject, raw)
        }
    }
    #endif

    func testCorruptAndFutureStorageRejectWithoutRepair() throws {
        let suiteName = "LockScreenWidgetTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let key = "lockScreenWidgetConfiguration"
        var future = LockScreenWidgetConfiguration()
        future.version = 2
        let futureBytes = try JSONEncoder().encode(future)
        for bytes in [Data("broken".utf8), Data("{}".utf8), futureBytes] {
            defaults.set(bytes, forKey: key)
            XCTAssertThrowsError(try LockScreenWidgetConfiguration.decodeStored(defaults.data(forKey: key)))
            XCTAssertEqual(defaults.data(forKey: key), bytes)
        }
        XCTAssertThrowsError(try future.encodedForStorage())
        let bytes = try LockScreenWidgetConfiguration().encodedForStorage()
        defaults.set(bytes, forKey: key)
        XCTAssertEqual(try LockScreenWidgetConfiguration.decodeStored(defaults.data(forKey: key)), LockScreenWidgetConfiguration())
    }
}
