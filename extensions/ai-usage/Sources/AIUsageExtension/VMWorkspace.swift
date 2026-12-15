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
