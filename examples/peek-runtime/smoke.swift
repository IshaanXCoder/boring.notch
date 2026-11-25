// Copyright (c) 2026 Harsh Vardhan Goswami (@theboringhumane).
// Attribution applies to the extension platform contributions.

import AppKit

private enum Failure: Error { case failed(String) }
private final class WeakController { weak var value: NSViewController? }

@main
struct PeekRuntimeSmoke {
    static func require(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        if try !condition() { throw Failure.failed(message) }
    }

    @MainActor
    static func main() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        func load(_ name: String) throws -> ExtensionRuntime {
            try ExtensionRuntime(url: root.appendingPathComponent(name + ".bnplugin")) { _, _, _ in }
        }
        for name in ["missing-snapshot", "missing-view"] {
            do {
                let runtime = try load(name)
                runtime.stop()
                throw Failure.failed("accepted \(name)")
            } catch ExtensionError.incompatibleBinary { /* both symbols are required */ }
        }
        let context = ExtensionSneakPeekLayoutContext(displayID: "display-a", contentSize: CGSize(width: 217, height: 31))
        let undeclared = try load("undeclared")
        undeclared.send(event: "publish")
        try require(try undeclared.sneakPeekSnapshot() == ExtensionSneakPeekSnapshot(sequence: 0, sneakPeek: nil), "capability-gated snapshot")
        try require(undeclared.sneakPeekController(id: "peek", context: context) == nil, "capability-gated view")
        undeclared.stop()

        let runtime = try load("complete")
        defer { runtime.stop() }
        try require(try runtime.sneakPeekSnapshot().sneakPeek == nil, "initial empty snapshot")
        runtime.send(event: "publish")
        try require(try runtime.sneakPeekSnapshot().sneakPeek?.id == "peek", "publication")
        let first = runtime.sneakPeekController(id: "peek", context: context)
        let probe = WeakController()
        autoreleasepool {
            let controller = runtime.sneakPeekController(id: "peek", context: context)
            probe.value = controller
        }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
        try require(probe.value == nil, "host consumes exactly one factory retain")
        guard let second = runtime.sneakPeekController(id: "peek", context: .init(displayID: "display-b", contentSize: CGSize(width: 193, height: 27))) else {
            throw Failure.failed("missing second controller")
        }
        try require(first != nil && first !== second && first?.view !== second.view, "independent controllers")
        try require(first?.view.identifier?.rawValue == "display-a" && second.view.identifier?.rawValue == "display-b", "display contexts")
        try require(first?.preferredContentSize == CGSize(width: 217, height: 31) && second.preferredContentSize == CGSize(width: 193, height: 27), "actual bounds")
        let nullDisplay = runtime.sneakPeekController(id: "peek", context: .init(displayID: nil, contentSize: CGSize(width: 211, height: 29)))
        try require(nullDisplay?.view.identifier?.rawValue == "null", "nullable display context")
        runtime.send(event: "live")
        try require((first?.view as? NSTextField)?.stringValue == "updated" && (second.view as? NSTextField)?.stringValue == "updated", "shared live model")
        try require(runtime.sneakPeekController(id: "missing", context: context) == nil, "unknown ID")
        try require(runtime.sneakPeekController(id: "peek", context: .init(displayID: "no-content", contentSize: CGSize(width: 200, height: 28))) == nil, "null factory result")
        for size in [CGSize(width: 0, height: 28), CGSize(width: 200, height: CGFloat.infinity)] {
            try require(runtime.sneakPeekController(id: "peek", context: .init(displayID: nil, contentSize: size)) == nil, "invalid context")
        }
        for name in ["null", "oversized", "malformed", "invalid"] {
            runtime.send(event: name)
            do {
                _ = try runtime.sneakPeekSnapshot()
                throw Failure.failed("accepted \(name) snapshot")
            } catch is Failure { throw Failure.failed("accepted \(name) snapshot") }
            catch { /* expected decode/validation error */ }
        }
        runtime.send(event: "boundary")
        try require(try runtime.sneakPeekSnapshot().sneakPeek?.id == "peek", "65536 byte snapshot accepted")
        runtime.send(event: "withdraw")
        try require(try runtime.sneakPeekSnapshot().sneakPeek == nil, "withdrawal")
        try require(runtime.sneakPeekController(id: "peek", context: context) == nil, "withdrawn factory gated")
        runtime.stop()
        runtime.stop()
        try require(try runtime.sneakPeekSnapshot() == ExtensionSneakPeekSnapshot(sequence: 0, sneakPeek: nil), "stopped snapshot")
        try require(runtime.sneakPeekController(id: "peek", context: context) == nil, "stopped factory")
        second.view.layoutSubtreeIfNeeded()
        try require((second.view as? NSTextField)?.stringValue == "destroyed", "surviving controller retains safe model")
        runtime.send(event: "live")
        try require((second.view as? NSTextField)?.stringValue == "destroyed", "stopped events inert")
        print("PASS: Stage3 peek ABI, required symbols/capability gate, bounded snapshots, contexts, independent +1 controllers, shared model, withdrawal and safe teardown")
    }
}
