import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private let project = "paddox-dev"
private let instance = "workspace-ishaan"
private let zone = "asia-south1-a"
private let supportFolder = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/BoringNotchVM", isDirectory: true)

private struct Command: Decodable {
    let action: String
    let requestedAt: String
}

private struct Snapshot: Encodable {
    let updatedAt: String
    let status: String
    let cpuPercent: Double?
    let storageFreeGB: Double?
    let storageTotalGB: Double?
    let detail: String?
}

@main
struct VMCollector {
    static func main() async {
        let args = CommandLine.arguments
        if args.contains("--help") || args.contains("-h") {
            print("notch-vm --once [--directory PATH]  Refresh status and handle one Start/Stop request.")
            return
        }
        guard args.contains("--once") else {
            fputs("Usage: notch-vm --once [--directory PATH]\n", stderr)
            exit(2)
        }
        let folder: URL
        if let index = args.firstIndex(of: "--directory"), args.indices.contains(index + 1) {
            folder = URL(fileURLWithPath: args[index + 1], isDirectory: true)
        } else { folder = supportFolder }
        do { try await update(folder: folder) }
        catch {
            let snapshot = Snapshot(updatedAt: ISO8601DateFormatter().string(from: Date()), status: "UNKNOWN",
                                   cpuPercent: nil, storageFreeGB: nil, storageTotalGB: nil,
                                   detail: "Could not reach Google Cloud. Check gcloud login and project access.")
            try? write(snapshot, to: folder.appendingPathComponent("vm-status.json"))
            fputs("VM status refresh failed. Check gcloud login and permissions.\n", stderr)
        }
    }

    private static func update(folder: URL) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try processPendingCommand(in: folder)
        let describe = try gcloud(["compute", "instances", "describe", instance,
                                   "--project", project, "--zone", zone, "--format=json"])
        guard let vm = try JSONSerialization.jsonObject(with: describe) as? [String: Any],
              let vmState = vm["status"] as? String else { throw VMError.invalidResponse }

        var cpu: Double?
        var free: Double?
        var total: Double?
        var notes: [String] = []
        if vmState == "RUNNING", let instanceID = vm["id"] as? String {
            do { cpu = try await metric(metric: "compute.googleapis.com/instance/cpu/utilization",
                                        instanceID: instanceID).firstValue.map { min(200, max(0, $0 * 100)) } }
            catch { notes.append("CPU data is unavailable (Cloud Monitoring access required).") }
            do {
                let disks = try await metric(metric: "agent.googleapis.com/disk/bytes_used",
                                             instanceID: instanceID)
                if let root = disks.diskUsage {
                    free = root.free / 1_073_741_824
                    total = root.total / 1_073_741_824
                } else { notes.append("Free-space data requires the Google Cloud Ops Agent on the VM.") }
            } catch { notes.append("Free-space data requires the Google Cloud Ops Agent and Monitoring access.") }
        }
        let snapshot = Snapshot(updatedAt: ISO8601DateFormatter().string(from: Date()), status: vmState,
                                cpuPercent: cpu, storageFreeGB: free, storageTotalGB: total,
                                detail: notes.isEmpty ? nil : notes.joined(separator: " "))
        try write(snapshot, to: folder.appendingPathComponent("vm-status.json"))
    }

    private static func processPendingCommand(in folder: URL) throws {
        let url = folder.appendingPathComponent("vm-command.json")
        guard let data = try? Data(contentsOf: url),
              let command = try? JSONDecoder().decode(Command.self, from: data),
              command.action == "start" || command.action == "stop",
              let date = ISO8601DateFormatter().date(from: command.requestedAt),
              Date().timeIntervalSince(date) < 20 * 60 else { return }
        try FileManager.default.removeItem(at: url)
        _ = try gcloud(["compute", "instances", command.action, instance,
                        "--project", project, "--zone", zone, "--quiet"])
    }

    private struct MetricResult {
        var firstValue: Double?
        var diskUsage: (free: Double, total: Double)?
    }

    private static func metric(metric name: String, instanceID: String) async throws -> MetricResult {
        let tokenData = try gcloud(["auth", "print-access-token"])
        guard let token = String(data: tokenData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty else { throw VMError.invalidResponse }
        var parts = URLComponents(string: "https://monitoring.googleapis.com/v3/projects/\(project)/timeSeries")!
        parts.queryItems = [
            URLQueryItem(name: "filter", value: "resource.type = \"gce_instance\" AND resource.labels.instance_id = \"\(instanceID)\" AND metric.type = \"\(name)\""),
            URLQueryItem(name: "interval.startTime", value: ISO8601DateFormatter().string(from: Date().addingTimeInterval(-600))),
            URLQueryItem(name: "interval.endTime", value: ISO8601DateFormatter().string(from: Date())),
            URLQueryItem(name: "view", value: "FULL"), URLQueryItem(name: "pageSize", value: "100")
        ]
        guard let url = parts.url else { throw VMError.invalidResponse }
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let series = root["timeSeries"] as? [[String: Any]] else { throw VMError.invalidResponse }

        if name == "agent.googleapis.com/disk/bytes_used" {
            var devices: [String: [String: Double]] = [:]
            for row in series {
                guard let labels = row["metric"] as? [String: Any],
                      let device = labels["device"] as? String,
                      let state = labels["state"] as? String,
                      let points = row["points"] as? [[String: Any]],
                      let value = Self.value(points.first?["value"] as? [String: Any]) else { continue }
                devices[device, default: [:]][state] = value
            }
            let best = devices.values.compactMap { states -> (free: Double, total: Double)? in
                let free = states["free"] ?? 0
                let total = free + (states["used"] ?? 0) + (states["reserved"] ?? 0)
                return total > 0 ? (free, total) : nil
            }.max { $0.total < $1.total }
            return MetricResult(firstValue: nil, diskUsage: best)
        }
        let latest = series.compactMap { row -> (Date, Double)? in
            guard let points = row["points"] as? [[String: Any]],
                  let point = points.first,
                  let end = (point["interval"] as? [String: Any])?["endTime"] as? String,
                  let date = ISO8601DateFormatter().date(from: end),
                  let value = Self.value(point["value"] as? [String: Any]) else { return nil }
            return (date, value)
        }.max { $0.0 < $1.0 }
        return MetricResult(firstValue: latest?.1, diskUsage: nil)
    }

    private static func value(_ object: [String: Any]?) -> Double? {
        guard let object else { return nil }
        if let value = object["doubleValue"] as? Double { return value }
        if let text = object["int64Value"] as? String { return Double(text) }
        return nil
    }

    private static func gcloud(_ arguments: [String]) throws -> Data {
        let executable = ["/opt/homebrew/bin/gcloud", "/usr/local/bin/gcloud"].first {
            FileManager.default.isExecutableFile(atPath: $0)
        } ?? "/usr/bin/gcloud"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment["CLOUDSDK_CORE_DISABLE_PROMPTS"] = "1"
        process.environment = environment
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        DispatchQueue.global().asyncAfter(deadline: .now() + 20) {
            if process.isRunning { process.terminate() }
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw VMError.commandFailed }
        return data
    }

    private static func write(_ snapshot: Snapshot, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(snapshot).write(to: url, options: .atomic)
    }
}

private enum VMError: Error { case invalidResponse, commandFailed }
