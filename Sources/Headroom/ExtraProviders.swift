import CryptoKit
import Foundation

/// A provider that is set up but gave no reading, and what to do about it.
struct ProviderProblem: Codable, Hashable, Identifiable, Error {
    var provider: String
    var message: String
    var missingMuseQuota: Bool? = nil
    var lastReadingAt: Date? = nil
    var quotaResetPassed: Bool? = nil

    var id: String { provider }

    /// The command that signs this provider in again.
    private var loginCommand: String {
        switch provider.lowercased() {
        case "cursor": return "cursor-agent login"
        case "opencode": return "opencode auth login"
        default: return "\(provider.lowercased()) login"
        }
    }

    /// What to do, in plain words. Known failures get one short line; anything
    /// else is cut to its first sentence. The full text stays in the tooltip.
    var fix: String {
        if missingMuseQuota == true {
            guard let lastReadingAt else { return "Muse returned no quota. Retrying…" }
            let time = lastReadingAt.formatted(date: .abbreviated, time: .shortened)
            let status = quotaResetPassed == true ? "Quota out of date" : "Quota refresh failed"
            return "\(status) · Last reading \(time) · Retrying…"
        }
        let m = message.lowercased()
        let signedOut = ["refresh token was rejected", "credentials not found", "needs_auth",
                         "not signed in", "not logged in", "log in", "sign in again",
                         "unauthorized", "http 401"]
        if signedOut.contains(where: m.contains) { return "Signed out. Run \(loginCommand) in a terminal." }
        if m.contains("403") || m.contains("forbidden") { return "Access denied. Your plan may not include usage data." }
        if m.contains("no parseable usage") || m.contains("was not recognized") || m.contains("unrecognized") {
            return "Its usage format changed. No reading for now."
        }
        if m.contains("timed out") || m.contains("timeout") { return "Did not answer in time. Retrying." }
        if m.contains("could not connect") || m.contains("offline") || m.contains("network") {
            return "Could not reach it. Check your connection."
        }
        return Self.brief(message)
    }

    /// The first sentence of a message, at most 90 characters.
    static func brief(_ text: String) -> String {
        let first = text.split(whereSeparator: { ";.\n".contains($0) }).first.map(String.init) ?? text
        let line = first.trimmingCharacters(in: .whitespaces)
        return line.count > 90 ? line.prefix(89) + "…" : line
    }

    /// The `TOKSCALE_DIAGNOSTICS [...]` line tokscale prints on stderr when
    /// asked. Only providers that gave no reading at all count; a provider
    /// showing cached numbers still has its card.
    static func parse(stderr: Data) -> [ProviderProblem] {
        let text = String(decoding: stderr, as: UTF8.self)
        guard let line = text.split(separator: "\n").last(where: { $0.hasPrefix("TOKSCALE_DIAGNOSTICS ") }),
              let data = line.dropFirst("TOKSCALE_DIAGNOSTICS ".count).data(using: .utf8),
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        var seen: [ProviderProblem] = []
        for item in list where (item["disposition"] as? String) == "skipped" {
            guard let provider = item["provider"] as? String, let message = item["message"] as? String else { continue }
            // Grok Bot is metered on the Cursor account and fails with it: one row is enough.
            if seen.contains(where: { $0.message == message }) { continue }
            seen.append(ProviderProblem(provider: provider, message: message))
        }
        return seen
    }
}

/// Muse (Meta's coding agent) reports its own allowance: `muse usage --json`.
enum Muse {
    static func locate() -> URL? {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let candidates = [ProcessInfo.processInfo.environment["HEADROOM_MUSE"],
                          "\(home)/.local/bin/muse", "/opt/homebrew/bin/muse", "/usr/local/bin/muse"]
        return candidates.compactMap { $0 }.first { fm.isExecutableFile(atPath: $0) }.map(URL.init(fileURLWithPath:))
    }

