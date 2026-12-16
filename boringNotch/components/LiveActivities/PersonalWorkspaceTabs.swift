#if BN_PERSONAL_BUILD

import Foundation

public struct UsageWindow: Codable, Equatable {
    public let title: String
    public let usedPercent: Double
    public let resetsAt: Date?
    public var remainingPercent: Double { max(0, 100 - usedPercent) }

    public init?(title: String, usedPercent: Double?, resetsAt: Date?) {
        guard let usedPercent, usedPercent.isFinite, (0...100).contains(usedPercent) else { return nil }
        self.title = title
        self.usedPercent = usedPercent
        self.resetsAt = resetsAt
    }

    public func isExpired(at date: Date) -> Bool { resetsAt.map { $0 <= date } ?? false }
}

public struct ProviderUsage: Codable {
    public let name: String
    public var windows: [UsageWindow]
    public var error: String?
    public init(name: String, windows: [UsageWindow] = [], error: String? = nil) {
        self.name = name; self.windows = windows; self.error = error
    }
}

public struct DailyTokens: Codable, Equatable {
    public let day: String
    public let provider: String
    public var input: Int
    public var output: Int
    public var cacheRead: Int
    public var cacheWrite: Int
    // Input is the non-cached portion for both providers. Cache traffic is separate.
    public var total: Int { input + output + cacheRead + cacheWrite }
    public init(day: String, provider: String, input: Int = 0, output: Int = 0,
                cacheRead: Int = 0, cacheWrite: Int = 0) {
        self.day = day; self.provider = provider; self.input = input; self.output = output
        self.cacheRead = cacheRead; self.cacheWrite = cacheWrite
    }
}

public struct UsageSnapshot: Codable {
    public var version = 1
    public let updatedAt: Date
    public let providers: [ProviderUsage]
    public let history: [DailyTokens]
    public let historyNote: String
    public init(updatedAt: Date = Date(), providers: [ProviderUsage], history: [DailyTokens], historyNote: String) {
        self.updatedAt = updatedAt; self.providers = providers; self.history = history; self.historyNote = historyNote
    }
    public static let maximumBytes = 512 * 1024
    public static func read(from url: URL) throws -> Self {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: maximumBytes + 1) ?? Data()
        guard data.count <= maximumBytes else { throw CocoaError(.fileReadTooLarge) }
        let result = try JSONDecoder().decode(Self.self, from: data)
        guard result.version == 1, result.providers.count <= 4, result.history.count <= 120,
              result.providers.allSatisfy({ $0.windows.count <= 8 && $0.windows.allSatisfy {
                  $0.usedPercent.isFinite && (0...100).contains($0.usedPercent)
              }}), result.history.allSatisfy({ row in
                  [row.input, row.output, row.cacheRead, row.cacheWrite].allSatisfy { (0...1_000_000_000_000).contains($0) }
              }) else { throw CocoaError(.fileReadCorruptFile) }
        return result
    }
}

public enum QuotaParser {
    private static func number(_ value: Any?) -> Double? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        return n.doubleValue
    }
    public static func codex(_ data: Data) throws -> [UsageWindow] {
        let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        let limits = root["rate_limit"] as? [String: Any] ?? [:]
        return ["primary_window", "secondary_window"].compactMap { key in
            guard let row = limits[key] as? [String: Any] else { return nil }
            let seconds = number(row["limit_window_seconds"])
            let title = seconds.map { $0 >= 86400 ? "\(Int($0 / 86400))d" : "\(Int($0 / 3600))h" } ?? "Usage"
            let reset = number(row["reset_at"]).map(Date.init(timeIntervalSince1970:))
            return UsageWindow(title: title, usedPercent: number(row["used_percent"]), resetsAt: reset)
        }
    }
    public static func claude(_ data: Data) throws -> [UsageWindow] {
        let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        let formatter = ISO8601DateFormatter()
        return [("five_hour", "5h"), ("seven_day", "7d"), ("seven_day_sonnet", "Sonnet 7d"),
                ("seven_day_opus", "Opus 7d")].compactMap { key, title in
            guard let row = root[key] as? [String: Any] else { return nil }
            let text = row["resets_at"] as? String
            var reset = text.flatMap(formatter.date(from:))
            if reset == nil {
                formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                reset = text.flatMap(formatter.date(from:))
                formatter.formatOptions = [.withInternetDateTime]
            }
            return UsageWindow(title: title, usedPercent: number(row["utilization"]), resetsAt: reset)
        }
    }
}

