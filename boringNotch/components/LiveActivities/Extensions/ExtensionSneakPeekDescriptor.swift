// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Harsh Vardhan Goswami (@theboringhumane).
// Attribution applies to the extension platform contributions.

import Foundation

/// Wire validation only. Publication ordering/consumption belongs to the lower store.
struct ExtensionSneakPeekSnapshot: Decodable, Equatable {
    let sequence: UInt64
    let sneakPeek: ExtensionSneakPeekDescriptor?

    init(sequence: UInt64, sneakPeek: ExtensionSneakPeekDescriptor?) {
        self.sequence = sequence
        self.sneakPeek = sneakPeek
    }

    private enum CodingKeys: String, CodingKey { case sequence, sneakPeek }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        sequence = try values.decode(UInt64.self, forKey: .sequence)
        // Explicit null is withdrawal; an omitted contribution is malformed.
        sneakPeek = try values.decode(ExtensionSneakPeekDescriptor?.self, forKey: .sneakPeek)
    }

    func validate() throws {
        guard sequence <= 9_007_199_254_740_991, sequence != 0 || sneakPeek == nil else {
            throw ExtensionError.invalidPackage
        }
        try sneakPeek?.validate()
    }
}

struct ExtensionSneakPeekDescriptor: Decodable, Equatable {
    let id: String
    var displays: [String]? = nil

    func validate() throws {
        guard id.utf8.count <= 100,
              id.range(of: #"\A[A-Za-z0-9][A-Za-z0-9._-]*\z"#, options: .regularExpression) != nil,
              displays.map({ $0.count <= 32 && $0.allSatisfy { !$0.isEmpty && $0.utf8.count <= 128 } }) ?? true
        else { throw ExtensionError.invalidPackage }
    }
}

/// Actual native content bounds, not a preferred size or a notch resizing API.
struct ExtensionSneakPeekLayoutContext: Codable, Hashable, Sendable {
    struct ContentSize: Codable, Hashable, Sendable {
        let width: Double
        let height: Double
    }

    let displayID: String?
    let contentSize: ContentSize

    init(displayID: String?, contentSize: CGSize) {
        self.displayID = displayID
        self.contentSize = ContentSize(width: Double(contentSize.width), height: Double(contentSize.height))
    }

    var isValid: Bool {
        contentSize.width.isFinite && contentSize.height.isFinite
            && contentSize.width > 0 && contentSize.height > 0
            && (displayID.map { !$0.isEmpty && $0.utf8.count <= 128 } ?? true)
    }

    private enum CodingKeys: String, CodingKey { case displayID, contentSize }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(displayID, forKey: .displayID)
        try values.encode(contentSize, forKey: .contentSize)
    }
}