    private struct Report: Decodable {
        struct Window: Decodable { var usedPercent: Double; var resetsAtMs: Double? }
        struct Allowance: Decodable { var tier: String?; var window: Window?; var weekly: Window? }
        var allowance: Allowance?
        var reason: String?
        var hint: String?
    }

    /// The Muse card, or the reason there is none. Nil when Muse is not installed.
    static func read() async -> Result<ProviderUsage, ProviderProblem>? {
        guard let muse = locate() else { return nil }
        let result = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: Tokscale.runBlocking(muse, ["usage", "--json"], timeout: 30))
            }
        }
        switch result {
        case .failure(let error):
            return .failure(ProviderProblem(provider: "Muse", message: error.localizedDescription))
        case .success(let output):
            return decode(output.out)
        }
    }

    /// A single short turn can make Meta publish quota after a reset.
    static func recover() async {
        guard let muse = locate() else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .utility).async {
                defer { continuation.resume() }
                let workspace = FileManager.default.temporaryDirectory
                    .appendingPathComponent("headroom-muse-" + UUID().uuidString, isDirectory: true)
                guard (try? FileManager.default.createDirectory(
                    at: workspace, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]
                )) != nil else { return }
                defer { try? FileManager.default.removeItem(at: workspace) }
                let arguments = ["exec", "--provider", "meta", "--max-model-steps", "1",
                                 "--no-session-log", "--disable-shell", "--disable-write",
                                 "--disable-web-tools", "--disable-reminders",
                                 "--disable-request-user-input", "Reply with exactly OK."]
                _ = Tokscale.runBlocking(muse, arguments, timeout: 30, directory: workspace)
            }
        }
    }

    static func decode(_ data: Data) -> Result<ProviderUsage, ProviderProblem> {
        guard let report = try? JSONDecoder().decode(Report.self, from: data) else {
            return .failure(ProviderProblem(provider: "Muse", message: "Could not read muse usage"))
        }
        guard let allowance = report.allowance, allowance.window != nil || allowance.weekly != nil else {
            return .failure(ProviderProblem(provider: "Muse",
                                            message: report.hint ?? report.reason ?? "not signed in",
                                            missingMuseQuota: report.reason == "server_sent_no_usage"))
        }
        func metric(_ label: String, _ w: Report.Window?) -> ProviderUsage.Metric? {
            guard let w else { return nil }
            return .init(label: label, usedPercent: w.usedPercent, remainingPercent: max(0, 100 - w.usedPercent),
                         remainingLabel: nil,
                         resetsAt: w.resetsAtMs.map { Date(timeIntervalSince1970: $0 / 1000) })
        }
        let plan = allowance.tier.map {
            $0.replacingOccurrences(of: "Muse Code ", with: "").replacingOccurrences(of: " Usage", with: "")
        }
        return .success(ProviderUsage(provider: "Muse", plan: plan, account: nil,
                                      metrics: [metric("Window", allowance.window),
                                                metric("Weekly", allowance.weekly)].compactMap { $0 },
                                      resetCredits: nil))
    }
}

/// OpenCode Go reports rolling 5h, weekly and monthly quota via the local CLI API:
/// `opencode api GET /api/experimental/usage/limits`.
enum OpenCode {
    static func locate() -> URL? {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let candidates = [ProcessInfo.processInfo.environment["HEADROOM_OPENCODE"],
                          "\(home)/.opencode/bin/opencode", "\(home)/.local/bin/opencode",
                          "/opt/homebrew/bin/opencode", "/usr/local/bin/opencode"]
        return candidates.compactMap { $0 }.first { fm.isExecutableFile(atPath: $0) }.map(URL.init(fileURLWithPath:))
    }

    private struct Report: Decodable {
        struct Window: Decodable {
            var percent: Double
            var limited: Bool?
            var resetsAt: Double?
        }
        struct Go: Decodable {
            var rolling: Window?
            var weekly: Window?
            var monthly: Window?
        }
        struct Payload: Decodable {
            var go: Go?
        }
        var data: Payload?
        var error: String?
        var message: String?
    }