import CoreFoundation

import AppKit
import SwiftUI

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


import AppKit
import SwiftUI

struct VMStatus: Decodable {
    let updatedAt: Date
    let status: String
    let cpuPercent: Double?
    let storageFreeGB: Double?
    let storageTotalGB: Double?
    let detail: String?

    static func read(_ url: URL) throws -> VMStatus {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        guard (attrs[.size] as? NSNumber)?.intValue ?? 0 <= 64 * 1024 else { throw CocoaError(.fileReadTooLarge) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Self.self, from: Data(contentsOf: url))
    }
}

@MainActor
final class VMWorkspaceModel: ObservableObject {
    @Published private(set) var status: VMStatus?
    @Published private(set) var message = "Install the gcloud helper to monitor workspace-ishaan."
    @Published private(set) var busy = false

    private let preferences = UserDefaults(suiteName: "org.local.boringnotch.ai-usage")!
    private var directory: URL?
    private var views = 0
    private var ticker: Task<Void, Never>?
    private var generation = 0
    private var awake = true
    private var sessionActive = true
    private var unlocked = true

    init() {
        if let bookmark = preferences.data(forKey: "vmFolder") {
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
        panel.message = "Choose the folder used by the gcloud VM helper."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let bookmark = try url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
            preferences.set(bookmark, forKey: "vmFolder")
            directory = url
            generation += 1
            status = nil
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
        generation += 1
        schedule()
    }

    private var available: Bool { awake && sessionActive && unlocked }

    private func schedule() {
        ticker?.cancel(); ticker = nil
        guard available, views > 0 else { return }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
            }
        }
    }

    func refresh() async {
        guard available, !busy, let directory else { return }
        busy = true
        defer { busy = false }
        let expected = generation
        let accessed = directory.startAccessingSecurityScopedResource()
        defer { if accessed { directory.stopAccessingSecurityScopedResource() } }
        let url = directory.appendingPathComponent("vm-status.json")
        let result = await Task.detached(priority: .utility) { Result { try VMStatus.read(url) } }.value
        guard available, generation == expected else { return }
        switch result {
        case .success(let value):
            status = value
            message = Date().timeIntervalSince(value.updatedAt) > 180
                ? "Status is stale. Check that the gcloud helper is running." : (value.detail ?? "")
        case .failure:
            status = nil
            message = "No VM status yet. Install and start the gcloud helper in the build folder."
        }
    }

    func request(_ action: String) {
        guard !busy, let directory, action == "start" || action == "stop" else { return }
        let accessed = directory.startAccessingSecurityScopedResource()
        defer { if accessed { directory.stopAccessingSecurityScopedResource() } }
        do {
            let request = VMCommand(action: action, requestedAt: ISO8601DateFormatter().string(from: Date()))
            let data = try JSONEncoder().encode(request)
            try data.write(to: directory.appendingPathComponent("vm-command.json"), options: .atomic)
            message = "\(action.capitalized) requested. Waiting for gcloud…"
            Task { await refresh() }
        } catch {
            message = "Could not send the VM request. Check the selected folder."
        }
    }

    func stop() { ticker?.cancel(); ticker = nil; generation += 1; status = nil }
}

private struct VMCommand: Encodable {
    let action: String
    let requestedAt: String
}

