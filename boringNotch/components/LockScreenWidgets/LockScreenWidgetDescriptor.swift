// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Harsh Vardhan Goswami (@theboringhumane).
// Attribution applies to the extension platform contributions.

import Foundation

enum LockScreenWidgetValidationError: Error {
    case invalidValue
    case unsupportedVersion
}

struct LockScreenWidgetIdentity: Codable, Hashable, Sendable {
    let providerID: String
    let widgetID: String

    var isValid: Bool {
        !providerID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && LockScreenWidgetDescriptor.isValidLocalID(widgetID)
    }
}

struct LockScreenWidgetVariant: Codable, Equatable, Sendable {
    let id: String
    let title: String
    let width: Double
    let height: Double

    func validate() throws {
        guard LockScreenWidgetDescriptor.isValidLocalID(id),
              LockScreenWidgetDescriptor.isValidTitle(title),
              width.isFinite, width > 0, width <= 480,
              height.isFinite, height > 0, height <= 280 else {
            throw LockScreenWidgetValidationError.invalidValue
        }
    }
}

/// Shared metadata only; no provider implementation or accepted catalogue state.
struct LockScreenWidgetDescriptor: Codable, Equatable, Sendable {
    let id: String
    let title: String
    let variants: [LockScreenWidgetVariant]

    func validate() throws {
        guard Self.isValidLocalID(id), Self.isValidTitle(title),
              (1...4).contains(variants.count),
              Set(variants.map(\.id)).count == variants.count else {
            throw LockScreenWidgetValidationError.invalidValue
        }
        try variants.forEach { try $0.validate() }
    }

    static func isValidLocalID(_ value: String) -> Bool {
        value.utf8.count <= 100
            && value.range(of: #"\A[A-Za-z0-9][A-Za-z0-9._-]*\z"#, options: .regularExpression) != nil
    }

    static func isValidTitle(_ value: String) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && value.utf8.count <= 64
    }
}

struct LockScreenWidgetSnapshot: Decodable, Equatable, Sendable {
    let lockScreenWidgets: [LockScreenWidgetDescriptor]

    func validate() throws {
        guard lockScreenWidgets.count <= 4,
              Set(lockScreenWidgets.map(\.id)).count == lockScreenWidgets.count else {
            throw LockScreenWidgetValidationError.invalidValue
        }
        try lockScreenWidgets.forEach { try $0.validate() }
    }

    /// Callers must withdraw offerings on any rejection; this has no runtime state.
    static func decode(_ data: Data) throws -> Self {
        guard data.count <= 65_536 else { throw LockScreenWidgetValidationError.invalidValue }
        let snapshot = try JSONDecoder().decode(Self.self, from: data)
        try snapshot.validate()
        return snapshot
    }
}
