// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Harsh Vardhan Goswami (@theboringhumane).
// Attribution applies to the extension platform contributions.

import Foundation

/// Settings-only geometry shared by the dot background and widget-center quantization.
struct LockScreenWidgetGrid {
    // At an ~800pt preview of a 1440pt display, dots are ~27pt apart.
    static let spacing: Double = 48
    let transform: LockScreenWidgetCanvasTransform

    func snap(_ raw: LockScreenWidgetCenter) -> LockScreenWidgetCenter {
        let frame = transform.displayFrame
        return .init(x: 0.5 + ((raw.x - 0.5) * frame.width / Self.spacing).rounded() * Self.spacing / frame.width,
                     y: 0.5 + ((raw.y - 0.5) * frame.height / Self.spacing).rounded() * Self.spacing / frame.height)
    }

    func centers() -> [LockScreenWidgetCenter] {
        let frame = transform.displayFrame
        let columns = Int(floor(frame.width / 2 / Self.spacing))
        let rows = Int(floor(frame.height / 2 / Self.spacing))
        return (-columns...columns).flatMap { x in
            (-rows...rows).map { y in
                LockScreenWidgetCenter(x: 0.5 + Double(x) * Self.spacing / frame.width,
                                       y: 0.5 + Double(y) * Self.spacing / frame.height)
            }
        }
    }

    func canvasPoints() -> [CGPoint] {
        let frame = transform.displayFrame
        return centers().map {
            transform.canvasPoint(fromGlobal: CGPoint(x: frame.minX + $0.x * frame.width,
                                                       y: frame.minY + $0.y * frame.height))
        }
    }
}

/// One lazy geometry-only entry per arrangement editor; never caches eligibility.
final class LockScreenWidgetPickerPositions {
    final class Positions {
        let frame: CGRect
        let centers: [LockScreenWidgetCenter]

        init(grid: LockScreenWidgetGrid) {
            frame = grid.transform.displayFrame
            let width = frame.width, height = frame.height
            // Recover integer grid offsets before comparing squared display-point distance,
            // avoiding floating-point asymmetry between equidistant normalized centers.
            func distance(_ center: LockScreenWidgetCenter) -> Double {
                let dx = ((center.x - 0.5) * width / LockScreenWidgetGrid.spacing).rounded()
                let dy = ((center.y - 0.5) * height / LockScreenWidgetGrid.spacing).rounded()
                return (dx * dx + dy * dy) * LockScreenWidgetGrid.spacing * LockScreenWidgetGrid.spacing
            }
            // Equal distance: lower X first, then lower Y (bottom-left/Y-up).
            centers = grid.centers().filter { $0 != .init(x: 0.5, y: 0.5) }.sorted {
                let a = distance($0), b = distance($1)
                if a != b { return a < b }
                if $0.x != $1.x { return $0.x < $1.x }
                return $0.y < $1.y
            }
        }
    }

    private var cached: Positions?

    func positions(for frame: CGRect) -> Positions? {
        if let cached, cached.frame == frame { return cached }
        guard let transform = LockScreenWidgetCanvasTransform(displayFrame: frame, canvasOrigin: .zero, scale: 1) else {
            cached = nil
            return nil
        }
        let positions = Positions(grid: LockScreenWidgetGrid(transform: transform))
        cached = positions
        return positions
    }
}

/// Settings interaction only. Never clamp or substitute invalid grid candidates.
enum LockScreenWidgetSnapping {
    @MainActor
    static func center(editor: LockScreenWidgetEditor, token: UUID, canvasPointer: CGPoint,
                       transform: LockScreenWidgetCanvasTransform, trash: Bool) -> LockScreenWidgetCenter? {
        guard let raw = editor.center(token: token, canvasPointer: canvasPointer, transform: transform) else { return nil }
        guard !trash else { return raw }
        guard let display = editor.selectedDisplay, display.isValid,
              display.frame == transform.displayFrame else { return nil }
        return LockScreenWidgetGrid(transform: transform).snap(raw)
    }
}

/// Value state owned by the Settings view, not the ephemeral drop delegate.
/// Nil input resets the baseline (exit, invalid, trash, cancellation or drop).
struct LockScreenWidgetGridFeedback {
    private var token: UUID?
    private var center: LockScreenWidgetCenter?
    private var lastFeedback: TimeInterval?

    mutating func update(token: UUID?, center: LockScreenWidgetCenter?, time: TimeInterval) -> Bool {
        guard let token, let center else {
            self = Self()
            return false
        }
        guard self.token == token else {
            self.token = token
            self.center = center
            lastFeedback = nil
            return false
        }
        guard self.center != center else { return false }
        self.center = center
        guard lastFeedback.map({ time - $0 >= 0.08 }) ?? true else { return false }
        lastFeedback = time
        return true
    }
}
