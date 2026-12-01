import Foundation

/// Cached public metadata only. Identity is local to this process, never persisted.
struct BluetoothDeviceSnapshot: Equatable {
    let id: String
    let name: String
    let symbol: String
    let paired: Bool
    let connected: Bool

    static func symbol(name: String, major: UInt32, minor: UInt32) -> String {
        let name = name.lowercased()
        if name.contains("airpods max") { return "airpods.max" }
        if name.contains("airpods pro") { return "airpods.pro" }
        if name.contains("airpods") { return "airpods" }
        if major == 4 {
            if [1, 2, 6].contains(minor) { return "headphones" }
            if [5, 7, 10].contains(minor) { return "hifispeaker.fill" }
        }
        if major == 5 {
            if minor & 0x10 != 0 { return "keyboard" }
            if minor & 0x20 != 0 { return "computermouse" }
        }
        return "antenna.radiowaves.left.and.right"
    }
}

struct BluetoothNotice: Equatable {
    let sequence: UInt64
    let name: String
    let symbol: String
    let connected: Bool
    let expiresAt: Date
    var status: String { connected ? "Connected" : "Disconnected" }
}

/// Baselines never emit. Unknown/unpaired devices never generate notices. A new
/// event owns its fixed deadline; an old timer cannot expire its replacement.
struct BluetoothNoticeState {
    private var devices: [String: BluetoothDeviceSnapshot] = [:]
    private var sequence: UInt64 = 0
    private(set) var notice: BluetoothNotice?

    mutating func seed(_ snapshots: [BluetoothDeviceSnapshot]) {
        devices = Dictionary(snapshots.filter(\.paired).map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
        notice = nil
    }

    mutating func transition(_ device: BluetoothDeviceSnapshot, now: Date) {
        guard device.paired else { devices.removeValue(forKey: device.id); return }
        guard let previous = devices[device.id] else { devices[device.id] = device; return }
        // Disconnect metadata may already be absent; retain the known identity,
        // including across duplicate callbacks and a metadata-less reconnect.
        let metadata = device.connected && device.name != "Bluetooth device" ? device : previous
        devices[device.id] = BluetoothDeviceSnapshot(id: device.id, name: metadata.name, symbol: metadata.symbol,
                                                    paired: true, connected: device.connected)
        guard previous.connected != device.connected else { return }
        sequence &+= 1
        notice = BluetoothNotice(sequence: sequence, name: metadata.name, symbol: metadata.symbol,
                                 connected: device.connected, expiresAt: now.addingTimeInterval(5))
    }

    mutating func expire(sequence: UInt64) {
        guard notice?.sequence == sequence else { return }
        notice = nil
    }

    mutating func clear() { notice = nil }
}
