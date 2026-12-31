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

    /// The run-out time worth a warning: within a day, or once the limit is low.
    /// "Runs out in 4d" on a healthy weekly limit is noise.
    var warning: TimeInterval? {
        guard let runsOutIn, runsOutIn < 24 * 3600 || Level(remaining: remaining) != .normal else { return nil }
        return runsOutIn
    }

    /// Left less than the even-pace share: spending faster than the window allows.
    var behindPace: Bool { pace.map { remaining < $0 - 2 } ?? false }
}

/// A provider block in the Limits section: one card from tokscale, so one
/// signed-in account (or one Antigravity quota group).
struct LimitGroup: Identifiable, Hashable {
    var id: String
    var provider: String
    var group: String?
    var plan: String?
    /// The signed-in account's email, when tokscale reports one.
    var email: String? = nil
    var rows: [LimitRow]
    /// Free full resets the provider has granted (Codex), when any.
    var freeResets: Int = 0
    /// Why this account has no numbers right now, when it has none.
    var notice: String? = nil

    var title: String {
        guard let group else { return provider }
        return "\(provider) · \(group)"
    }

    /// Who this card belongs to: email first, then the quota-group label.
    var accountLabel: String? {
        if let email, !email.isEmpty { return email }
        return group
    }

    /// Antigravity's cards are quota groups, not signed-in accounts.
    var isQuotaGroup: Bool { email == nil && group != nil }

    var lowest: Double { rows.map(\.remaining).min() ?? 100 }

