import Foundation
import Security
import LocalAuthentication
import UsageCore

enum CollectorError: Error { case unavailable, credentialsUnavailable, keychainUnavailable, unauthorized, rateLimited, responseTooLarge }

// The collector is deliberately outside the app sandbox. No secrets are written
// into the shared summary and no CLI/LLM session is launched to measure usage.
func smallFile(_ url: URL, limit: Int = 1_048_576) throws -> Data {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    let data = try handle.read(upToCount: limit + 1) ?? Data()
    guard data.count <= limit else { throw CollectorError.responseTooLarge }
    return data
}

func object(_ data: Data) throws -> [String: Any] {
    guard let value = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw CollectorError.unavailable }
    return value
}

func claudeCredentials(home: URL, allowPrompt: Bool) throws -> [String: Any] {
    let file = home.appendingPathComponent(".claude/.credentials.json")
    if let data = try? smallFile(file), let value = try? object(data), value["claudeAiOauth"] != nil { return value }
    var query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "Claude Code-credentials",
        kSecReturnData as String: true,
        kSecMatchLimit as String: kSecMatchLimitOne
    ]
    let authentication = LAContext()
    authentication.interactionNotAllowed = !allowPrompt
    query[kSecUseAuthenticationContext as String] = authentication
    var result: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else {
        throw CollectorError.keychainUnavailable
    }
    return try object(data)
}

final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

func fetch(_ url: URL, token: String, headers: [String: String] = [:]) async throws -> Data {
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = 15
    config.timeoutIntervalForResource = 20
    config.httpShouldSetCookies = false
    config.urlCache = nil
    let session = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    var request = URLRequest(url: url)
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
    let (bytes, response) = try await session.bytes(for: request)
    guard let response = response as? HTTPURLResponse else { throw CollectorError.unavailable }
    switch response.statusCode {
    case 200: break
    case 401, 403: throw CollectorError.unauthorized
    case 429: throw CollectorError.rateLimited
    default: throw CollectorError.unavailable
    }
    var data = Data()
    for try await byte in bytes {
        guard data.count < 262_144 else { throw CollectorError.responseTooLarge }
        data.append(byte)
    }
    return data
}

func quota(provider: String, home: URL, allowPrompt: Bool) async -> ProviderUsage {
    do {
        let windows: [UsageWindow]
        if provider == "Codex" {
            guard let authData = try? smallFile(home.appendingPathComponent(".codex/auth.json")),
                  let auth = try? object(authData) else { throw CollectorError.credentialsUnavailable }
            guard let tokens = auth["tokens"] as? [String: Any], let token = tokens["access_token"] as? String,
                  !token.isEmpty else { throw CollectorError.credentialsUnavailable }
            var headers: [String: String] = [:]
            if let account = tokens["account_id"] as? String { headers["ChatGPT-Account-Id"] = account }
            let data = try await fetch(URL(string: "https://chatgpt.com/backend-api/wham/usage")!, token: token, headers: headers)
            windows = try QuotaParser.codex(data)
        } else {
            let credentials = try claudeCredentials(home: home, allowPrompt: allowPrompt)
            guard let oauth = credentials["claudeAiOauth"] as? [String: Any],
                  let token = oauth["accessToken"] as? String, !token.isEmpty else { throw CollectorError.credentialsUnavailable }
            let data = try await fetch(URL(string: "https://api.anthropic.com/api/oauth/usage")!, token: token,
                                       headers: ["anthropic-beta": "oauth-2025-04-20"])
            windows = try QuotaParser.claude(data)
        }
        return .init(name: provider, windows: windows,
                     error: windows.isEmpty ? "This account did not report quota windows." : nil)
    } catch CollectorError.credentialsUnavailable {
        return .init(name: provider, error: "No readable default CLI subscription login. Sign in with your subscription in \(provider == "Codex" ? "Codex" : "Claude Code").")
    } catch CollectorError.keychainUnavailable {
        return .init(name: provider, error: "Claude credentials are unavailable. Run collector manually with --allow-keychain-prompt, or check Claude Code sign-in.")
    } catch CollectorError.unauthorized {
        return .init(name: provider, error: "Sign in again in \(provider == "Codex" ? "Codex" : "Claude Code"); usage access was rejected.")
    } catch CollectorError.rateLimited {
        return .init(name: provider, error: "Usage service is rate limited. Retry later.")
    } catch is URLError {
        return .init(name: provider, error: "Could not reach the usage service. Check network access and retry later.")
    } catch {
        // Never print localized server errors, tokens, credentials or response bodies.
        return .init(name: provider, error: "Usage unavailable. Check CLI sign-in, Keychain access and network.")
    }
}

