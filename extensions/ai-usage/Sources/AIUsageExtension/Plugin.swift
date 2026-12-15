import AppKit
import SwiftUI
import UsageCore

public typealias HostCommand = @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?, Double) -> Void

@MainActor
final class UsageModel: ObservableObject {
    @Published var snapshot: UsageSnapshot?
    @Published var message = "Choose the folder containing usage.json in this extension’s settings."
    @Published private(set) var available = true
    @Published var loading = false
    private let preferences = UserDefaults(suiteName: "org.local.boringnotch.ai-usage")!
    private var directory: URL?
    private var views = 0
    private var ticker: Task<Void, Never>?
    private var generation = 0
    private var awake = true
    private var sessionActive = true
    private var unlocked = true

    init() {
        if let bookmark = preferences.data(forKey: "summaryFolder") {
            var stale = false
            directory = try? URL(resolvingBookmarkData: bookmark, options: .withSecurityScope,
                                  relativeTo: nil, bookmarkDataIsStale: &stale)
            if stale { directory = nil }
        }
    }

    func chooseDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false; panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "Choose the folder where notch-usage writes usage.json."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let bookmark = try url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
            preferences.set(bookmark, forKey: "summaryFolder")
            directory = url
            generation += 1
            snapshot = nil
            Task { await refresh() }
        } catch { message = "Could not save folder access. Choose the folder again." }
    }

    func attach() { views += 1; schedule() }
    func detach() { views = max(0, views - 1); schedule() }
    func receive(_ event: String) {
        switch event {
        case "sleep": awake = false
        case "wake": awake = true
        case "session-inactive": sessionActive = false
        case "session-active": sessionActive = true
        case "lock": unlocked = false
        case "unlock": unlocked = true
        default: return
        }
        available = awake && sessionActive && unlocked
        generation += 1
        schedule()
    }
    private func schedule() {
        ticker?.cancel(); ticker = nil
        guard available, views > 0 else { return }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
            }
        }
    }

    func refresh() async {
        guard available, !loading, let directory else { return }
        loading = true
        defer { loading = false }
        let currentGeneration = generation
        let accessed = directory.startAccessingSecurityScopedResource()
        defer { if accessed { directory.stopAccessingSecurityScopedResource() } }
        // A small file read off the main actor; no network/process/log parsing here.
        let result = await Task.detached(priority: .utility) {
            Result { try UsageSnapshot.read(from: directory.appendingPathComponent("usage.json")) }
        }.value
        guard available, generation == currentGeneration else { return }
        switch result {
        case .success(let value): snapshot = value; message = ""
        case .failure: snapshot = nil; message = "Run notch-usage to create usage.json, then refresh."
        }
    }

    func stop() { available = false; generation += 1; ticker?.cancel(); ticker = nil; snapshot = nil }
}

