// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Harsh Vardhan Goswami (@theboringhumane).
// Attribution applies to the extension platform contributions.

import Foundation

/// Injectable display facts; frame is the full global AppKit frame, not visibleFrame.
struct LockScreenWidgetDisplay: Equatable {
    let displayUUID: String?
    let displayID: UInt32?
    let isBuiltIn: Bool
    let isMain: Bool
    let frame: CGRect

    var isValid: Bool {
        displayUUID.flatMap(UUID.init(uuidString:)) != nil
            && [frame.origin.x, frame.origin.y, frame.size.width, frame.size.height,
                frame.maxX, frame.maxY].allSatisfy(\.isFinite)
            && frame.size.width > 0 && frame.size.height > 0
    }
}

enum LockScreenWidgetDisplayResolver {
    /// Selection is independent of geometry validation: never silently switch away
    /// from a selected display because its snapshot is temporarily invalid.
    static func resolve(_ displays: [LockScreenWidgetDisplay],
                        mainDisplayID: UInt32) -> LockScreenWidgetDisplay? {
        displays.first(where: \.isBuiltIn)
            ?? displays.first(where: { $0.displayID == mainDisplayID })
            ?? displays.first(where: \.isMain)
            ?? displays.first
    }
}

#if !SWIFT_PACKAGE
import AppKit

/// AppKit boundary only. Editor and runtime consume the same resolver and facts.
@MainActor
enum LockScreenWidgetDisplayAdapter {
    static func selectedDisplay() -> LockScreenWidgetDisplay? {
        let main = NSScreen.main
        let displays = NSScreen.screens.map { screen in
            LockScreenWidgetDisplay(displayUUID: screen.displayUUID,
                                    displayID: screen.cgDisplayID,
                                    isBuiltIn: screen.cgDisplayID.map { CGDisplayIsBuiltin($0) != 0 } ?? false,
                                    isMain: screen === main, frame: screen.frame)
        }
        return LockScreenWidgetDisplayResolver.resolve(displays, mainDisplayID: CGMainDisplayID())
    }
}
#endif
