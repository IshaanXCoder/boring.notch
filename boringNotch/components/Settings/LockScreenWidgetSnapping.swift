// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Harsh Vardhan Goswami (@theboringhumane).
// Attribution applies to the extension platform contributions.

import Foundation

/// Settings interaction only. Candidates remain subject to the editor's normal validation.
enum LockScreenWidgetSnapping {
    @MainActor
    static func center(editor: LockScreenWidgetEditor, token: UUID, canvasPointer: CGPoint,
                       transform: LockScreenWidgetCanvasTransform, trash: Bool) -> LockScreenWidgetCenter? {
        guard let raw = editor.center(token: token, canvasPointer: canvasPointer, transform: transform) else { return nil }
        guard !trash, let display = editor.selectedDisplay, display.isValid,
              display.frame == transform.displayFrame,
              let result = editor.evaluate(token: token, center: raw),
              let presentation = result.presentation else { return raw }
        let others = editor.snapshot().eligible.filter { $0.identity != result.placement.identity }.map(\.globalFrame)
        return snap(raw: raw, frame: presentation.globalFrame, transform: transform,
                    permittedFrame: editor.policy.allowedFrame(on: display), otherFrames: others) {
            editor.evaluate(token: token, center: $0)?.eligible != nil
        }
    }

    /// The six-point capture radius is visual canvas distance, independent of display size/scale.
    /// Matching edges mean min-to-min and max-to-max (not adjacency, which requires spacing).
    static func snap(raw: LockScreenWidgetCenter, frame: CGRect,
                     transform: LockScreenWidgetCanvasTransform, permittedFrame: CGRect,
                     otherFrames: [CGRect], isValid: (LockScreenWidgetCenter) -> Bool) -> LockScreenWidgetCenter {
        let display = transform.displayFrame
        let threshold = 6 / transform.scale
        var xs = [display.midX, permittedFrame.minX + frame.width / 2, permittedFrame.maxX - frame.width / 2]
        var ys = [display.midY, permittedFrame.minY + frame.height / 2, permittedFrame.maxY - frame.height / 2]
        for other in otherFrames {
            xs += [other.minX + frame.width / 2, other.midX, other.maxX - frame.width / 2]
            ys += [other.minY + frame.height / 2, other.midY, other.maxY - frame.height / 2]
        }
        func nearest(_ targets: [CGFloat], to value: CGFloat) -> CGFloat {
            // Coordinate tie-break makes the result independent of placement enumeration order.
            targets.filter { $0.isFinite && abs($0 - value) <= threshold }.min {
                let a = abs($0 - value), b = abs($1 - value)
                return a == b ? $0 < $1 : a < b
            } ?? value
        }
        let x = nearest(xs, to: frame.midX)
        let y = nearest(ys, to: frame.midY)
        let snapped = LockScreenWidgetCenter(x: raw.x + (x - frame.midX) / display.width,
                                            y: raw.y + (y - frame.midY) / display.height)
        guard snapped != raw else { return raw }
        if isValid(snapped) { return snapped }
        // A combined snap may cross an exclusion or another widget. Try each changed axis,
        // nearest correction first (X wins ties), then leave the raw candidate untouched.
        let xOnly = LockScreenWidgetCenter(x: snapped.x, y: raw.y)
        let yOnly = LockScreenWidgetCenter(x: raw.x, y: snapped.y)
        let alternatives = abs(x - frame.midX) <= abs(y - frame.midY) ? [xOnly, yOnly] : [yOnly, xOnly]
        for candidate in alternatives where candidate != raw && candidate != snapped {
            if isValid(candidate) { return candidate }
        }
        return raw
    }
}
