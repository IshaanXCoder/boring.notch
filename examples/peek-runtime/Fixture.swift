// Copyright (c) 2026 Harsh Vardhan Goswami (@theboringhumane).
// Attribution applies to the extension platform contributions.

// Stage3 ABI test fixture only; not a user-facing extension/demo.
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
        view = label
        preferredContentSize = CGSize(width: context.contentSize.width, height: context.contentSize.height)
        subscription = model.$text.sink { [weak label] in label?.stringValue = $0 }
    }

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
    Unmanaged.passRetained(Instance()).toOpaque()
}

@_cdecl("bn_extension_destroy_v1")
public func destroy(_ pointer: UnsafeMutableRawPointer) {
    let instance = Unmanaged<Instance>.fromOpaque(pointer).takeRetainedValue()
    instance.model.stopped = true
    instance.model.text = "destroyed"
}

@_cdecl("bn_extension_update_v1")
public func update(_ pointer: UnsafeMutableRawPointer, _ bytes: UnsafePointer<UInt8>, _ count: Int) {}

@_cdecl("bn_extension_event_v1")
public func event(_ pointer: UnsafeMutableRawPointer, _ name: UnsafePointer<CChar>) {
    let instance = Unmanaged<Instance>.fromOpaque(pointer).takeUnretainedValue()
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

#if !MISSING_SNAPSHOT
@_cdecl("bn_extension_sneak_peek_v1")
public func snapshot(_ pointer: UnsafeMutableRawPointer) -> UnsafePointer<CChar>? {
    let instance = Unmanaged<Instance>.fromOpaque(pointer).takeUnretainedValue()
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
