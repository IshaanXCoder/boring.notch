import Foundation

/// Incremental JSONL reader. Bounds each run to 32 MiB and each line to 1 MiB.
/// Checkpoints contain counters/offsets only, never prompts or response text.
public struct UsageHistory: Codable {
    struct Cursor: Codable {
        var offset: UInt64 = 0
        var lastCodex: [String: Int] = [:]
    }
    struct Request: Codable { var day: String; var counters: [String: Int] }
    private var cursors: [String: Cursor] = [:]
    private var requests: [String: Request] = [:]
    public private(set) var days: [DailyTokens] = []
    public private(set) var incomplete = false
    private var hasOmissions = false
    public init() {}

    public mutating func scan(files: [(URL, String)], now: Date = Date(), budget: Int = 32 * 1024 * 1024) {
        var remaining = budget
        incomplete = hasOmissions
        let cutoff = Self.day(now.addingTimeInterval(-29 * 86400))
        days.removeAll { $0.day < cutoff }
        // Old/removed session offsets are discarded; historical daily totals remain.
        let paths = Set(files.map { $0.0.path })
        cursors = cursors.filter { paths.contains($0.key) }
        requests = requests.filter { $0.value.day >= cutoff }
        for (url, provider) in files {
            guard remaining > 0 else { incomplete = true; break }
            guard let handle = try? FileHandle(forReadingFrom: url) else { incomplete = true; continue }
            defer { try? handle.close() }
            var cursor = cursors[url.path] ?? Cursor()
            guard let size = try? handle.seekToEnd(), size >= cursor.offset else {
                // Rewritten/truncated logs are not counted again.
                incomplete = true; hasOmissions = true; continue
            }
            try? handle.seek(toOffset: cursor.offset)
            var pending = Data()
            var consumed = cursor.offset
            var skippingOversize = false
            while remaining > 0, let chunk = try? handle.read(upToCount: min(65536, remaining)), !chunk.isEmpty {
                remaining -= chunk.count
                pending.append(chunk)
                while let end = pending.firstIndex(of: 10) {
                    let length = pending.distance(from: pending.startIndex, to: end) + 1
                    let line = pending.prefix(length - 1)
                    if !skippingOversize && line.count <= 1_048_576 {
                        consume(Data(line), provider: provider, cursor: &cursor, cutoff: cutoff)
                    } else { incomplete = true; hasOmissions = true }
                    skippingOversize = false
                    consumed += UInt64(length)
                    cursor.offset = consumed
                    pending.removeFirst(length)
                }
                if pending.count > 1_048_576 || skippingOversize {
                    // Skip to the next newline without retaining an unbounded line.
                    consumed += UInt64(pending.count)
                    pending.removeAll(keepingCapacity: true)
                    skippingOversize = true
                    incomplete = true
                    hasOmissions = true
                }
            }
            // Do not checkpoint past an unfinished record (including an oversized one).
            if cursor.offset < size { incomplete = true }
            cursors[url.path] = cursor
        }
        days.sort { ($0.day, $0.provider) > ($1.day, $1.provider) }
    }

    private mutating func consume(_ line: Data, provider: String, cursor: inout Cursor, cutoff: String) {
        guard let root = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              let timestamp = root["timestamp"] as? String, timestamp.count >= 10 else { return }
        var day = String(timestamp.prefix(10)) // Source UTC day; consistent across both CLIs.
        var counters: [String: Int] = [:]
        if provider == "Codex" {
            guard let payload = root["payload"] as? [String: Any], payload["type"] as? String == "token_count",
                  let info = payload["info"] as? [String: Any],
                  let usage = info["total_token_usage"] as? [String: Any] else { return }
            let current = Self.counts(usage, keys: ["input_tokens", "output_tokens", "cached_input_tokens"])
            let reset = (current["input_tokens"] ?? 0) < (cursor.lastCodex["input_tokens"] ?? 0)
            for (key, value) in current { counters[key] = reset ? value : max(0, value - (cursor.lastCodex[key] ?? 0)) }
            // Cumulative resets start a new counter epoch.
            cursor.lastCodex = current
            counters["input_tokens"] = max(0, (counters["input_tokens"] ?? 0) - (counters["cached_input_tokens"] ?? 0))
        } else {
            guard root["type"] as? String == "assistant",
                  let message = root["message"] as? [String: Any], let id = message["id"] as? String,
                  let usage = message["usage"] as? [String: Any] else { return }
            guard day >= cutoff else { return }
            guard id.utf8.count <= 256 else { incomplete = true; hasOmissions = true; return }
            // Message IDs deduplicate streaming chunks, copied parent logs and subagents.
            guard requests[id] != nil || requests.count < 20_000 else { incomplete = true; hasOmissions = true; return }
            let previous = requests[id]?.counters ?? [:]
            day = requests[id]?.day ?? day
            let current = Self.counts(usage, keys: ["input_tokens", "output_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"])
            if message["stop_reason"] is NSNull && (current["output_tokens"] ?? 0) == 0 { incomplete = true; return }
            var merged = previous
            for (field, value) in current {
                counters[field] = max(0, value - (previous[field] ?? 0))
                merged[field] = max(value, previous[field] ?? 0)
            }
            requests[id] = Request(day: day, counters: merged)
        }
        guard day >= cutoff else { return }
        let index: Int
        if let existing = days.firstIndex(where: { $0.day == day && $0.provider == provider }) { index = existing }
        else { days.append(.init(day: day, provider: provider)); index = days.count - 1 }
        days[index].input += counters["input_tokens"] ?? 0
        days[index].output += counters["output_tokens"] ?? 0
        days[index].cacheRead += counters[provider == "Codex" ? "cached_input_tokens" : "cache_read_input_tokens"] ?? 0
        days[index].cacheWrite += counters["cache_creation_input_tokens"] ?? 0
    }

    private static func counts(_ object: [String: Any], keys: [String]) -> [String: Int] {
        var result: [String: Int] = [:]
        for key in keys {
            guard let number = object[key] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  number.doubleValue.isFinite, (0...1_000_000_000_000).contains(number.doubleValue) else { continue }
            result[key] = number.intValue
        }
        return result
    }
    public static func day(_ date: Date) -> String {
        String(ISO8601DateFormatter().string(from: date).prefix(10))
    }
}

import CoreFoundation