struct VMWorkspaceView: View {
    @ObservedObject var model: VMWorkspaceModel
    var settings = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Workspace", systemImage: "cloud") .font(.headline)
                Spacer()
                if settings { Button("Choose folder…") { model.chooseDirectory() } }
                Button { Task { await model.refresh() } } label: { Image(systemName: "arrow.clockwise") }
                    .disabled(model.busy).help("Refresh VM status")
            }
            Text("gcloud · workspace-ishaan · asia-south1-a")
                .font(.caption2).foregroundStyle(.secondary)
            if let value = model.status {
                HStack(spacing: 6) {
                    Circle().fill(value.status == "RUNNING" ? .green : .secondary).frame(width: 7, height: 7)
                    Text(value.status.capitalized).font(.subheadline.bold())
                    Spacer()
                    Button(value.status == "RUNNING" ? "Stop" : "Start") {
                        model.request(value.status == "RUNNING" ? "stop" : "start")
                    }.buttonStyle(.borderedProminent).tint(value.status == "RUNNING" ? .orange : .green)
                        .disabled(model.busy || value.status == "PROVISIONING" || value.status == "STOPPING")
                }
                metric("CPU", value.cpuPercent.map { "\(Int($0.rounded()))%" } ?? "Unavailable",
                       progress: value.cpuPercent)
                metric("Storage free", storage(value), progress: storageProgress(value))
                Text("Updated \(value.updatedAt.formatted(date: .omitted, time: .shortened))")
                    .font(.caption2).foregroundStyle(.secondary)
            } else {
                Text(model.message).font(.caption).foregroundStyle(.secondary)
            }
            if let status = model.status, let detail = status.detail, !detail.isEmpty {
                Text(detail).font(.caption2).foregroundStyle(.secondary).lineLimit(3)
            }
            if settings {
                Text("Choose ~/Library/Application Support/BoringNotchVM. The separate gcloud helper writes vm-status.json and handles Start/Stop requests using your existing gcloud login.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(settings ? 16 : 8)
        .onAppear { model.attach() }
        .onDisappear { model.detach() }
    }

    private func metric(_ title: String, _ value: String, progress: Double?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack { Text(title).font(.caption); Spacer(); Text(value).font(.caption.monospacedDigit()) }
            if let progress { ProgressView(value: min(max(progress, 0), 100), total: 100) }
        }
    }

    private func storage(_ value: VMStatus) -> String {
        guard let free = value.storageFreeGB, let total = value.storageTotalGB else { return "Unavailable" }
        return "\(free.formatted(.number.precision(.fractionLength(1)))) / \(total.formatted(.number.precision(.fractionLength(1)))) GB"
    }
    private func storageProgress(_ value: VMStatus) -> Double? {
        guard let free = value.storageFreeGB, let total = value.storageTotalGB, total > 0 else { return nil }
        return (1 - free / total) * 100
    }
}


@MainActor
final class PersonalWorkspaceTabs: ExtensionTabControllerSource {
    static let shared = PersonalWorkspaceTabs()
    let usage = UsageModel()
    let workspace = VMWorkspaceModel()
    func register() {
        ExtensionTabRegistry.shared.replace(providerID: "org.local.boringnotch.builtin", tabs: [
            ExtensionTabDescriptor(id: "usage", title: "AI Usage", symbol: "chart.bar", presentations: [.regular, .compact]),
            ExtensionTabDescriptor(id: "workspace", title: "Workspace", symbol: "cloud", presentations: [.regular, .compact])
        ], source: self)
    }
    func supportsTabPresentation(_ presentation: ExtensionTabPresentation) -> Bool { true }
    func tabController(id: String, context: ExtensionTabLayoutContext) -> NSViewController? {
        switch id {
        case "usage": return NSHostingController(rootView: UsageView(model: usage, settings: true))
        case "workspace": return NSHostingController(rootView: VMWorkspaceView(model: workspace, settings: true))
        default: return nil
        }
    }
}
#endif