struct UsageView: View {
    @ObservedObject var model: UsageModel
    var settings = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("AI Usage").font(.headline)
                    Spacer()
                    if settings { Button("Choose summary folder…") { model.chooseDirectory() } }
                    Button { Task { await model.refresh() } } label: { Image(systemName: "arrow.clockwise") }
                        .disabled(model.loading || !model.available).help("Reload local summary")
                }
                if let snapshot = model.snapshot {
                    ForEach(snapshot.providers.indices, id: \.self) { index in
                        provider(snapshot.providers[index])
                    }
                    Text("Updated \(snapshot.updatedAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption2).foregroundStyle(.secondary)
                    if Date().timeIntervalSince(snapshot.updatedAt) > 900 {
                        Text("Stale summary — run the collector to refresh.").font(.caption).foregroundStyle(.orange)
                    }
                    Divider()
                    Text("Daily tokens · last 30 days").font(.subheadline.bold())
                    ForEach(snapshot.history.indices, id: \.self) { index in
                        let day = snapshot.history[index]
                        HStack {
                            Text("\(day.day) · \(day.provider)")
                            Spacer()
                            Text(day.total.formatted()).monospacedDigit()
                        }.font(.caption)
                        .help("Input \(day.input), output \(day.output), cache read \(day.cacheRead), cache write \(day.cacheWrite)")
                    }
                    if snapshot.history.isEmpty { Text("No local CLI token history found.").font(.caption) }
                    Text(snapshot.historyNote).font(.caption2).foregroundStyle(.secondary)
                } else {
                    Text(model.message).font(.caption).foregroundStyle(.secondary)
                    if !settings { Text("Configure in Settings → Extensions → AI Usage.").font(.caption2) }
                }
            }.padding(settings ? 16 : 8)
        }
        .onAppear { model.attach() }
        .onDisappear { model.detach() }
    }

    @ViewBuilder private func provider(_ value: ProviderUsage) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value.name).font(.subheadline.bold())
            if let error = value.error { Text(error).font(.caption2).foregroundStyle(.secondary) }
            ForEach(value.windows.indices, id: \.self) { index in
                let window = value.windows[index]
                if window.isExpired(at: Date()) {
                    Text("\(window.title): reset passed — refresh collector").font(.caption2).foregroundStyle(.secondary)
                } else {
                    HStack(spacing: 8) {
                        Text(window.title).font(.caption2).frame(minWidth: 18, alignment: .leading)
                        ProgressView(value: window.remainingPercent, total: 100)
                            .tint(window.remainingPercent < 20 ? .orange : .green)
                        Text("\(Int(window.remainingPercent))% left").font(.caption2).monospacedDigit()
                    }
                    if let reset = window.resetsAt {
                        Text("Resets \(reset.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

@MainActor
private final class Plugin {
    let model = UsageModel()
    let vmModel = VMWorkspaceModel()
    lazy var settings = NSHostingController(rootView: VStack {
        UsageView(model: model, settings: true)
        Divider()
        VMWorkspaceView(model: vmModel, settings: true)
    })
    var buffer: UnsafeMutablePointer<CChar>?
    func tabs() -> UnsafePointer<CChar>? {
        free(buffer)
        buffer = strdup("{\"tabs\":[{\"id\":\"usage\",\"title\":\"AI Usage\",\"symbol\":\"chart.bar\",\"presentations\":[\"regular\",\"compact\"]},{\"id\":\"workspace\",\"title\":\"Workspace\",\"symbol\":\"cloud\",\"presentations\":[\"regular\",\"compact\"]}]}")
        return buffer.map { UnsafePointer($0) }
    }
    func stop() { model.stop(); vmModel.stop(); free(buffer); buffer = nil }
}

@_cdecl("bn_extension_create_v1") @MainActor
public func create(_ context: UnsafeMutableRawPointer?, _ command: HostCommand) -> UnsafeMutableRawPointer? {
    guard Thread.isMainThread else { return nil }
    return Unmanaged.passRetained(Plugin()).toOpaque()
}
@_cdecl("bn_extension_destroy_v1") @MainActor
public func destroy(_ pointer: UnsafeMutableRawPointer) {
    guard Thread.isMainThread else { return }
    Unmanaged<Plugin>.fromOpaque(pointer).takeRetainedValue().stop()
}
@_cdecl("bn_extension_update_v1") @MainActor
public func update(_ pointer: UnsafeMutableRawPointer, _ bytes: UnsafePointer<UInt8>, _ count: Int) {}
@_cdecl("bn_extension_event_v1") @MainActor
public func event(_ pointer: UnsafeMutableRawPointer, _ name: UnsafePointer<CChar>) {
    guard Thread.isMainThread else { return }
    let model = Unmanaged<Plugin>.fromOpaque(pointer).takeUnretainedValue().model
    let vmModel = Unmanaged<Plugin>.fromOpaque(pointer).takeUnretainedValue().vmModel
    model.receive(String(cString: name))
    vmModel.receive(String(cString: name))
}
@_cdecl("bn_extension_tabs_v1") @MainActor
public func tabs(_ pointer: UnsafeMutableRawPointer) -> UnsafePointer<CChar>? {
    guard Thread.isMainThread else { return nil }
    return Unmanaged<Plugin>.fromOpaque(pointer).takeUnretainedValue().tabs()
}
@_cdecl("bn_extension_tab_view_v1") @MainActor
public func tabView(_ pointer: UnsafeMutableRawPointer, _ id: UnsafePointer<CChar>, _ display: UnsafePointer<CChar>?) -> UnsafeMutableRawPointer? {
    guard Thread.isMainThread else { return nil }
    let plugin = Unmanaged<Plugin>.fromOpaque(pointer).takeUnretainedValue()
    switch String(cString: id) {
    case "usage": return Unmanaged.passRetained(NSHostingController(rootView: UsageView(model: plugin.model))).toOpaque()
    case "workspace": return Unmanaged.passRetained(NSHostingController(rootView: VMWorkspaceView(model: plugin.vmModel))).toOpaque()
    default: return nil
    }
}
@_cdecl("bn_extension_tab_view_v2") @MainActor
public func tabViewV2(_ pointer: UnsafeMutableRawPointer, _ id: UnsafePointer<CChar>, _ context: UnsafePointer<CChar>) -> UnsafeMutableRawPointer? {
    tabView(pointer, id, nil)
}
@_cdecl("bn_extension_settings_v1") @MainActor
public func settings(_ pointer: UnsafeMutableRawPointer) -> UnsafeMutableRawPointer? {
    guard Thread.isMainThread else { return nil }
    return Unmanaged.passUnretained(Unmanaged<Plugin>.fromOpaque(pointer).takeUnretainedValue().settings).toOpaque()
}
