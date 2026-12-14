//
//  ShortcutsSettingsView.swift
//  boringNotch
//
//  Created by Richard Kunkli on 07/08/2024.
//

import Defaults
import KeyboardShortcuts
import SwiftUI

struct ShortcutsSettingsView: View {
    @Default(.notchShortcutNoTimeout) private var notchShortcutNoTimeout
    @Default(.tabSwitchingEnabled) private var tabSwitchingEnabled
    @Default(.tabSwitchingModifier) private var tabSwitchingModifier
    var body: some View {
        Form {
            Section {
                Toggle("Enable tab switching", isOn: $tabSwitchingEnabled)
                Picker("Modifier", selection: $tabSwitchingModifier) {
                    ForEach(TabSwitchingModifier.allCases) { modifier in
                        Text(modifier.title).tag(modifier)
                    }
                }
            } header: {
                Text("Tab switching")
            } footer: {
                Text("Modifier + 1–9, 0 selects tabs 1–10. Modifier + Shift + [ or ] switches to the previous or next tab, wrapping around. Active only while the notch tab workspace is visible.")
                    .foregroundStyle(.secondary)
                    .font(.caption)
            }
            Section {
                KeyboardShortcuts.Recorder("Toggle Notch Open:", name: .toggleNotchOpen)
                Toggle("Disable shortcut auto-close timer", isOn: $notchShortcutNoTimeout)
            } header: {
                Text("Notch")
            } footer: {
                Text("Skips the 3-second timer for the next shortcut opening. Hover exit, file drops, gestures, and other normal dismissal behavior still apply.")
                    .foregroundStyle(.secondary)
                    .font(.caption)
            }
            Section {
                KeyboardShortcuts.Recorder("Toggle Sneak Peek:", name: .toggleSneakPeek)
            } header: {
                Text("Media")
            } footer: {
                Text(
                    "Sneak Peek shows the media title and artist under the notch for a few seconds."
                )
                .multilineTextAlignment(.trailing)
                .foregroundStyle(.secondary)
                .font(.caption)
            }
        }
        .accentColor(.effectiveAccent)
        .navigationTitle("Shortcuts")
    }
}
