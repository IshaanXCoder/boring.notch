import Foundation
import UsageCore

final class UsageTests {
    private var temporaryDirectories: [URL] = []
    deinit { for url in temporaryDirectories { try? FileManager.default.removeItem(at: url) } }
    func testCodexUsesReportedWindowLengthsAndNeverInventsMissingQuota() throws {
        let data = Data(#"{"rate_limit":{"primary_window":{"used_percent":25,"limit_window_seconds":18000,"reset_at":2000000000},"secondary_window":null}}"#.utf8)
        let rows = try QuotaParser.codex(data)
        expectEqual(rows.count, 1)
        expectEqual(rows[0].title, "5h")
        expectEqual(rows[0].remainingPercent, 75)
        expectEqual(rows[0].resetsAt, Date(timeIntervalSince1970: 2000000000))
        expectTrue((try QuotaParser.codex(Data("{}".utf8))).isEmpty)
    }

    func testRejectsBooleanStringAndOutOfRangePercentages() throws {
        for percentage in ["true", "\"40\"", "-1", "101"] {
            let data = Data("{\"five_hour\":{\"utilization\":\(percentage)}}".utf8)
            expectTrue(try QuotaParser.claude(data).isEmpty)
        }
    }

    func testClaudeMissingSessionStillShowsWeeklyAndFractionalReset() throws {
        let data = Data(#"{"five_hour":null,"seven_day":{"utilization":48.5,"resets_at":"2026-12-20T01:02:03.123Z"}}"#.utf8)
        let rows = try QuotaParser.claude(data)
        expectEqual(rows.count, 1)
        expectEqual(rows[0].title, "7d")
        expectEqual(rows[0].remainingPercent, 51.5)
        expectNotNil(rows[0].resetsAt)
        expectFalse(rows[0].isExpired(at: Date(timeIntervalSince1970: 0)))
        expectTrue(rows[0].isExpired(at: Date(timeIntervalSince1970: 2000000000)))
    }

    private let now = ISO8601DateFormatter().date(from: "2026-12-15T12:00:00Z")!
    private func fixture(_ body: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        temporaryDirectories.append(directory)
        let url = directory.appendingPathComponent("session.jsonl")
        try Data(body.utf8).write(to: url)
        return url
    }
    private func codex(_ input: Int, _ output: Int, _ cached: Int) -> String {
        "{\"timestamp\":\"2026-12-15T01:00:00Z\",\"payload\":{\"type\":\"token_count\",\"info\":{\"total_token_usage\":{\"input_tokens\":\(input),\"output_tokens\":\(output),\"cached_input_tokens\":\(cached)}}}}\n"
    }
    private func claude(id: String = "msg_1", output: Int = 5) -> String {
        "{\"timestamp\":\"2026-12-15T01:00:00Z\",\"type\":\"assistant\",\"message\":{\"id\":\"\(id)\",\"usage\":{\"input_tokens\":10,\"output_tokens\":\(output),\"cache_read_input_tokens\":20,\"cache_creation_input_tokens\":30}}}\n"
    }

    func testCodexCumulativeTotalsAndCacheAreNotDoubleCounted() throws {
        let url = try fixture(codex(100, 20, 40) + codex(100, 20, 40) + codex(150, 30, 50))
        var history = UsageHistory()
        history.scan(files: [(url, "Codex")], now: now)
        expectEqual(history.days.first?.input, 100)
        expectEqual(history.days.first?.cacheRead, 50)
        expectEqual(history.days.first?.total, 180)
        history.scan(files: [(url, "Codex")], now: now)
        expectEqual(history.days.first?.total, 180)
    }

    func testCheckpointSurvivesRestartAndReadsOnlyAppendedRecords() throws {
        let url = try fixture(codex(100, 20, 0))
        var history = UsageHistory()
        history.scan(files: [(url, "Codex")], now: now)
        history = try JSONDecoder().decode(UsageHistory.self, from: JSONEncoder().encode(history))
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd(); try handle.write(contentsOf: Data(codex(150, 40, 0).utf8)); try handle.close()
        history.scan(files: [(url, "Codex")], now: now)
        expectEqual(history.days.first?.total, 190)
    }

    func testClaudeStreamingAndCopiedLogsDeduplicateByMessageID() throws {
        let first = try fixture(claude(output: 5) + claude(output: 8))
        let second = try fixture(claude(output: 8))
        var history = UsageHistory()
        history.scan(files: [(first, "Claude"), (second, "Claude")], now: now)
        expectEqual(history.days.first?.input, 10)
        expectEqual(history.days.first?.output, 8)
        expectEqual(history.days.first?.total, 68)
    }

    func testPartialLineWaitsForNewlineAndScanBudgetResumes() throws {
        let line = codex(100, 20, 0)
        let url = try fixture(line + String(line.dropLast()))
        var history = UsageHistory()
        history.scan(files: [(url, "Codex")], now: now, budget: 30)
        expectTrue(history.incomplete)
        expectTrue(history.days.isEmpty)
        history.scan(files: [(url, "Codex")], now: now)
        expectEqual(history.days.first?.total, 120)
        expectTrue(history.incomplete)
    }

    func testCodexCounterResetStartsNewEpoch() throws {
        let url = try fixture(codex(100, 20, 0) + codex(10, 5, 0))
        var history = UsageHistory()
        history.scan(files: [(url, "Codex")], now: now)
        expectEqual(history.days.first?.total, 135)
    }

    func testHistoryCheckpointNeverContainsTranscriptText() throws {
        let url = try fixture(claude() + "{\"type\":\"user\",\"message\":\"PRIVATE_PROMPT\"}\n")
        var history = UsageHistory()
        history.scan(files: [(url, "Claude")], now: now)
        let state = String(decoding: try JSONEncoder().encode(history), as: UTF8.self)
        expectFalse(state.contains("PRIVATE_PROMPT"))
        expectFalse(state.contains("accessToken"))
    }

    func testSummaryRejectsOversizeAndInvalidCounters() throws {
        let url = try fixture(String(repeating: "x", count: UsageSnapshot.maximumBytes + 1))
        expectThrows(try UsageSnapshot.read(from: url))
        let summary = UsageSnapshot(providers: [], history: [.init(day: "2026-12-15", provider: "Codex", input: -1)], historyNote: "fixture")
        try JSONEncoder().encode(summary).write(to: url)
        expectThrows(try UsageSnapshot.read(from: url))
    }
}


private func expectEqual<T: Equatable>(_ a: T, _ b: T, file: StaticString = #file, line: UInt = #line) {
    precondition(a == b, "Expected \(a) == \(b)", file: file, line: line)
}
private func expectTrue(_ value: Bool, file: StaticString = #file, line: UInt = #line) {
    precondition(value, "Expected true", file: file, line: line)
}
private func expectFalse(_ value: Bool, file: StaticString = #file, line: UInt = #line) {
    precondition(!value, "Expected false", file: file, line: line)
}
private func expectNotNil<T>(_ value: T?, file: StaticString = #file, line: UInt = #line) {
    precondition(value != nil, "Expected non-nil", file: file, line: line)
}
private func expectThrows<T>(_ expression: @autoclosure () throws -> T, file: StaticString = #file, line: UInt = #line) {
    do { _ = try expression() } catch { return }
    preconditionFailure("Expected an error", file: file, line: line)
}

@main
struct Checks {
    static func main() throws {
        let tests = UsageTests()
        try tests.testCodexUsesReportedWindowLengthsAndNeverInventsMissingQuota()
        try tests.testRejectsBooleanStringAndOutOfRangePercentages()
        try tests.testClaudeMissingSessionStillShowsWeeklyAndFractionalReset()
        try tests.testCodexCumulativeTotalsAndCacheAreNotDoubleCounted()
        try tests.testCheckpointSurvivesRestartAndReadsOnlyAppendedRecords()
        try tests.testClaudeStreamingAndCopiedLogsDeduplicateByMessageID()
        try tests.testPartialLineWaitsForNewlineAndScanBudgetResumes()
        try tests.testCodexCounterResetStartsNewEpoch()
        try tests.testHistoryCheckpointNeverContainsTranscriptText()
        try tests.testSummaryRejectsOversizeAndInvalidCounters()
        print("10 usage regression checks passed.")
    }
}
