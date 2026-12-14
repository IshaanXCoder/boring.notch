//
//  ShortcutConstants.swift
//  boringNotch
//
//  Created by Richard Kunkli on 16/08/2024.
//

import KeyboardShortcuts
import SwiftUI

extension KeyboardShortcuts.Name {
    // Stable, private bindings derived from the single Tab switching modifier.
    static let tabSwitching: [Self] = (1...10).map { Self("tabSwitchingSlot\($0)") }
        + [Self("tabSwitchingPrevious"), Self("tabSwitchingNext")]

    static let toggleSneakPeek = Self("toggleSneakPeek", initial: .init(.h, modifiers: [.command, .shift]))
    static let toggleNotchOpen = Self("toggleNotchOpen", initial: .init(.i, modifiers: [.command, .shift]))
}
