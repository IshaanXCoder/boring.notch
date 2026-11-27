// Copyright (c) 2026 Harsh Vardhan Goswami (@theboringhumane).
// Attribution applies to the extension platform contributions.

// Stage3 ABI / Stage4 manager test fixture; not a user-facing extension/demo.
import AppKit
import Combine

private final class Model: ObservableObject {
    @Published var text = "initial"
    var stopped = false
}

private final class Controller: NSViewController {
    let model: Model
    var subscription: AnyCancellable?

    init(model: Model, context: Context) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
        let label = NSTextField(labelWithString: model.text)
        label.identifier = NSUserInterfaceItemIdentifier(context.displayID ?? "null")
        #if MANAGER_FIXTURE
        let root = NSView(frame: .zero)
        root.identifier = label.identifier
        let button = NSButton(title: "Run", target: self, action: #selector(clicked))
        button.frame = CGRect(x: 0, y: 0, width: 45, height: 15)
        let slider = NSSlider(value: 0.2, minValue: 0, maxValue: 1, target: self, action: #selector(slid(_:)))
        slider.frame = CGRect(x: 50, y: 0, width: 80, height: 15)
        root.addSubview(button)
        root.addSubview(slider)
        root.addSubview(label)
        label.isHidden = true
        view = root
        preferredContentSize = CGSize(width: 2000, height: 2000)
        #else
        view = label
        preferredContentSize = CGSize(width: context.contentSize.width, height: context.contentSize.height)
        #endif
        subscription = model.$text.sink { [weak label] in label?.stringValue = $0 }
    }

    @objc func clicked() { model.text = "clicked" }
    @objc func slid(_ slider: NSSlider) { model.text = "slider-\(slider.doubleValue)" }
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }
}

private struct Context: Decodable {
    struct Size: Decodable { let width: Double; let height: Double }
    let displayID: String?
    let contentSize: Size
}

private final class Instance {
    let model = Model()
    var bytes: UnsafeMutablePointer<CChar>?
    var nullSnapshot = false
    var context: UnsafeMutableRawPointer?
    var command: Command?