    /// For each limit, in first-seen order, the row with the least left
    /// across a provider's accounts: the collapsed tile's summary.
    static func summaryRows(_ accounts: [LimitGroup]) -> [LimitRow] {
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
    private var otherUsage: [ProviderUsage] = []
    var usage: [ProviderUsage] {
        var cards = otherUsage
        if let museUsage {
            let index = cards.firstIndex { $0.provider == "OpenCode" } ?? cards.endIndex
            cards.insert(museUsage, at: index)
        }
        return cards
    }
    private var sessionsSnapshot: [SessionRow] = []

    /// Today's sessions. A snapshot from an earlier day (a restored cache, or
    /// the app running past midnight) shows as empty until the next refresh.
    var sessions: [SessionRow] {
        guard let at = sessionsFetchedAt, Calendar.current.isDate(at, inSameDayAs: now) else { return [] }
        return sessionsSnapshot
    }
    private(set) var week: [GraphDay] = []
    private(set) var month: [GraphDay] = []
    private(set) var monthFetchedAt: Date?
    private var monthAttemptedAt: Date?
    private(set) var isRefreshingMonth = false
    private(set) var weekSessions: [SessionRow] = []
    private(set) var weekSessionsFetchedAt: Date?
    private var weekSessionsAttemptedAt: Date?
    private(set) var isRefreshingWeekSessions = false

    private(set) var usageFetchedAt: Date?
    private(set) var sessionsFetchedAt: Date?
    private(set) var weekFetchedAt: Date?

    /// Providers that are set up but gave no reading, with what to do.
    private var otherProblems: [ProviderProblem] = []
    var problems: [ProviderProblem] { otherProblems + [museProblem].compactMap { $0 } }

    private var museUsage: ProviderUsage?
    private var museReadingAt: Date?
    private var museAttemptedAt: Date?
    private var museFailure: ProviderProblem?
    private var museRefreshPending = false
    private(set) var isRefreshingMuse = false
    private(set) var isRecoveringMuse = false
    var canRecoverMuse: Bool { museFailure?.missingMuseQuota == true && !isRefreshingMuse }

    private func latestMuseReset(at date: Date) -> Date? {
        museUsage?.metrics.compactMap(\.resetsAt).filter { $0 <= date }.max()
    }

    var museProblem: ProviderProblem? {
        let expired = latestMuseReset(at: now) != nil
        guard var problem = museFailure ?? (expired ? ProviderProblem(
            provider: "Muse", message: "Waiting for new quota after the reset", missingMuseQuota: true
        ) : nil) else { return nil }
        problem.lastReadingAt = museReadingAt
        problem.quotaResetPassed = expired
        return problem
    }
    /// The last OpenCode Go reading; asked at most every three minutes.
    private var opencodeResult: Result<ProviderUsage, ProviderProblem>?
    private var opencodeFetchedAt: Date?
    /// Extra Claude accounts (`~/.claude_*` config dirs); asked at most
    /// every three minutes, like the other direct readers.
    private var claudeExtraCards: [ProviderUsage] = []
    private var claudeExtraFetchedAt: Date?
    /// Each provider's last cards and when they came, to ride out one failed poll.
    private var lastGood: [String: (cards: [ProviderUsage], at: Date)] = [:]

    /// The last Antigravity sync result, and when a sync was last tried.
    /// The IDE side of Antigravity spend exists only in tokscale's sync
    /// cache, so graph reads sync first (at most every ten minutes).
    private(set) var antigravitySync: AntigravitySync?
    private var antigravitySyncAttemptedAt: Date?
    private var antigravitySyncTask: Task<AntigravitySync?, Never>?

    /// Set when the Antigravity app is installed but a sync found no language
    /// server and no cached sessions, so its IDE spend is missing. Without the
    /// app there is nothing to open, and the row is complete (CLI plus T3).
    var antigravityNotice: String? {
        guard Self.antigravityAppInstalled, let antigravitySync, antigravitySync.detectedConnections == 0,
              antigravitySync.cachedSessions == 0 else { return nil }
        return "Antigravity app spend is missing: no language server found. Open Antigravity, then refresh."
    }

    private static let antigravityAppInstalled: Bool = {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        return ["/Applications/Antigravity.app", "\(home)/Applications/Antigravity.app"].contains { fm.fileExists(atPath: $0) }
    }()

    private var isRefreshingOtherUsage = false
    var isRefreshingUsage: Bool { isRefreshingOtherUsage || isRefreshingMuse }
    private(set) var isRefreshingSessions = false
    private(set) var usageError: String?
    private(set) var activityError: String?
    /// The error to show under the panel, newest source first.
    var lastError: String? { usageError ?? activityError }
    private(set) var tokscalePath: String?

    /// Ticks every few seconds so "updated 40s ago" and elapsed times stay live.
    private(set) var now = Date()

    var hiddenProviders: Set<String> {
        didSet { defaults.set(Array(hiddenProviders), forKey: "hiddenProviders") }
    }

    var tokscaleOverride: String {
        didSet {
            defaults.set(tokscaleOverride, forKey: "tokscalePath")
            resolveTokscale()
        }
    }

    var automaticallyRecoverMuse: Bool {
        didSet { defaults.set(automaticallyRecoverMuse, forKey: "automaticallyRecoverMuse") }
    }

    private let defaults: UserDefaults
    private let support: URL
    private var tokscale: Tokscale?
    private var history = QuotaHistory()
    private var timers: [Timer] = []

    init(support: URL = AppPaths.support, defaults: UserDefaults = .standard) {
        self.support = support
        self.defaults = defaults
        hiddenProviders = Set(defaults.stringArray(forKey: "hiddenProviders") ?? [])
        tokscaleOverride = defaults.string(forKey: "tokscalePath") ?? ""
        automaticallyRecoverMuse = defaults.bool(forKey: "automaticallyRecoverMuse")
        resolveTokscale()
        loadCache()
        history = QuotaHistory.load(from: support)
    }

    private var panelIsOpen = false
    private var usageAttemptedAt: Date?
    private var activityAttemptedAt: Date?
    private var pendingUsage = false
    private var pendingActivity = false

    func start() {
        guard timers.isEmpty else { return }
        refreshUsage()
        refreshActivity()
        timers.append(Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in
            Task { @MainActor in self.tick() }
        })
    }

    private func tick() {
        now = Date()
        if RefreshSchedule.due(last: usageAttemptedAt, now: now, interval: panelIsOpen ? 60 : 300) { refreshUsage() }
        if RefreshSchedule.due(last: activityAttemptedAt, now: now, interval: panelIsOpen ? 300 : 1800) { refreshActivity() }
    }

    func panelOpened() {
        panelIsOpen = true
        now = Date()
        if RefreshSchedule.due(last: usageFetchedAt, now: now, interval: 60) { refreshUsage() }
        if RefreshSchedule.due(last: sessionsFetchedAt, now: now, interval: 120) { refreshActivity() }
    }

