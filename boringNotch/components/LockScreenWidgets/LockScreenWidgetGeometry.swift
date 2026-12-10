// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Harsh Vardhan Goswami (@theboringhumane).
// Attribution applies to the extension platform contributions.

import Foundation

/// Provisional predictions, NOT measurements of system UI or a safety guarantee.
/// One injected policy drives validation and editor guides; nothing is persisted.
struct LockScreenWidgetGeometryPolicy {
    let horizontalInset: Double
    let topInset: Double
    let bottomInset: Double
    /// Normalized rectangles in visual top-left, Y-down coordinates.
    let predictedClock: CGRect
    let predictedAuthentication: CGRect
    let gapFraction: Double

    static let provisional = Self(horizontalInset: 0.0245, topInset: 0.098, bottomInset: 0.077,
                                  predictedClock: CGRect(x: 0.325, y: 0.119, width: 0.35, height: 0.182),
                                  predictedAuthentication: CGRect(x: 0.36, y: 0.671, width: 0.28, height: 0.238),
                                  gapFraction: 0.015)

    func allowedFrame(on display: LockScreenWidgetDisplay) -> CGRect {
        let frame = display.frame
        return CGRect(x: frame.minX + frame.width * horizontalInset,
                      y: frame.minY + frame.height * bottomInset,
                      width: frame.width - 2 * (frame.width * horizontalInset),
                      height: frame.height - frame.height * topInset - frame.height * bottomInset)
    }

    func predictedExclusions(on display: LockScreenWidgetDisplay) -> [CGRect] {
        [predictedClock, predictedAuthentication].map { rect in
            CGRect(x: display.frame.minX + rect.minX * display.frame.width,
                   y: display.frame.maxY - rect.maxY * display.frame.height,
                   width: rect.width * display.frame.width, height: rect.height * display.frame.height)
        }
    }

    func gap(on display: LockScreenWidgetDisplay) -> Double {
        min(display.frame.width, display.frame.height) * gapFraction
    }
}

enum LockScreenWidgetGeometry {
    static func frame(center: LockScreenWidgetCenter, size: LockScreenWidgetContext.ContentSize,
                      on display: LockScreenWidgetDisplay) -> CGRect {
        CGRect(x: display.frame.minX + center.x * display.frame.width - size.width / 2,
               y: display.frame.minY + center.y * display.frame.height - size.height / 2,
               width: size.width, height: size.height)
    }

    /// Ignore only floating-point noise from normalized/global coordinate arithmetic.
    /// Scale by the endpoints, not the (potentially tiny) distance between them.
    private static func strictlyLess(_ a: Double, _ b: Double) -> Bool {
        let tolerance = 8 * Double.ulpOfOne * max(1, abs(a), abs(b))
        return a < b && b - a > tolerance
    }

    /// Strict interior intersection permits exact touching of reserved regions.
    static func overlaps(_ a: CGRect, _ b: CGRect) -> Bool {
        strictlyLess(a.minX, b.maxX) && strictlyLess(b.minX, a.maxX)
            && strictlyLess(a.minY, b.maxY) && strictlyLess(b.minY, a.maxY)
    }

    /// Axis-aligned half-gap expansion: no Euclidean/diagonal shortcut.
    static func conflicts(_ a: CGRect, _ b: CGRect, gap: Double) -> Bool {
        strictlyLess(b.minX, a.maxX + gap) && strictlyLess(a.minX, b.maxX + gap)
            && strictlyLess(b.minY, a.maxY + gap) && strictlyLess(a.minY, b.maxY + gap)
    }

    static func reasons(for frame: CGRect, on display: LockScreenWidgetDisplay,
                        policy: LockScreenWidgetGeometryPolicy) -> [LockScreenWidgetResolutionReason] {
        let allowed = policy.allowedFrame(on: display)
        var reasons: [LockScreenWidgetResolutionReason] = []
        if strictlyLess(frame.minX, allowed.minX) || strictlyLess(allowed.maxX, frame.maxX)
            || strictlyLess(frame.minY, allowed.minY) || strictlyLess(allowed.maxY, frame.maxY) {
            reasons.append(.outOfBounds)
        }
        for (index, exclusion) in policy.predictedExclusions(on: display).enumerated()
            where overlaps(frame, exclusion) {
            reasons.append(index == 0 ? .predictedClock : .predictedAuthentication)
        }
        return reasons
    }
}

/// Visual canvas uses top-left/Y-down; AppKit uses global bottom-left/Y-up.
/// Scale is explicit, uniform and positive. No clamping, rounding or resizing.
struct LockScreenWidgetCanvasTransform {
    let displayFrame: CGRect
    let canvasOrigin: CGPoint
    let scale: Double

    init?(displayFrame: CGRect, canvasOrigin: CGPoint, scale: Double) {
        guard [displayFrame.origin.x, displayFrame.origin.y, displayFrame.size.width, displayFrame.size.height,
               displayFrame.maxX, displayFrame.maxY, canvasOrigin.x, canvasOrigin.y, scale].allSatisfy(\.isFinite),
              displayFrame.size.width > 0, displayFrame.size.height > 0, scale > 0 else { return nil }
        self.displayFrame = displayFrame
        self.canvasOrigin = canvasOrigin
        self.scale = scale
    }

    func canvasPoint(fromGlobal point: CGPoint) -> CGPoint {
        CGPoint(x: canvasOrigin.x + (point.x - displayFrame.minX) * scale,
                y: canvasOrigin.y + (displayFrame.maxY - point.y) * scale)
    }

    func globalPoint(fromCanvas point: CGPoint) -> CGPoint {
        CGPoint(x: displayFrame.minX + (point.x - canvasOrigin.x) / scale,
                y: displayFrame.maxY - (point.y - canvasOrigin.y) / scale)
    }

    func canvasRect(fromGlobal rect: CGRect) -> CGRect {
        CGRect(origin: canvasPoint(fromGlobal: CGPoint(x: rect.minX, y: rect.maxY)),
               size: CGSize(width: rect.width * scale, height: rect.height * scale))
    }

    func globalRect(fromCanvas rect: CGRect) -> CGRect {
        CGRect(x: displayFrame.minX + (rect.minX - canvasOrigin.x) / scale,
               y: displayFrame.maxY - (rect.maxY - canvasOrigin.y) / scale,
               width: rect.width / scale, height: rect.height / scale)
    }
}
