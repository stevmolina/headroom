import Foundation
import Observation
import SwiftUI

/// One quota bar: a provider (or Antigravity quota group) and one of its limits.
struct LimitRow: Identifiable, Hashable {
    var id: String
    var metric: String
    var remaining: Double
    var used: Double
    var resetsAt: Date?
    var runsOutIn: TimeInterval?
    /// Percent of the window's time still to come: where the bar would end at an even pace.
    var pace: Double?
    /// Raw label from tokscale ("5h", "Session", "Weekly"), for the window length.
    var rawLabel: String = ""
    /// Which account this row belongs to, when the provider has more than one.
    var accountLabel: String? = nil
    /// Free resets on the account this row belongs to.
    var freeResets: Int = 0

    /// The run-out time worth a warning: within a day, or once the limit is low.
    /// "Runs out in 4d" on a healthy weekly limit is noise.
    var warning: TimeInterval? {
        guard let runsOutIn, runsOutIn < 24 * 3600 || Level(remaining: remaining) != .normal else { return nil }
        return runsOutIn
    }

    /// Left less than the even-pace share: spending faster than the window allows.
    var behindPace: Bool { pace.map { remaining < $0 - 2 } ?? false }
}

/// One account (or one Antigravity quota group) under a provider.
struct AccountGroup: Identifiable, Hashable {
    var id: String
    /// Email when tokscale reports one, else the quota-group label or id.
    var label: String?
    var plan: String?
    var rows: [LimitRow]
    var freeResets: Int = 0
    /// Antigravity's cards are quota groups, not signed-in accounts.
    var isQuotaGroup: Bool = false

    var lowest: Double { rows.map(\.remaining).min() ?? 100 }
}

/// One tile per provider, however many accounts it has. `rows` is the
/// summary shown collapsed: for each limit, the account with least left.
struct LimitGroup: Identifiable, Hashable {
    var id: String
    var provider: String
    var accounts: [AccountGroup]
    var rows: [LimitRow]

    var title: String { provider }
    var isMultiAccount: Bool { accounts.count > 1 }
    /// "accounts" for signed-in accounts, "groups" for quota groups.
    var accountsNoun: String { accounts.allSatisfy(\.isQuotaGroup) ? "groups" : "accounts" }
    /// The plan when every account shares one, else nil (each shows its own).
    var plan: String? {
        let plans = Set(accounts.compactMap(\.plan))
        return plans.count == 1 ? plans.first : nil
    }
    var freeResets: Int { accounts.reduce(0) { $0 + $1.freeResets } }
    var lowest: Double { rows.map(\.remaining).min() ?? 100 }

    /// For each limit, in first-seen order, the row with the least left.
    static func summaryRows(_ accounts: [AccountGroup]) -> [LimitRow] {
        var order: [String] = []
        var worst: [String: LimitRow] = [:]
        for account in accounts {
            for row in account.rows {
                let key = row.rawLabel.lowercased()
                if worst[key] == nil { order.append(key); worst[key] = row }
                else if row.remaining < worst[key]!.remaining { worst[key] = row }
            }
        }
        return order.compactMap { worst[$0] }
    }
}

/// Cards grouped by provider, first-seen order kept. Pure, so it is testable.
enum ProviderGrouping {
    static func byProvider(_ cards: [ProviderUsage]) -> [(provider: String, cards: [ProviderUsage])] {
        var order: [String] = []
        var by: [String: [ProviderUsage]] = [:]
        var display: [String: String] = [:]
        for card in cards {
            let key = card.provider.lowercased()
            if by[key] == nil { order.append(key); display[key] = card.provider }
            by[key, default: []].append(card)
        }
        return order.map { (provider: display[$0]!, cards: by[$0]!) }
    }

    /// Who a card belongs to: email first, then quota-group label or id.
    static func accountLabel(for card: ProviderUsage) -> String? {
        if let email = card.email, !email.isEmpty { return email }
        if let label = card.account?.label, !label.isEmpty { return label }
        if let id = card.account?.id, !id.isEmpty { return id }
        return nil
    }
}

enum Level {
    case normal, low, critical

    init(remaining: Double) {
        if remaining < 5 { self = .critical } else if remaining < 20 { self = .low } else { self = .normal }
    }
}

/// Keeps the latest tokscale readings, refreshes them off the main thread and
/// persists them so a relaunch shows the last numbers immediately.
@MainActor
@Observable
final class UsageStore {
    // Latest readings
    private(set) var usage: [ProviderUsage] = []
    private var sessionsSnapshot: [SessionRow] = []