    func panelClosed() { panelIsOpen = false }

    func refreshAll() {
        // Muse reads sit outside the tokscale gate, so they never wait for a scan.
        if isRefreshingOtherUsage { pendingUsage = true; refreshMuse(force: true) } else { refreshUsage(forceMuse: true) }
        if isRefreshingSessions { pendingActivity = true } else { refreshActivity(forceWeekSessions: true) }
    }

    private func resolveTokscale() {
        tokscale = Tokscale.locate(override: tokscaleOverride)
        tokscalePath = tokscale?.executable.path
    }

    // MARK: - Refresh

    func recoverMuseQuota() {
        guard canRecoverMuse else { return }
        refreshMuse(force: true, recover: true)
    }

    private func refreshMuse(force: Bool = false, recover: Bool = false) {
        if isRefreshingMuse {
            museRefreshPending = museRefreshPending || force
            return
        }
        let at = Date()
        let interval: TimeInterval = museFailure?.missingMuseQuota == true ? 30 : 170
        let justReset = latestMuseReset(at: at).map { $0 > (museAttemptedAt ?? .distantPast) } ?? false
        guard force || justReset || at.timeIntervalSince(museAttemptedAt ?? .distantPast) >= interval else { return }
        isRefreshingMuse = true
        Task {
            defer {
                isRefreshingMuse = false
                isRecoveringMuse = false
                let pending = museRefreshPending
                museRefreshPending = false
                if pending { refreshMuse(force: true) }
            }
            var result = await Muse.read()
            let checkedAt = Date()
            let reset = latestMuseReset(at: checkedAt)
            let lastRecovery = defaults.object(forKey: "museRecoveryReset") as? Date ?? .distantPast
            let autoRecover = automaticallyRecoverMuse && (reset.map { $0 > lastRecovery } ?? false)
            if case .failure(let problem) = result, problem.missingMuseQuota == true, recover || autoRecover {
                if let reset { defaults.set(reset, forKey: "museRecoveryReset") }
                museFailure = problem
                isRecoveringMuse = true
                await Muse.recover()
                result = await Muse.read()
            }
            let finishedAt = Date()
            museAttemptedAt = finishedAt
            withAnimation(.smooth(duration: 0.6)) {
                switch result {
                case .success(let card):
                    museReadingAt = finishedAt
                    museUsage = card
                    museFailure = nil
                    history.record([card], at: finishedAt)
                    history.save(to: support)
                case .failure(let problem):
                    museFailure = problem
                case nil:
                    museUsage = nil
                    museReadingAt = nil
                    museFailure = nil
                }
            }
            saveCache()
        }
    }

    func refreshUsage(forceMuse: Bool = false) {
        refreshMuse(force: forceMuse)
        guard !isRefreshingOtherUsage else { return }
        if tokscale == nil { resolveTokscale() }  // installed after launch
        guard let tokscale else { usageError = Tokscale.Failure.notFound.errorDescription; return }
        isRefreshingOtherUsage = true
        usageAttemptedAt = Date()
        Task {
            defer {
                isRefreshingOtherUsage = false
                if pendingUsage { pendingUsage = false; refreshUsage() }
            }
            do {
                let askOpenCode = (opencodeFetchedAt.map { Date().timeIntervalSince($0) } ?? .infinity) > 170
                let opencodeTask: Task<Result<ProviderUsage, ProviderProblem>?, Never>? =
                    askOpenCode ? Task.detached { await OpenCode.read() } : nil
                let askClaudeExtra = (claudeExtraFetchedAt.map { Date().timeIntervalSince($0) } ?? .infinity) > 170
                let claudeExtraTask: Task<[ProviderUsage], Never>? =
                    askClaudeExtra ? Task.detached { await ClaudeExtraAccounts.readAll() } : nil
                let reading = try await tokscale.usage()
                if let opencodeTask {
                    opencodeResult = await opencodeTask.value
                    opencodeFetchedAt = Date()
                }
                if let claudeExtraTask {
                    let cards = await claudeExtraTask.value
                    claudeExtraCards = cards
                    claudeExtraFetchedAt = Date()
                }
                var fresh = reading.cards.filter { $0.provider != "Muse" }
                // tokscale's Claude card carries no email: name it from the
                // default config, then add any extra Claude accounts it
                // cannot see, unless it already reports that email.
                if let email = ClaudeExtraAccounts.defaultEmail() {
                    for i in fresh.indices where fresh[i].provider == "Claude" && fresh[i].email == nil {
                        fresh[i].email = email
                    }
                }
                if !fresh.contains(where: { $0.provider == "Claude" }),
                   let data = try? Data(contentsOf: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude.json")),
                   let card = ClaudeExtraAccounts.cachedUsage(data) {
                    fresh.append(card)
                }
                for card in claudeExtraCards
                where !fresh.contains(where: { $0.provider == "Claude" && $0.email != nil && $0.email == card.email }) {
                    fresh.append(card)
                }
                var found = reading.problems.filter { $0.provider != "Muse" }
                switch opencodeResult {
                case .success(let card): fresh.append(card)
                case .failure(let problem): found.append(problem)
                case nil: break
                }
                let at = Date()
                let succeeded = fresh
                // Keep the last cards for 15 minutes after a failed poll.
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
                    otherUsage = fresh
                    otherProblems = found
                    usageFetchedAt = at
                }
                // An old reading repeated is not a new sample.
                history.record(fresh.filter { $0.notice == nil }, at: at)
                history.save(to: support)
                usageError = nil
                saveCache()
            } catch {
                usageError = error.localizedDescription
            }
        }
    }

