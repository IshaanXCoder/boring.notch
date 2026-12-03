// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Harsh Vardhan Goswami (@theboringhumane).

import Foundation

/// Settings click-to-add uses the same authorization, geometry and persistence as a drop.
enum LockScreenWidgetPicker {
    @MainActor
    static func add(identity: LockScreenWidgetIdentity, variantID: String,
                    editor: LockScreenWidgetEditor) -> String? {
        guard let token = editor.beginDrag(identity: identity, variantID: variantID, moving: false) else {
            return editor.error ?? "Cannot add this widget. It may be unavailable or widgets may be disabled."
        }
        defer { editor.cancelDrag(token: token) }
        let center = LockScreenWidgetCenter(x: 0.5, y: 0.5)
        guard let result = editor.evaluate(token: token, center: center) else {
            return "Cannot add this widget. The provider or configuration changed. Please try again."
        }
        guard result.eligible != nil else {
            return "Cannot add at the display center: \(result.reasons.map(\.editorDescription).joined(separator: ", ")). Nothing was added or relocated."
        }
        guard editor.drop(token: token, center: center) else {
            return editor.error ?? "Cannot add this widget at the display center."
        }
        return nil
    }
}