func recentFiles(home: URL, now: Date) -> ([(URL, String)], Bool) {
    var files: [(URL, String, Date)] = []
    var partial = false
    let cutoff = now.addingTimeInterval(-30 * 86400)
    for (directory, provider) in [(".codex/sessions", "Codex"), (".codex/archived_sessions", "Codex"), (".claude/projects", "Claude")] {
        let root = home.appendingPathComponent(directory)
        guard let enumerator = FileManager.default.enumerator(at: root,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles], errorHandler: { _, _ in partial = true; return true }) else { continue }
        var visited = 0
        for case let url as URL in enumerator {
            visited += 1
            if visited > 20_000 { partial = true; break }
            guard url.pathExtension == "jsonl", let values = try? url.resourceValues(forKeys:
                [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey]),
                values.isRegularFile == true, values.isSymbolicLink != true,
                let modified = values.contentModificationDate, modified >= cutoff else { continue }
            files.append((url, provider, modified))
            if files.count > 256 {
                partial = true
                // Keep discovery memory bounded too, not only the later scan.
                files.sort { ($0.2, $0.0.path) > ($1.2, $1.0.path) }
                files.removeLast()
            }
        }
    }
    // Stable ordering prevents a busy new session starving unfinished old files.
    files.sort { ($0.2, $0.0.path) < ($1.2, $1.0.path) }
    return (files.prefix(256).map { ($0.0, $0.1) }, partial)
}

@main
struct Main {
    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        if args.contains("--help") || !args.contains("--output") {
            print("notch-usage --output /absolute/path/usage.json [--allow-keychain-prompt] [--demo]\nWrites quota/reset times and a bounded 30-day local token history. No credentials are exported.")
            return
        }
        guard let i = args.firstIndex(of: "--output"), args.indices.contains(i + 1), args[i + 1].hasPrefix("/") else {
            fputs("--output needs an absolute file path.\n", stderr); exit(2)
        }
        let output = URL(fileURLWithPath: args[i + 1])
        do {
            try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            let snapshot: UsageSnapshot
            if args.contains("--demo") {
                snapshot = .init(providers: ["Codex", "Claude"].map { .init(name: $0, windows: [
                    UsageWindow(title: "5h", usedPercent: 23, resetsAt: Date().addingTimeInterval(7200))!,
                    UsageWindow(title: "7d", usedPercent: 51, resetsAt: Date().addingTimeInterval(172800))!
                ]) }, history: [.init(day: UsageHistory.day(Date()), provider: "Codex", input: 12000, output: 3000)],
                historyNote: "Demo data — not your account usage.")
            } else {
                let home = FileManager.default.homeDirectoryForCurrentUser
                let stateURL = output.deletingLastPathComponent().appendingPathComponent("history-state.json")
                let lockURL = output.deletingLastPathComponent().appendingPathComponent("collector.lock")
                let fd = open(lockURL.path, O_CREAT | O_RDWR, 0o600)
                guard fd >= 0 else { throw CollectorError.unavailable }
                defer { close(fd) }
                guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { print("Collector already running."); return }
                var history = (try? JSONDecoder().decode(UsageHistory.self, from: smallFile(stateURL, limit: 16 * 1024 * 1024))) ?? UsageHistory()
                let (files, partial) = recentFiles(home: home, now: Date())
                history.scan(files: files)
                // Requests are sequential: bounded transient RAM and no retry storm.
                let codex = await quota(provider: "Codex", home: home, allowPrompt: false)
                let claude = await quota(provider: "Claude", home: home, allowPrompt: args.contains("--allow-keychain-prompt"))
                let note = "Local CLI tokens, UTC days; includes cache traffic. Not subscription billing or team-wide usage."
                    + ((partial || history.incomplete) ? " Partial scan; run again to continue. Large/old logs may be omitted." : "")
                snapshot = .init(providers: [codex, claude], history: history.days, historyNote: note)
                try JSONEncoder().encode(history).write(to: stateURL, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: stateURL.path)
            }
            try JSONEncoder().encode(snapshot).write(to: output, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: output.path)
            print("Updated usage summary: \(output.path)")
        } catch { fputs("Could not write usage summary. Check output directory permissions.\n", stderr); exit(1) }
    }
}