    /// Runs `tokscale antigravity sync` at most every ten minutes (or when
    /// forced), sharing one in-flight run across concurrent readers, so the
    /// graph and session reads below see any IDE usage there is to see.
    private func syncAntigravityIfNeeded(using tokscale: Tokscale, force: Bool = false) async {
        if let task = antigravitySyncTask { _ = await task.value; return }
        if !force, let at = antigravitySyncAttemptedAt, Date().timeIntervalSince(at) < 600 { return }
        antigravitySyncAttemptedAt = Date()
        let task = Task { await tokscale.antigravitySync() }
        antigravitySyncTask = task
        if let result = await task.value { antigravitySync = result }
        antigravitySyncTask = nil
    }

    func refreshActivity(forceWeekSessions: Bool = false) {
        guard let tokscale else { return }
        let lastWeekAttempt = weekSessionsAttemptedAt ?? weekSessionsFetchedAt
        if forceWeekSessions || (lastWeekAttempt.map { Date().timeIntervalSince($0) } ?? .infinity) > (panelIsOpen ? 1800 : 7200) {
            refreshWeekSessions(using: tokscale)
        }
        let lastMonthAttempt = monthAttemptedAt ?? monthFetchedAt
        if forceWeekSessions || (lastMonthAttempt.map { Date().timeIntervalSince($0) } ?? .infinity) > (panelIsOpen ? 1800 : 7200) {
            refreshMonthGraph(using: tokscale)
        }
        guard !isRefreshingSessions else { return }
        isRefreshingSessions = true
        activityAttemptedAt = Date()
        Task {
            defer {
                isRefreshingSessions = false
                if pendingActivity { pendingActivity = false; refreshActivity(forceWeekSessions: true) }
            }
            await syncAntigravityIfNeeded(using: tokscale, force: forceWeekSessions)
            async let sessionsResult = capture { try await tokscale.sessionsToday() }
            async let weekResult = capture { try await tokscale.week() }
            let (s, w) = await (sessionsResult, weekResult)
            withAnimation(.smooth(duration: 0.6)) {
                if case .success(let report) = s {
                    sessionsSnapshot = report.sessions
                    sessionsFetchedAt = Date()
                    if report.sessions.contains(where: {
                        $0.client.lowercased() == "muse" && $0.lastActive > (museAttemptedAt ?? .distantPast)
                    }) {
                        refreshMuse(force: true)
                    }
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

    // Keep the slower scan independent so today's activity can appear first.
    private func refreshWeekSessions(using tokscale: Tokscale) {
        guard !isRefreshingWeekSessions else { return }
        isRefreshingWeekSessions = true
        weekSessionsAttemptedAt = Date()
        Task {
            defer { isRefreshingWeekSessions = false }
            await syncAntigravityIfNeeded(using: tokscale)
            guard let report = try? await tokscale.sessionsWeek() else { return }
            weekSessions = report.sessions
            weekSessionsFetchedAt = Date()
            saveCache()
        }
    }

    /// Triggers a 30-day graph refresh when the Spend 30d view opens without data.
    func ensureMonthLoaded() {
        guard month.isEmpty, let tokscale else { return }
        refreshMonthGraph(using: tokscale)
    }

    private func refreshMonthGraph(using tokscale: Tokscale) {
        guard !isRefreshingMonth else { return }
        isRefreshingMonth = true
        monthAttemptedAt = Date()
        Task {
            defer { isRefreshingMonth = false }
            await syncAntigravityIfNeeded(using: tokscale)
            guard let report = try? await tokscale.month(now: Date()) else { return }
            withAnimation(.smooth(duration: 0.4)) {
                month = report.contributions
                monthFetchedAt = Date()
            }
            saveCache()
        }
    }

    // MARK: - Derived: limits

    var windowPeaks: [String: [QuotaHistory.WindowPeak]] { history.windowPeaks }

    var limitGroups: [LimitGroup] {
        usage.enumerated().map { index, card in
            let group = card.account?.label
            // Unique per account: two Claude cards must not share one id.
            let id = card.provider + "/" + (card.account?.id ?? card.email ?? group ?? "\(index)")
            let rows = card.metrics.compactMap { m -> LimitRow? in
                if card.provider == "Muse", let reset = m.resetsAt, reset <= now { return nil }
                let rowId = id + "#" + m.label
                return LimitRow(
                    id: rowId,
                    metric: displayMetric(m.label),
                    remaining: m.remainingPercent,
                    used: m.usedPercent,
                    resetsAt: m.resetsAt,
                    runsOutIn: forecast(rowId: rowId, metric: m),
                    pace: Burn.pace(label: m.label, resetsAt: m.resetsAt, now: now),
                    rawLabel: m.label
                )
            }
            return LimitGroup(id: id, provider: card.provider, group: group, plan: card.plan,
                              email: card.email, rows: rows,
                              freeResets: card.resetCredits?.availableCount ?? 0, notice: card.notice)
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

    func session(by id: String) -> SessionRow? {
        sessions.first { $0.id == id } ?? weekSessions.first { $0.id == id }
    }

    /// Sessions with a message in the last few minutes: agents working now.
    var liveSessions: [SessionRow] {
        sessions.filter { now.timeIntervalSince($0.lastActive) < 5 * 60 }
    }

    var today: GraphDay? {
        let key = Self.dayFormatter.string(from: now)
        return week.first { $0.date == key }
    }

    /// The graph entry for one calendar day, when tokscale reported any spend.
    func graphDay(on date: Date) -> GraphDay? {
        Self.graphDay(in: week, on: date) ?? Self.graphDay(in: month, on: date)
    }

    nonisolated static func graphDay(in days: [GraphDay], on date: Date) -> GraphDay? {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        let key = f.string(from: date)
        return days.first { $0.date == key }
    }

    /// The last seven days, oldest first, with zero-cost days filled in.
    var weekSeries: [(date: Date, cost: Double)] {
        dailySeries(days: 7, source: week)
    }

    /// Up to the last 30 days (falling back to 7 while month history loads), oldest first.
    var dailySeries: [(date: Date, cost: Double)] {
        month.isEmpty ? weekSeries : dailySeries(days: 30, source: month)
    }

    private func dailySeries(days count: Int, source: [GraphDay]) -> [(date: Date, cost: Double)] {
        let cal = Calendar.current
        let byDate = Dictionary(source.map { ($0.date, $0.totals.cost) }, uniquingKeysWith: +)
        return (0..<count).reversed().compactMap { offset in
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
        var museReadingAt: Date?
        var sessions: [SessionRow]
        var sessionsFetchedAt: Date?
        var week: [GraphDay]
        var weekFetchedAt: Date?
        var month: [GraphDay]
        var monthFetchedAt: Date?
        var weekSessions: [SessionRow]
        var weekSessionsFetchedAt: Date?

        init(usage: [ProviderUsage], usageFetchedAt: Date?, sessions: [SessionRow], sessionsFetchedAt: Date?,
             week: [GraphDay], weekFetchedAt: Date?, month: [GraphDay], monthFetchedAt: Date?,
             weekSessions: [SessionRow], weekSessionsFetchedAt: Date?, museReadingAt: Date?) {
            self.museReadingAt = museReadingAt
            self.usage = usage
            self.usageFetchedAt = usageFetchedAt
            self.sessions = sessions
            self.sessionsFetchedAt = sessionsFetchedAt
            self.week = week
            self.weekFetchedAt = weekFetchedAt
            self.month = month
            self.monthFetchedAt = monthFetchedAt
            self.weekSessions = weekSessions
            self.weekSessionsFetchedAt = weekSessionsFetchedAt
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            usage = try container.decodeIfPresent([ProviderUsage].self, forKey: .usage) ?? []
            museReadingAt = try container.decodeIfPresent(Date.self, forKey: .museReadingAt)
            usageFetchedAt = try container.decodeIfPresent(Date.self, forKey: .usageFetchedAt)
            sessions = try container.decodeIfPresent([SessionRow].self, forKey: .sessions) ?? []
            sessionsFetchedAt = try container.decodeIfPresent(Date.self, forKey: .sessionsFetchedAt)
            week = try container.decodeIfPresent([GraphDay].self, forKey: .week) ?? []
            weekFetchedAt = try container.decodeIfPresent(Date.self, forKey: .weekFetchedAt)
            month = try container.decodeIfPresent([GraphDay].self, forKey: .month) ?? []
            monthFetchedAt = try container.decodeIfPresent(Date.self, forKey: .monthFetchedAt)
            weekSessions = try container.decodeIfPresent([SessionRow].self, forKey: .weekSessions) ?? []
            weekSessionsFetchedAt = try container.decodeIfPresent(Date.self, forKey: .weekSessionsFetchedAt)
        }
    }

    private var cacheURL: URL { support.appendingPathComponent("cache.json") }

    private func saveCache() {
        let cache = Cache(usage: usage, usageFetchedAt: usageFetchedAt, sessions: sessionsSnapshot,
                          sessionsFetchedAt: sessionsFetchedAt, week: week, weekFetchedAt: weekFetchedAt,
                          month: month, monthFetchedAt: monthFetchedAt,
                          weekSessions: weekSessions, weekSessionsFetchedAt: weekSessionsFetchedAt,
                          museReadingAt: museReadingAt)
        if let data = try? JSONEncoder().encode(cache) {
            try? data.write(to: cacheURL, options: .atomic)
        }
    }

    private func loadCache() {
        guard let data = try? Data(contentsOf: cacheURL),
              let cache = try? JSONDecoder().decode(Cache.self, from: data) else { return }
        otherUsage = cache.usage.filter { $0.provider != "Muse" }
        museUsage = cache.usage.first { $0.provider == "Muse" }
        museReadingAt = museUsage == nil ? nil : cache.museReadingAt ?? cache.usageFetchedAt
        usageFetchedAt = cache.usageFetchedAt
        // Seed the "last good" cards so a failed first poll after launch
        // keeps the saved numbers instead of dropping the provider.
        if let at = cache.usageFetchedAt {
            for provider in Set(otherUsage.map(\.provider)) {
                lastGood[provider] = (otherUsage.filter { $0.provider == provider }, at)
            }
        }
        sessionsSnapshot = cache.sessions
        sessionsFetchedAt = cache.sessionsFetchedAt
        week = cache.week
        weekFetchedAt = cache.weekFetchedAt
        month = cache.month
        monthFetchedAt = cache.monthFetchedAt
        weekSessions = cache.weekSessions
        weekSessionsFetchedAt = cache.weekSessionsFetchedAt
    }
}

enum AppPaths {
    static var support: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        // The Dev test bundle keeps its own cache and history.
        let name = AppFlavor.isDev ? "Headroom Dev" : "Headroom"
        let dir = base.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}

/// Runs a throwing async call and keeps its outcome, so two calls can run in parallel.
func capture<T>(_ body: () async throws -> T) async -> Result<T, Error> {
    do { return .success(try await body()) } catch { return .failure(error) }
}

struct RefreshSchedule {
    static func due(last: Date?, now: Date, interval: TimeInterval) -> Bool {
        last.map { now.timeIntervalSince($0) >= interval } ?? true
    }
}