    /// Today's sessions. A snapshot from an earlier day (a restored cache, or
    /// the app running past midnight) shows as empty until the next refresh.
    var sessions: [SessionRow] {
        guard let at = sessionsFetchedAt, Calendar.current.isDate(at, inSameDayAs: now) else { return [] }
        return sessionsSnapshot
    }
    private(set) var week: [GraphDay] = []

    private(set) var usageFetchedAt: Date?
    private(set) var sessionsFetchedAt: Date?
    private(set) var weekFetchedAt: Date?

    /// Providers that are set up but gave no reading, with what to do.
    private(set) var problems: [ProviderProblem] = []
    /// The last Muse reading; Muse is asked at most every three minutes.
    private var museResult: Result<ProviderUsage, ProviderProblem>?
    private var museFetchedAt: Date?
    /// The last OpenCode Go reading; asked at most every three minutes.
    private var opencodeResult: Result<ProviderUsage, ProviderProblem>?
    private var opencodeFetchedAt: Date?
    /// Each provider's last cards and when they came, to ride out one failed poll.
    private var lastGood: [String: (cards: [ProviderUsage], at: Date)] = [:]

    private(set) var isRefreshingUsage = false
    private(set) var isRefreshingSessions = false
    private(set) var usageError: String?
    private(set) var activityError: String?
    /// The error to show under the panel, newest source first.
    var lastError: String? { usageError ?? activityError }
    private(set) var tokscalePath: String?

    /// Ticks every few seconds so "updated 40s ago" and elapsed times stay live.
    private(set) var now = Date()

    var hiddenProviders: Set<String> {
        didSet { UserDefaults.standard.set(Array(hiddenProviders), forKey: "hiddenProviders") }
    }

    var tokscaleOverride: String {
        didSet {
            UserDefaults.standard.set(tokscaleOverride, forKey: "tokscalePath")
            resolveTokscale()
        }
    }

    private var tokscale: Tokscale?
    private var history = QuotaHistory()
    private var timers: [Timer] = []

    init() {
        hiddenProviders = Set(UserDefaults.standard.stringArray(forKey: "hiddenProviders") ?? [])
        tokscaleOverride = UserDefaults.standard.string(forKey: "tokscalePath") ?? ""
        resolveTokscale()
        loadCache()
        history = QuotaHistory.load()
    }