    static func decode(_ data: Data) -> Result<ProviderUsage, ProviderProblem>? {
        guard let report = try? JSONDecoder().decode(Report.self, from: data) else {
            return .failure(ProviderProblem(provider: "OpenCode", message: "Could not read opencode usage"))
        }
        guard let go = report.data?.go else {
            if let reason = report.message ?? report.error {
                return .failure(ProviderProblem(provider: "OpenCode", message: reason))
            }
            return nil
        }
        func metric(_ label: String, _ w: Report.Window?) -> ProviderUsage.Metric? {
            guard let w else { return nil }
            let used = min(100, max(0, w.percent))
            return .init(label: label, usedPercent: used, remainingPercent: max(0, 100 - used),
                         remainingLabel: nil,
                         resetsAt: w.resetsAt.map { Date(timeIntervalSince1970: $0 / 1000) })
        }
        let metrics = [metric("5h", go.rolling),
                       metric("Weekly", go.weekly),
                       metric("Monthly", go.monthly)].compactMap { $0 }
        guard !metrics.isEmpty else { return nil }
        return .success(ProviderUsage(provider: "OpenCode", plan: "Go", account: nil,
                                      metrics: metrics, resetCredits: nil))
    }

    /// The OpenCode card, or the reason there is none. Nil when OpenCode is not
    /// installed or has no Go quota.
    static func read() async -> Result<ProviderUsage, ProviderProblem>? {
        guard let opencode = locate() else { return nil }
        let result = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: Tokscale.runBlocking(opencode,
                                                                    ["api", "GET", "/api/experimental/usage/limits"],
                                                                    timeout: 30))
            }
        }
        switch result {
        case .failure(let error):
            return .failure(ProviderProblem(provider: "OpenCode", message: error.localizedDescription))
        case .success(let output):
            return decode(output.out)
        }
    }
}

