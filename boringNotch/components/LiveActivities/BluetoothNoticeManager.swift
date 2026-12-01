import AppKit
import Combine
import CoreBluetooth
import Defaults
import IOBluetooth

extension Defaults.Keys {
    static let bluetoothNotices = Key<Bool>("bluetoothNotices", default: false)
}

/// The Objective-C callbacks can arrive off-main. A registration-specific proxy
/// forwards them; the manager rejects callbacks from canceled generations.
private final class BluetoothCallback: NSObject {
    let deliver: (IOBluetoothUserNotification, IOBluetoothDevice, Bool) -> Void
    init(deliver: @escaping (IOBluetoothUserNotification, IOBluetoothDevice, Bool) -> Void) { self.deliver = deliver }
    @objc func connected(_ notification: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        deliver(notification, device, true)
    }
    @objc func disconnected(_ notification: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        deliver(notification, device, false)
    }
}

@MainActor
final class BluetoothNoticeManager: NSObject, ObservableObject, CBCentralManagerDelegate {
    static let shared = BluetoothNoticeManager()
    @Published private(set) var notice: BluetoothNotice?
    @Published private(set) var status = "Off"
    let changes = PassthroughSubject<Void, Never>()
    var displayIDs: () -> Set<String> = { [] }
    private(set) var eligibleDisplays: Set<String> = []
    private var state = BluetoothNoticeState()
    private var central: CBCentralManager?
    private var subscriptions = Set<AnyCancellable>()
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var connectToken: IOBluetoothUserNotification?
    private var disconnectTokens: [String: IOBluetoothUserNotification] = [:]
    private var callback: BluetoothCallback?
    private var generation: UInt64 = 0
    private var expiry: Task<Void, Never>?
    private var started = false
    private var lifetime = UUID()
    private var awake = true
    private var sessionActive = true
    private var locked = false