    func start() {
        guard timers.isEmpty else { return }
        refreshUsage()
        refreshActivity()
        timers.append(Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
            Task { @MainActor in self.refreshUsage() }
        })
        timers.append(Timer.scheduledTimer(withTimeInterval: 180, repeats: true) { _ in
            Task { @MainActor in self.refreshActivity() }
        })
        timers.append(Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in
            Task { @MainActor in self.now = Date() }
        })
    }

    /// Called when the panel opens: quota always, activity when it is stale.
    func panelOpened() {
        now = Date()
        refreshUsage()
        if (sessionsFetchedAt.map { now.timeIntervalSince($0) } ?? .infinity) > 30 {
            refreshActivity()
        }
    }

    func refreshAll() {
        refreshUsage()
        refreshActivity()
    }

    private func resolveTokscale() {
        tokscale = Tokscale.locate(override: tokscaleOverride)
        tokscalePath = tokscale?.executable.path
    }

    // MARK: - Refresh

    func refreshUsage() {
        guard !isRefreshingUsage else { return }
        if tokscale == nil { resolveTokscale() }  // installed after launch
        guard let tokscale else { usageError = Tokscale.Failure.notFound.errorDescription; return }
        isRefreshingUsage = true
        Task {
            defer { isRefreshingUsage = false }
            do {
                let askMuse = (museFetchedAt.map { Date().timeIntervalSince($0) } ?? .infinity) > 170
                let museTask: Task<Result<ProviderUsage, ProviderProblem>?, Never>? =
                    askMuse ? Task.detached { await Muse.read() } : nil
                let askOpenCode = (opencodeFetchedAt.map { Date().timeIntervalSince($0) } ?? .infinity) > 170
                let opencodeTask: Task<Result<ProviderUsage, ProviderProblem>?, Never>? =
                    askOpenCode ? Task.detached { await OpenCode.read() } : nil
                // Muse and OpenCode have their own CLIs. A slow or failed tokscale
                // must not drop their readings, so tokscale failing is not fatal here.
                var tokscaleFailure: Error?
                let reading: (cards: [ProviderUsage], problems: [ProviderProblem])
                do { reading = try await tokscale.usage() } catch {
                    tokscaleFailure = error
                    reading = ([], [])
                }
                if let museTask {
                    museResult = await museTask.value
                    museFetchedAt = Date()
                }
                if let opencodeTask {
                    opencodeResult = await opencodeTask.value
                    opencodeFetchedAt = Date()
                }
                var fresh = reading.cards
                var found = reading.problems
                if let tokscaleFailure {
                    usageError = tokscaleFailure.localizedDescription
                    // Keep tokscale's providers as they were; only Muse and OpenCode are new.
                    let have = Set(fresh.map(\.provider))
                    fresh += usage.filter { !have.contains($0.provider) }
                }
                for extra in [museResult, opencodeResult] {
                    switch extra {
                    case .success(let card): fresh.append(card)
                    case .failure(let problem): found.append(problem)
                    case nil: break
                    }
                }
                let at = Date()
                let succeeded = fresh
                // One failed poll (a slow reply, a busy lock) should not make a
                // provider vanish: keep its last cards for 15 minutes.
                for problem in found where !fresh.contains(where: { $0.provider == problem.provider }) {
                    if let kept = lastGood[problem.provider], at.timeIntervalSince(kept.at) < 15 * 60 {
                        fresh += kept.cards
                    }
                }
                found.removeAll { p in fresh.contains { $0.provider == p.provider } }
                for provider in Set(succeeded.map(\.provider)) {
                    lastGood[provider] = (succeeded.filter { $0.provider == provider }, at)
                }
                withAnimation(.smooth(duration: 0.6)) {
                    usage = fresh
                    problems = found
                    usageFetchedAt = at
                }
                history.record(fresh, at: at)
                history.save()
                if tokscaleFailure == nil { usageError = nil }
                saveCache()
            }
        }
    }

    func refreshActivity() {
        guard !isRefreshingSessions else { return }
        guard let tokscale else { return }
        isRefreshingSessions = true
        Task {
            defer { isRefreshingSessions = false }
            async let sessionsResult = capture { try await tokscale.sessionsToday() }
            async let weekResult = capture { try await tokscale.week() }
            let (s, w) = await (sessionsResult, weekResult)
            withAnimation(.smooth(duration: 0.6)) {
                if case .success(let report) = s {
                    sessionsSnapshot = report.sessions
                    sessionsFetchedAt = Date()
                }
                if case .success(let graph) = w {
                    week = graph.contributions
                    weekFetchedAt = Date()
                }
            }
            switch (s, w) {
            case (.failure(let e), _), (_, .failure(let e)): activityError = e.localizedDescription
            default: activityError = nil
            }
            saveCache()
        }
    }

    // MARK: - Derived: limits

    var limitGroups: [LimitGroup] {
        ProviderGrouping.byProvider(usage).map { entry in
            let rawLabels = entry.cards.map { ProviderGrouping.accountLabel(for: $0) }
            let accounts = entry.cards.enumerated().map { index, card -> AccountGroup in
                // Two accounts with no reported name still need told apart.
                var label = rawLabels[index]
                if entry.cards.count > 1, label == nil || rawLabels.filter({ $0 == label }).count > 1 {
                    label = label.map { "\($0) · \(index + 1)" } ?? "Account \(index + 1)"
                }
                let id = entry.provider.lowercased() + "/" + (card.account?.id ?? card.email ?? label ?? "\(index)")
                let resets = card.resetCredits?.availableCount ?? 0
                let rows = card.metrics.map { m -> LimitRow in
                    let rowId = id + "#" + m.label
                    return LimitRow(
                        id: rowId,
                        metric: displayMetric(m.label),
                        remaining: m.remainingPercent,
                        used: m.usedPercent,
                        resetsAt: m.resetsAt,
                        runsOutIn: forecast(rowId: rowId, metric: m),
                        pace: Burn.pace(label: m.label, resetsAt: m.resetsAt, now: now),
                        rawLabel: m.label,
                        accountLabel: label,
                        freeResets: resets
                    )
                }
                return AccountGroup(id: id, label: label, plan: card.plan, rows: rows, freeResets: resets,
                                    isQuotaGroup: card.email == nil && card.account?.label != nil)
            }
            return LimitGroup(id: entry.provider.lowercased(), provider: entry.provider,
                              accounts: accounts, rows: LimitGroup.summaryRows(accounts))
        }
    }

    /// Forecast made at the moment of the reading, then counted down with the
    /// clock, so it does not drift while no new reading arrives.
    private func forecast(rowId: String, metric m: ProviderUsage.Metric) -> TimeInterval? {
        let at = usageFetchedAt ?? now
        guard let out = Burn.runsOutIn(metricId: rowId, label: m.label, used: m.usedPercent,
                                       resetsAt: m.resetsAt, history: history, now: at) else { return nil }
        let left = out - now.timeIntervalSince(at)
        return left > 0 ? left : nil
    }

    /// Provider names that can be toggled in Settings.
    var providerNames: [String] {
        var seen: [String] = []
        for g in limitGroups where !seen.contains(g.title) { seen.append(g.title) }
        return seen
    }

    /// The limit closest to running out across visible providers, for the pill.
    var tightest: (group: LimitGroup, row: LimitRow)? {
        var best: (LimitGroup, LimitRow)?
        for g in limitGroups where !hiddenProviders.contains(g.title) {
            for r in g.rows where best == nil || r.remaining < best!.1.remaining {
                best = (g, r)
            }
        }
        return best.map { (group: $0.0, row: $0.1) }
    }

    private func displayMetric(_ label: String) -> String {
        switch label.lowercased() {
        case "5h": return "5 hour"
        case "weekly": return "Weekly"
        case "session": return "Session"
        default: return label.prefix(1).uppercased() + label.dropFirst()
        }
    }

    // MARK: - Derived: activity

    /// Sessions with a message in the last few minutes: agents working now.
    var liveSessions: [SessionRow] {
        sessions.filter { now.timeIntervalSince($0.lastActive) < 5 * 60 }
    }

    var today: GraphDay? {
        let key = Self.dayFormatter.string(from: now)
        return week.first { $0.date == key }
    }

    /// The graph entry for one calendar day, when tokscale reported any spend.
    func graphDay(on date: Date) -> GraphDay? { Self.graphDay(in: week, on: date) }

    static func graphDay(in week: [GraphDay], on date: Date) -> GraphDay? {
        let key = dayFormatter.string(from: date)
        return week.first { $0.date == key }
    }

    /// The last seven days, oldest first, with zero-cost days filled in.
    var weekSeries: [(date: Date, cost: Double)] {
        let cal = Calendar.current
        let byDate = Dictionary(week.map { ($0.date, $0.totals.cost) }, uniquingKeysWith: +)
        return (0..<7).reversed().compactMap { offset in
            guard let day = cal.date(byAdding: .day, value: -offset, to: cal.startOfDay(for: now)) else { return nil }
            return (day, byDate[Self.dayFormatter.string(from: day)] ?? 0)
        }
    }

    var topModelToday: (model: String, cost: Double)? {
        guard let today else { return nil }
        var costs: [String: Double] = [:]
        for c in today.clients { costs[c.modelId, default: 0] += c.cost }
        return costs.max { $0.value < $1.value }.map { ($0.key, $0.value) }
    }

    static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    // MARK: - Cache

    private struct Cache: Codable {
        var usage: [ProviderUsage]
        var usageFetchedAt: Date?
        var sessions: [SessionRow]
        var sessionsFetchedAt: Date?
        var week: [GraphDay]
        var weekFetchedAt: Date?
    }

    private static var cacheURL: URL { AppPaths.support.appendingPathComponent("cache.json") }

    private func saveCache() {
        let cache = Cache(usage: usage, usageFetchedAt: usageFetchedAt, sessions: sessionsSnapshot,
                          sessionsFetchedAt: sessionsFetchedAt, week: week, weekFetchedAt: weekFetchedAt)
        if let data = try? JSONEncoder().encode(cache) {
            try? data.write(to: Self.cacheURL, options: .atomic)
        }
    }

    private func loadCache() {
        guard let data = try? Data(contentsOf: Self.cacheURL),
              let cache = try? JSONDecoder().decode(Cache.self, from: data) else { return }
        usage = cache.usage
        usageFetchedAt = cache.usageFetchedAt
        // Seed the "last good" cards so a failed first poll after launch
        // keeps the saved numbers instead of dropping the provider.
        if let at = cache.usageFetchedAt {
            for provider in Set(cache.usage.map(\.provider)) {
                lastGood[provider] = (cache.usage.filter { $0.provider == provider }, at)
            }
        }
        sessionsSnapshot = cache.sessions
        sessionsFetchedAt = cache.sessionsFetchedAt
        week = cache.week
        weekFetchedAt = cache.weekFetchedAt
    }
}

enum AppPaths {
    static var support: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Headroom", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}

/// Runs a throwing async call and keeps its outcome, so two calls can run in parallel.
func capture<T>(_ body: () async throws -> T) async -> Result<T, Error> {
    do { return .success(try await body()) } catch { return .failure(error) }
}
