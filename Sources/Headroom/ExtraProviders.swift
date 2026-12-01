import Foundation

/// A provider that is set up but gave no reading, and what to do about it.
struct ProviderProblem: Codable, Hashable, Identifiable, Error {
    var provider: String
    var message: String

    var id: String { provider }

    /// What to do, in plain words, for the failures we know.
    var fix: String {
        let m = message.lowercased()
        if m.contains("refresh token was rejected") || m.contains("credentials not found") {
            return "Signed out. Run cursor-agent login in a terminal."
        }
        if m.contains("no parseable usage") { return "Its usage format changed. No reading for now." }
        if m.contains("not signed in") || m.contains("not logged in") || m.contains("log in") {
            let cmd = provider.lowercased() == "opencode" ? "opencode auth login" : "\(provider.lowercased()) login"
            return "Signed out. Run \(cmd) in a terminal."
        }
        if m.contains("timed out") { return "Did not answer in time. Retrying." }
        return message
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
            guard let report = try? JSONDecoder().decode(Report.self, from: output.out) else {
                return .failure(ProviderProblem(provider: "Muse", message: "Could not read muse usage"))
            }
            guard let allowance = report.allowance, allowance.window != nil || allowance.weekly != nil else {
                return .failure(ProviderProblem(provider: "Muse",
                                                message: report.hint ?? report.reason ?? "not signed in"))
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