    init() { set(#"{"sequence":0,"sneakPeek":null}"#) }
    func set(_ json: String) {
        free(bytes)
        bytes = strdup(json)
        nullSnapshot = false
    }
    deinit { free(bytes) }
}

public typealias Command = @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?, Double) -> Void

@_cdecl("bn_extension_create_v1")
public func create(_ context: UnsafeMutableRawPointer?, _ command: Command) -> UnsafeMutableRawPointer? {
    let instance = Instance()
    instance.context = context
    instance.command = command
    #if MANAGER_FIXTURE
    snapshotReads = 0
    managerInstance = instance
    instance.set(#"{"sequence":1,"sneakPeek":{"id":"initial"}}"#)
    #endif
    return Unmanaged.passRetained(instance).toOpaque()
}

@_cdecl("bn_extension_destroy_v1")
public func destroy(_ pointer: UnsafeMutableRawPointer) {
    let instance = Unmanaged<Instance>.fromOpaque(pointer).takeRetainedValue()
    instance.model.stopped = true
    instance.model.text = "destroyed"
}

@_cdecl("bn_extension_update_v1")
public func update(_ pointer: UnsafeMutableRawPointer, _ bytes: UnsafePointer<UInt8>, _ count: Int) {
    #if MANAGER_FIXTURE
    let instance = Unmanaged<Instance>.fromOpaque(pointer).takeUnretainedValue()
    guard let json = try? JSONSerialization.jsonObject(with: Data(bytes: bytes, count: count)) as? [String: Any] else { return }
    precondition(json["sneakPeekVersion"] as? Int == 1, "Stage6 advertises native rendering support")
    "presentation.active".withCString { instance.command?(instance.context, $0, 0) }
    #endif
}

@_cdecl("bn_extension_event_v1")
public func event(_ pointer: UnsafeMutableRawPointer, _ name: UnsafePointer<CChar>) {
    let instance = Unmanaged<Instance>.fromOpaque(pointer).takeUnretainedValue()
    #if MANAGER_FIXTURE
    if let publication = eventPublication, publication.event == String(cString: name) {
        eventPublication = nil
        publication.snapshot.withCString { publish($0) }
        eventPublications += 1
    }
    #endif
    switch String(cString: name) {
    case "publish": instance.set(#"{"sequence":1,"sneakPeek":{"id":"peek"}}"#)
    case "withdraw": instance.set(#"{"sequence":1,"sneakPeek":null}"#)
    case "live": instance.model.text = "updated"
    case "null": instance.nullSnapshot = true
    case "oversized": instance.set(String(repeating: " ", count: 65_537))
    case "boundary":
        let json = #"{"sequence":1,"sneakPeek":{"id":"peek"}}"#
        instance.set(json + String(repeating: " ", count: 65_536 - json.utf8.count))
    case "malformed": instance.set("not json")
    case "invalid": instance.set(#"{"sequence":0,"sneakPeek":{"id":"peek"}}"#)
    default: break
    }
}

@_cdecl("bn_extension_settings_v1")
public func settings(_ pointer: UnsafeMutableRawPointer) -> UnsafeMutableRawPointer? { nil }

#if MANAGER_FIXTURE
private var snapshotReads: Int32 = 0
private weak var managerInstance: Instance?
private var eventPublication: (event: String, snapshot: String)?
private var eventPublications: Int32 = 0

@_cdecl("peek_fixture_publish_on_event")
public func publishOnEvent(_ event: UnsafePointer<CChar>, _ snapshot: UnsafePointer<CChar>) {
    eventPublication = (String(cString: event), String(cString: snapshot))
}

@_cdecl("peek_fixture_event_publications")
public func publicationCount() -> Int32 { eventPublications }
// Test-only driver: synchronous publication + command burst, no timers or media updates.
@_cdecl("peek_fixture_publish")
public func publish(_ json: UnsafePointer<CChar>) {
    guard let instance = managerInstance else { return }
    let snapshot = String(cString: json)
    if snapshot == "null" { instance.nullSnapshot = true } else { instance.set(snapshot) }
    for _ in 0..<3 {
        "sneakPeeks.changed".withCString { instance.command?(instance.context, $0, 0) }
    }
}
@_cdecl("peek_fixture_snapshot_reads")
public func reads() -> Int32 { snapshotReads }
#endif

#if !MISSING_SNAPSHOT
@_cdecl("bn_extension_sneak_peek_v1")
public func snapshot(_ pointer: UnsafeMutableRawPointer) -> UnsafePointer<CChar>? {
    let instance = Unmanaged<Instance>.fromOpaque(pointer).takeUnretainedValue()
    #if MANAGER_FIXTURE
    snapshotReads += 1
    #endif
    return instance.nullSnapshot ? nil : instance.bytes.map { UnsafePointer($0) }
}
#endif

#if !MISSING_VIEW
@_cdecl("bn_extension_sneak_peek_view_v1")
public func view(_ pointer: UnsafeMutableRawPointer, _ id: UnsafePointer<CChar>,
          _ json: UnsafePointer<CChar>) -> UnsafeMutableRawPointer? {
    let instance = Unmanaged<Instance>.fromOpaque(pointer).takeUnretainedValue()
    guard String(cString: id) == "peek", !instance.model.stopped,
          let context = try? JSONDecoder().decode(Context.self, from: Data(String(cString: json).utf8)),
          context.contentSize.width.isFinite, context.contentSize.height.isFinite,
          context.contentSize.width > 0, context.contentSize.height > 0,
          context.displayID != "no-content" else { return nil }
    return Unmanaged.passRetained(Controller(model: instance.model, context: context)).toOpaque()
}
#endif
