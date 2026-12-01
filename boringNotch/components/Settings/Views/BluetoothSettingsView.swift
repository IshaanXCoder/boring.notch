import Defaults
import SwiftUI

struct BluetoothSettingsView: View {
    @ObservedObject private var manager = BluetoothNoticeManager.shared

    var body: some View {
        Form {
            Section {
                Defaults.Toggle(key: .bluetoothNotices) {
                    Text("Show Bluetooth connection notices")
                }
            } footer: {
                Text("Notices are limited to devices paired with this Mac. Enabling notices requests Bluetooth access; no device discovery or connections are performed.")
            }
            Section("Status") {
                Text(manager.status).foregroundStyle(.secondary)
            }
        }
        .accentColor(.effectiveAccent)
        .navigationTitle("Bluetooth")
    }
}
