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