    func start() {
        guard !started else { return }
        started = true
        lifetime = UUID()
        let lifetime = lifetime
        Defaults.publisher(.bluetoothNotices).sink { [weak self] _ in
            Task { @MainActor in
                guard let self, self.started, self.lifetime == lifetime else { return }
                self.configure()
            }
        }.store(in: &subscriptions)
        let workspace = NSWorkspace.shared.notificationCenter
        observe(workspace, NSWorkspace.willSleepNotification) { $0.awake = false; $0.recover() }
        observe(workspace, NSWorkspace.didWakeNotification) { $0.awake = true; $0.recover() }
        observe(workspace, NSWorkspace.screensDidSleepNotification) { $0.awake = false; $0.recover() }
        observe(workspace, NSWorkspace.screensDidWakeNotification) { $0.awake = true; $0.recover() }
        observe(workspace, NSWorkspace.sessionDidResignActiveNotification) { $0.sessionActive = false; $0.recover() }
        observe(workspace, NSWorkspace.sessionDidBecomeActiveNotification) { $0.sessionActive = true; $0.recover() }
        observe(.default, .IOBluetoothHostControllerPoweredOn) { $0.recover() }
        observe(.default, .IOBluetoothHostControllerPoweredOff) { $0.recover() }
        configure()
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name,
                         action: @escaping @MainActor @Sendable (BluetoothNoticeManager) -> Void) {
        let lifetime = lifetime
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                if let self, self.started, self.lifetime == lifetime { action(self) }
            }
        }
        observers.append((center, token))
    }

    func setLocked(_ locked: Bool) { self.locked = locked; recover() }

    func eligibilityDidChange() {
        let next = available ? displayIDs() : []
        guard next != eligibleDisplays else { return }
        eligibleDisplays = next
        // Consume rather than replay an event when display policy changes.
        state.clear()
        publish()
    }

    private var available: Bool {
        started && Defaults[.bluetoothNotices] && awake && sessionActive && !locked
            && central?.state == .poweredOn && CBManager.authorization == .allowedAlways
            && IOBluetoothHostController.default()?.powerState == kBluetoothHCIPowerStateON
    }

    private func configure() {
        guard started else { return }
        if Defaults[.bluetoothNotices] {
            // CoreBluetooth is an authorization/state bridge only. Never scan.
            if central == nil {
                central = CBCentralManager(delegate: self, queue: .main,
                    options: [CBCentralManagerOptionShowPowerAlertKey: false])
            }
        } else {
            central?.delegate = nil
            central = nil
        }
        recover()
    }

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let identity = ObjectIdentifier(central)
        Task { @MainActor [weak self] in
            guard let self, self.started, let current = self.central,
                  ObjectIdentifier(current) == identity else { return }
            self.recover()
        }
    }

    private func recover() {
        cancelDeviceObservers()
        expiry?.cancel()
        expiry = nil
        state.seed([])
        eligibleDisplays = available ? displayIDs() : []
        if !Defaults[.bluetoothNotices] { status = "Off" }
        else if CBManager.authorization == .denied || CBManager.authorization == .restricted {
            status = "Bluetooth access is unavailable. Allow access in System Settings → Privacy & Security → Bluetooth."
        } else if CBManager.authorization == .notDetermined { status = "Waiting for Bluetooth permission…" }
        else if !available { status = "Bluetooth unavailable or session inactive" }
        else { status = "Ready — paired-device connection notices" }
        guard available else { publish(); return }
        let current = generation
        let callback = BluetoothCallback { [weak self] token, device, connected in
            Task { @MainActor in
                guard let self, self.generation == current, self.available,
                      let snapshot = self.snapshot(device) else { return }
                let expected = connected ? self.connectToken : self.disconnectTokens[snapshot.id]
                guard token === expected else { return }
                self.received(device, connected: connected)
            }
        }
        self.callback = callback
        connectToken = IOBluetoothDevice.register(forConnectNotifications: callback,
            selector: #selector(BluetoothCallback.connected(_:device:)))
        let devices = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? []
        state.seed(devices.compactMap { snapshot($0) })
        for device in devices { registerDisconnect(device) }
        if connectToken == nil { status = "Bluetooth connection observation unavailable" }
        publish()
    }

    private func snapshot(_ device: IOBluetoothDevice, connected: Bool? = nil) -> BluetoothDeviceSnapshot? {
        guard let address = device.addressString, !address.isEmpty else { return nil }
        let id = address.uppercased().replacingOccurrences(of: "-", with: ":")
        let cachedName = device.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let name = cachedName.isEmpty ? "Bluetooth device" : cachedName
        return BluetoothDeviceSnapshot(id: id, name: name,
            symbol: BluetoothDeviceSnapshot.symbol(name: name, major: UInt32(device.deviceClassMajor),
                                                    minor: UInt32(device.deviceClassMinor)),
            paired: device.isPaired(), connected: connected ?? device.isConnected())
    }

    private func registerDisconnect(_ device: IOBluetoothDevice) {
        guard let callback, let snapshot = snapshot(device), snapshot.paired else { return }
        disconnectTokens.removeValue(forKey: snapshot.id)?.unregister()
        disconnectTokens[snapshot.id] = device.register(forDisconnectNotification: callback,
            selector: #selector(BluetoothCallback.disconnected(_:device:)))
    }

    private func received(_ device: IOBluetoothDevice, connected: Bool) {
        guard let snapshot = snapshot(device, connected: connected) else { return }
        if connected && snapshot.paired { registerDisconnect(device) }
        let previous = state.notice
        state.transition(snapshot, now: Date())
        guard state.notice != previous else { return }
        publish()
    }

    private func publish() {
        expiry?.cancel()
        expiry = nil
        notice = state.notice
        changes.send()
        guard let notice else { return }
        let delay = max(0, notice.expiresAt.timeIntervalSinceNow)
        expiry = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) } catch { return }
            guard let self else { return }
            self.state.expire(sequence: notice.sequence)
            self.publish()
        }
    }

    private func cancelDeviceObservers() {
        generation &+= 1
        connectToken?.unregister()
        connectToken = nil
        disconnectTokens.values.forEach { $0.unregister() }
        disconnectTokens.removeAll()
        callback = nil
    }

    func stop() {
        started = false
        lifetime = UUID()
        subscriptions.removeAll()
        observers.forEach { $0.0.removeObserver($0.1) }
        observers.removeAll()
        cancelDeviceObservers()
        central?.delegate = nil
        central = nil
        expiry?.cancel()
        expiry = nil
        state.seed([])
        notice = nil
        eligibleDisplays = []
        changes.send()
    }
}