/// Extra Claude accounts living in their own config dirs (`~/.claude_*`,
/// used through `CLAUDE_CONFIG_DIR`). tokscale only reads the default
/// `~/.claude`, so these never reach it. Each dir pairs with a keychain
/// item whose name carries the first 8 hex of the SHA-256 of the dir path;
/// its OAuth token reads the same usage API tokscale reads.
enum ClaudeExtraAccounts {
    /// Config dirs beyond the default one, with an account signed in.
    static func configDirs(home: String = FileManager.default.homeDirectoryForCurrentUser.path) -> [URL] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: home) else { return [] }
        return entries.sorted()
            .filter { $0.hasPrefix(".claude_") }
            .map { URL(fileURLWithPath: home + "/" + $0, isDirectory: true) }
            .filter { dir in
                var isDir: ObjCBool = false
                return fm.fileExists(atPath: dir.path, isDirectory: &isDir) && isDir.boolValue
                    && fm.fileExists(atPath: dir.appendingPathComponent(".claude.json").path)
            }
    }

    /// `Claude Code-credentials-<hash>` service name for one config dir.
    static func keychainService(forDir path: String) -> String {
        let digest = SHA256.hash(data: Data(path.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return "Claude Code-credentials-\(hex.prefix(8))"
    }

    /// The signed-in email in a config dir's `.claude.json`, default included.
    static func email(inDir dir: URL) -> String? {
        struct Config: Decodable {
            struct OAuth: Decodable { var emailAddress: String? }
            var oauthAccount: OAuth?
        }
        guard let data = try? Data(contentsOf: dir.appendingPathComponent(".claude.json")),
              let config = try? JSONDecoder().decode(Config.self, from: data) else { return nil }
        return config.oauthAccount?.emailAddress
    }

    /// The default account's email, to name the card tokscale already gives.
    static func defaultEmail(home: String = FileManager.default.homeDirectoryForCurrentUser.path) -> String? {
        struct Config: Decodable {
            struct OAuth: Decodable { var emailAddress: String? }
            var oauthAccount: OAuth?
        }
        let url = URL(fileURLWithPath: home + "/.claude.json")
        guard let data = try? Data(contentsOf: url),
              let config = try? JSONDecoder().decode(Config.self, from: data) else { return nil }
        return config.oauthAccount?.emailAddress
    }

    private struct Credentials: Decodable {
        struct OAuth: Decodable { var accessToken: String; var subscriptionType: String? }
        var claudeAiOauth: OAuth
    }

    private struct UsageReport: Decodable {
        struct Scope: Decodable {
            struct Model: Decodable { var display_name: String? }
            var model: Model?
        }
        struct Limit: Decodable {
            var kind: String
            var percent: Double
            var percent_precise: Double?
            var resets_at: String?
            var scope: Scope?
        }
        var limits: [Limit]?
    }

    /// Claude Code can refresh its own usage even when tokscale cannot read its credentials.
    static func cachedUsage(_ data: Data, now: Date = Date()) -> ProviderUsage? {
        guard let config = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let account = config["oauthAccount"] as? [String: Any],
              let id = account["accountUuid"] as? String, !id.isEmpty,
              let email = account["emailAddress"] as? String, !email.isEmpty,
              let cache = config["cachedUsageUtilization"] as? [String: Any],
              cache["accountUuid"] as? String == id,
              let ms = cache["fetchedAtMs"] as? Double,
              (0..<900).contains(now.timeIntervalSince1970 - ms / 1000),
              let usage = cache["utilization"] as? [String: Any],
              let report = try? JSONSerialization.data(withJSONObject: usage),
              var card = decode(report, email: email, plan: nil) else { return nil }
        card.metrics.removeAll { ($0.resetsAt ?? .distantFuture) <= now }
        return card.metrics.isEmpty ? nil : card
    }

    /// Usage JSON → one Claude card. Pure, so it is testable.
    static func decode(_ data: Data, email: String?, plan: String?) -> ProviderUsage? {
        guard let report = try? JSONDecoder().decode(UsageReport.self, from: data),
              let limits = report.limits, !limits.isEmpty else { return nil }
        let metrics = limits.compactMap { limit -> ProviderUsage.Metric? in
            let label: String
            switch limit.kind {
            case "session": label = "Session"
            case "weekly_all": label = "Weekly"
            case "weekly_scoped": label = limit.scope?.model?.display_name ?? "Weekly"
            default: return nil
            }
            let used = min(100, max(0, limit.percent_precise ?? limit.percent))
            return ProviderUsage.Metric(label: label, usedPercent: used,
                                        remainingPercent: 100 - used, remainingLabel: nil,
                                        resetsAt: limit.resets_at.flatMap(parseISODate))
        }
        guard !metrics.isEmpty else { return nil }
        return ProviderUsage(provider: "Claude", plan: plan, account: nil, email: email,
                             metrics: metrics, resetCredits: nil)
    }

    /// One extra account's card, or nil when its token or the API fails.
    static func read(dir: URL) async -> ProviderUsage? {
        let security = URL(fileURLWithPath: "/usr/bin/security")
        let result = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: Tokscale.runBlocking(
                    security, ["find-generic-password", "-s", keychainService(forDir: dir.path), "-w"], timeout: 15))
            }
        }
        guard case .success(let output) = result,
              let creds = try? JSONDecoder().decode(Credentials.self, from: output.out) else { return nil }
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/usage")!)
        request.setValue("Bearer \(creds.claudeAiOauth.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.timeoutInterval = 20
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        let plan = creds.claudeAiOauth.subscriptionType.map { $0.prefix(1).uppercased() + $0.dropFirst() }
        return decode(data, email: email(inDir: dir), plan: plan)
    }

    /// Every extra account's card.
    static func readAll() async -> [ProviderUsage] {
        var cards: [ProviderUsage] = []
        for dir in configDirs() {
            if let card = await read(dir: dir) {
                cards.append(card)
            } else if let data = try? Data(contentsOf: dir.appendingPathComponent(".claude.json")),
                      let card = cachedUsage(data) {
                cards.append(card)
            }
        }
        return cards
    }
}
