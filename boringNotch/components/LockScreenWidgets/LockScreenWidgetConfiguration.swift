// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Harsh Vardhan Goswami (@theboringhumane).
// Attribution applies to the extension platform contributions.

import Foundation
#if canImport(Defaults)
import Defaults
#endif

/// Normalized widget center in the host arrangement, with a bottom-left origin.
/// This stores user intent, not a frame or a geometry/overlap decision.
struct LockScreenWidgetCenter: Codable, Equatable, Sendable {
    var x: Double
    var y: Double

    var isValid: Bool {
        [x, y].allSatisfy { $0.isFinite && (0...1).contains($0) }
    }
}

struct LockScreenWidgetPlacement: Codable, Equatable, Sendable {
    let providerID: String
    let widgetID: String
    var variantID: String
    var center: LockScreenWidgetCenter

    var identity: LockScreenWidgetIdentity {
        LockScreenWidgetIdentity(providerID: providerID, widgetID: widgetID)
    }

    var isValid: Bool {
        identity.isValid && LockScreenWidgetDescriptor.isValidLocalID(variantID) && center.isValid
    }
}

/// Only user intent is persisted. Provider catalogues, availability, resolved OS
/// materials and effective tint are derived elsewhere, never saved here.
struct LockScreenWidgetConfiguration: Codable, Equatable, Sendable {
    static let currentVersion = 1
    var version: Int = currentVersion
    var enabled = false
    var requestedAppearance = LockScreenWidgetAppearance.default
    var placements: [LockScreenWidgetPlacement] = []

    func validate() throws {
        guard version == Self.currentVersion else { throw LockScreenWidgetValidationError.unsupportedVersion }
        // A selected variant belongs to the provider/widget placement: changing
        // it does not permit a second placement of the same widget.
        guard requestedAppearance.isValid, placements.allSatisfy(\.isValid),
              Set(placements.map(\.identity)).count == placements.count else {
            throw LockScreenWidgetValidationError.invalidValue
        }
    }

    /// Missing storage means defaults; corrupt/future data is an error, not a
    /// migration or a reason to overwrite storage with an empty arrangement.
    static func decodeStored(_ data: Data?) throws -> Self {
        guard let data else { return Self() }
        let value = try JSONDecoder().decode(Self.self, from: data)
        try value.validate()
        return value
    }

    func encodedForStorage() throws -> Data {
        try validate()
        return try JSONEncoder().encode(self)
    }
}

#if canImport(Defaults)
extension Defaults.Keys {
    static let lockScreenWidgetConfiguration = Key<Data?>("lockScreenWidgetConfiguration", default: nil)
}

/// Explicit saves only. Reading never writes, including on validation failure.
/// Kept separate from Codable so the focused package remains dependency-free.
enum LockScreenWidgetConfigurationStore {
    static func load(key: Defaults.Key<Data?> = .lockScreenWidgetConfiguration) throws -> LockScreenWidgetConfiguration {
        guard let stored = key.suite.object(forKey: key.name) else {
            return LockScreenWidgetConfiguration()
        }
        guard let data = stored as? Data else {
            throw LockScreenWidgetValidationError.invalidValue
        }
        return try LockScreenWidgetConfiguration.decodeStored(data)
    }

    static func save(_ configuration: LockScreenWidgetConfiguration,
                     key: Defaults.Key<Data?> = .lockScreenWidgetConfiguration) throws {
        Defaults[key] = try configuration.encodedForStorage()
    }
}
#endif
