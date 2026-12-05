import XCTest
@testable import Headroom

final class HeadroomTests: XCTestCase {
    func testParsesTokscaleDates() {
        let a = parseISODate("2026-11-16T21:00:00.678508+00:00")
        let b = parseISODate("2026-11-21T22:51:03Z")
        XCTAssertNotNil(a)
        XCTAssertNotNil(b)
        XCTAssertEqual(a!.timeIntervalSince1970.truncatingRemainder(dividingBy: 1), 0.678508, accuracy: 0.0001)
    }

    func testDecodesUsageJSON() throws {
        let json = """
        [{"provider":"Antigravity","account":{"id":"g","label":"Gemini Models","is_active":true},
          "plan":null,"email":null,"metrics":[{"label":"weekly","used_percent":52.1,
          "remaining_percent":47.9,"remaining_label":null,"resets_at":"2026-11-21T22:51:03Z"}]}]
        """
        let usage = try Tokscale.decoder.decode([ProviderUsage].self, from: Data(json.utf8))
        XCTAssertEqual(usage.first?.account?.label, "Gemini Models")
        XCTAssertEqual(usage.first?.metrics.first?.remainingPercent, 47.9)
    }

    func testModelNames() {
        XCTAssertEqual(Fmt.model("claude-opus-5-5"), "Opus 5.5")
        XCTAssertEqual(Fmt.model("claude-sonnet-5-5"), "Sonnet 5.5")
        XCTAssertEqual(Fmt.model("gpt-6.1-sol"), "GPT-6.1 Sol")
        XCTAssertEqual(Fmt.model("glm-5.3"), "GLM 5.3")
    }

    func testRunsOutUsesWindowPaceWithoutHistory() {
        let now = Date()
        // Weekly window, 2 days elapsed, 76% used: about 38%/day, 24% left
        // lasts ~15h, and the reset is 5 days out, so it runs out first.
        let reset = now.addingTimeInterval(5 * 86400)
        let out = Burn.runsOutIn(metricId: "x", label: "Weekly", used: 76, resetsAt: reset,
                                 history: QuotaHistory(), now: now)
        XCTAssertNotNil(out)
        XCTAssertEqual(out! / 3600, 15.2, accuracy: 0.5)
    }

    func testNoForecastWhenPaceIsSafe() {
        let now = Date()
        let reset = now.addingTimeInterval(1 * 86400)
        let out = Burn.runsOutIn(metricId: "x", label: "Weekly", used: 20, resetsAt: reset,
                                 history: QuotaHistory(), now: now)
        XCTAssertNil(out)
    }

    func testRecentTrendBeatsWindowAverage() {
        let now = Date()
        let reset = now.addingTimeInterval(4 * 3600)
        var h = QuotaHistory()
        h.record(id: "x", sample: .init(at: now.addingTimeInterval(-1800), used: 40, resetsAt: reset))
        // 40% → 60% in 30 min: 40 points left at 40%/h is ~1h, well before the 4h reset.
        let out = Burn.runsOutIn(metricId: "x", label: "5h", used: 60, resetsAt: reset, history: h, now: now)
        XCTAssertEqual(out! / 3600, 1.0, accuracy: 0.05)
    }

    /// A busy half hour must not forecast the whole week: 4% to 12% in 47 min,
    /// with 88% left and 6 days to go, used to say "runs out in about 5h".
    func testWeeklyIgnoresShortBurst() {
        let now = Date()
        let reset = now.addingTimeInterval(154 * 3600)
        var h = QuotaHistory()
        h.record(id: "w", sample: .init(at: now.addingTimeInterval(-47 * 60), used: 4, resetsAt: reset))
        let out = Burn.runsOutIn(metricId: "w", label: "Weekly", used: 12, resetsAt: reset, history: h, now: now)
        XCTAssertNil(out)
    }

    func testPaceIsShareOfWindowLeft() {
        let now = Date()
        let pace = Burn.pace(label: "5h", resetsAt: now.addingTimeInterval(3600), now: now)
        XCTAssertEqual(pace!, 20, accuracy: 0.01)
        XCTAssertNil(Burn.pace(label: "mystery", resetsAt: now.addingTimeInterval(3600), now: now))
    }

    func testProblemsKeepOnlySkippedProvidersOnce() {
        let line = #"TOKSCALE_DIAGNOSTICS [{"provider":"Claude","message":"rate-limited","disposition":"showing cached usage"},{"provider":"Cursor","message":"Cursor refresh token was rejected. Sign in again in Cursor.","disposition":"skipped"},{"provider":"Grok Bot","message":"Cursor refresh token was rejected. Sign in again in Cursor.","disposition":"skipped"}]"#
        let problems = ProviderProblem.parse(stderr: Data(("noise\n" + line + "\n").utf8))
        XCTAssertEqual(problems.map(\.provider), ["Cursor"])
        XCTAssertEqual(problems.first?.fix, "Signed out. Run cursor-agent login in a terminal.")
    }

    func testProblemAdviceIsShortAndPlain() {
        let grok = "Grok usage unavailable: Grok credential #1 failed: Grok usage unavailable: Grok credits request failed: NEEDS_AUTH; Grok billing response was not recognized; Grok subscriptions request failed (HTTP 403 Forbidden)"
        XCTAssertEqual(ProviderProblem(provider: "Grok", message: grok).fix, "Signed out. Run grok login in a terminal.")
        XCTAssertEqual(ProviderProblem(provider: "Copilot", message: "Copilot returned 403 Forbidden").fix,
                       "Access denied. Your plan may not include usage data.")
        let odd = ProviderProblem(provider: "Zed", message: "Something odd happened. More detail follows here.").fix
        XCTAssertEqual(odd, "Something odd happened")
        XCTAssertLessThanOrEqual(ProviderProblem.brief(String(repeating: "x", count: 300)).count, 90)
    }

    func testPercentMatchesTokscaleRounding() {
        XCTAssertEqual(Fmt.percent(47.85885), "48%")
        XCTAssertEqual(Fmt.percent(1.3384), "1%")
        XCTAssertEqual(Fmt.percent(0.4), "0.4%")
        XCTAssertEqual(Fmt.percent(0), "0%")
    }

    func testHistoryKeepsReadingsFiveMinutesApart() {
        var h = QuotaHistory()
        let start = Date()
        // 60 polls, one a minute: about 12 readings should survive, not one.
        for i in 0..<60 {
            h.record(id: "x", sample: .init(at: start.addingTimeInterval(Double(i) * 60), used: Double(i), resetsAt: nil))
        }
        let count = h.samples["x"]?.count ?? 0
        XCTAssertGreaterThanOrEqual(count, 10)
        XCTAssertEqual(h.samples["x"]?.last?.used, 59)
    }

    func testIdleTrendGivesNoForecast() {
        let now = Date()
        let reset = now.addingTimeInterval(4 * 3600)
        var h = QuotaHistory()
        h.record(id: "x", sample: .init(at: now.addingTimeInterval(-1800), used: 60, resetsAt: reset))
        XCTAssertNil(Burn.runsOutIn(metricId: "x", label: "5h", used: 60, resetsAt: reset, history: h, now: now))
    }

    func testRunTimesOutInsteadOfHanging() async {
        let sleep = Tokscale(executable: URL(fileURLWithPath: "/bin/sleep"))
        let started = Date()
        do {
            _ = try await sleep.run(["30"], timeout: 1)
            XCTFail("expected a timeout")
        } catch {
            XCTAssertLessThan(Date().timeIntervalSince(started), 8)
        }
    }

    func testRunReturnsOutputAndReportsMissingBinary() async throws {
        let echo = Tokscale(executable: URL(fileURLWithPath: "/bin/echo"))
        let data = try await echo.run(["hello"], timeout: 5)
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "hello\n")
        let missing = Tokscale(executable: URL(fileURLWithPath: "/nonexistent/tokscale"))
        do { _ = try await missing.run([], timeout: 5); XCTFail("expected an error") } catch {}
    }

    func testSessionRowToleratesMissingFields() throws {
        let json = #"{"sessions":[{"client":"codex","sessionId":"s1","models":null,"cost":1.5}],"totalCost":1.5}"#
        let report = try Tokscale.decoder.decode(SessionsReport.self, from: Data(json.utf8))
        XCTAssertEqual(report.sessions.first?.models, [])
        XCTAssertEqual(report.sessions.first?.cost, 1.5)
    }

    func testProjectNamesFromSlugs() {
        let home = "/Users/me"
        XCTAssertEqual(ProjectNamer.fromSlug("-Users-me--t3-worktrees-rooms-t3-bced9cd1", home: home), "rooms")
        XCTAssertEqual(ProjectNamer.fromSlug("-Users-me--t3-worktrees-steven-agents-t3-0a1b2c3d", home: home), "steven-agents")
        XCTAssertEqual(ProjectNamer.fromSlug("-Users-me-Dev", home: home), "~/dev")
        XCTAssertEqual(ProjectNamer.fromSlug("-Users-me", home: home), "~")
        XCTAssertEqual(ProjectNamer.fromSlug("-Users-me-dev-api--claude-worktrees-fix", home: home), "api")
        XCTAssertEqual(ProjectNamer.resolve(workspace: nil, path: "/Users/me/OpenBot/Agents/agent-1", home: home), "OpenBot agent")
        XCTAssertEqual(ProjectNamer.resolve(workspace: nil, path: nil, home: home), "No project")
    }

    func testRepoNameFromRemote() {
        XCTAssertEqual(ProjectNamer.repoName(fromRemote: "git@github.com:me/headroom.git"), "headroom")
        XCTAssertEqual(ProjectNamer.repoName(fromRemote: "https://github.com/me/tokscale"), "tokscale")
    }

    func testRealWorktreeResolvesToMainRepo() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("hr-\(UUID().uuidString)").path
        let repo = root + "/main-folder", wt = root + "/wt/t3-abc"
        try fm.createDirectory(atPath: repo + "/.git/worktrees/t3-abc", withIntermediateDirectories: true)
        try fm.createDirectory(atPath: wt + "/src", withIntermediateDirectories: true)
        try "[remote \"origin\"]\n\turl = git@github.com:me/real-repo.git\n".write(toFile: repo + "/.git/config", atomically: true, encoding: .utf8)
        try "gitdir: \(repo)/.git/worktrees/t3-abc\n".write(toFile: wt + "/.git", atomically: true, encoding: .utf8)
        XCTAssertEqual(ProjectNamer.gitRepoName(startingAt: wt + "/src", home: root), "real-repo")
        try? fm.removeItem(atPath: root)
    }

    func testLevels() {
        XCTAssertEqual(Level(remaining: 50), .normal)
        XCTAssertEqual(Level(remaining: 19), .low)
        XCTAssertEqual(Level(remaining: 4.9), .critical)
    }

    func testDecodesOpenCodeUsage() throws {
        let json = """
        {"location":{"directory":"/Users/me"},"data":{"workspace":{"id":"wrk_1","name":"Default"},
          "go":{"rolling":{"percent":49,"limited":false,"resetsAt":1796164830000},
                "weekly":{"percent":19,"limited":false,"resetsAt":1796601600000},
                "monthly":{"percent":9,"limited":false,"resetsAt":1798667534000}},
          "budgets":[]}}
        """
        let result = try XCTUnwrap(OpenCode.decode(Data(json.utf8)))
        guard case .success(let card) = result else { return XCTFail("expected success") }
        XCTAssertEqual(card.provider, "OpenCode")
        XCTAssertEqual(card.plan, "Go")
        XCTAssertEqual(card.metrics.map(\.label), ["5h", "Weekly", "Monthly"])
        XCTAssertEqual(card.metrics.map(\.remainingPercent), [51, 81, 91])
        XCTAssertEqual(card.metrics.first?.resetsAt, Date(timeIntervalSince1970: 1796164830))
        XCTAssertEqual(ProviderLogos.key(for: "OpenCode"), "opencode")
        XCTAssertEqual(ProviderPalette.key(for: "glm-5.3"), "opencode")
    }

    @MainActor func testGraphDayPicksThePickedDay() throws {
        let json = """
        {"contributions":[
          {"date":"2026-11-29","totals":{"tokens":100,"cost":3.5,"messages":4},
           "clients":[{"client":"claude","modelId":"claude-opus-5-5","cost":3.5,"messages":4}]},
          {"date":"2026-11-30","totals":{"tokens":200,"cost":485.5,"messages":9},
           "clients":[{"client":"codex","modelId":"gpt-6.1-sol","cost":485.5,"messages":9}]}
        ]}
        """
        let week = try Tokscale.decoder.decode(GraphReport.self, from: Data(json.utf8)).contributions
        // Day lookup must use the same yyyy-MM-dd key tokscale writes.
        let picked = UsageStore.dayFormatter.date(from: "2026-11-30")!
        XCTAssertEqual(UsageStore.graphDay(in: week, on: picked)?.totals.cost, 485.5)
        XCTAssertEqual(UsageStore.graphDay(in: week, on: picked)?.clients.first?.modelId, "gpt-6.1-sol")
        XCTAssertNil(UsageStore.graphDay(in: week, on: UsageStore.dayFormatter.date(from: "2026-11-28")!))
    }

    func testSpendToolRowsAndFilter() {
        let day: [GraphDay.ClientModel] = [
            .init(client: "claude", modelId: "claude-opus-5-5", cost: 3.0, messages: 100),
            .init(client: "claude", modelId: "claude-sonnet-5-5", cost: 1.0, messages: 43),
            .init(client: "antigravity-cli", modelId: "gemini-3-pro", cost: 2.0, messages: 50),
            .init(client: "codex", modelId: "gpt-6.1-sol", cost: 0, messages: 5),
        ]
        // One row per display name, cost and messages summed, zero-cost rows out.
        XCTAssertEqual(SpendTools.rows(day), [
            .init(id: "Claude Code", cost: 4.0, messages: 143),
            .init(id: "Antigravity", cost: 2.0, messages: 50),
        ])
        // The filter speaks display names: one tool's clients only.
        XCTAssertEqual(SpendTools.filtered(day, tool: "Claude Code").map(\.modelId),
                       ["claude-opus-5-5", "claude-sonnet-5-5"])
        XCTAssertEqual(SpendTools.filtered(day, tool: nil).count, 4)
        XCTAssertTrue(SpendTools.filtered(day, tool: "Nothing here").isEmpty)
    }

    func testTwoClaudeAccountsGroupIntoOneProvider() throws {
        let json = """
        [{"provider":"Claude","plan":"Team 5x","email":"steven@work.example",
          "metrics":[{"label":"Session","used_percent":4,"remaining_percent":96,"remaining_label":null,"resets_at":null},
                     {"label":"Weekly","used_percent":68,"remaining_percent":32,"remaining_label":null,"resets_at":null}]},
         {"provider":"Claude","plan":"Max 20x","email":"steven@personal.example",
          "metrics":[{"label":"Session","used_percent":59,"remaining_percent":41,"remaining_label":null,"resets_at":null},
                     {"label":"Weekly","used_percent":22,"remaining_percent":78,"remaining_label":null,"resets_at":null}]},
         {"provider":"Codex","plan":"Plus","email":"steven@personal.example",
          "metrics":[{"label":"5h","used_percent":10,"remaining_percent":90,"remaining_label":null,"resets_at":null}]}]
        """
        let cards = try Tokscale.decoder.decode([ProviderUsage].self, from: Data(json.utf8))
        XCTAssertEqual(cards.map(\.email), ["steven@work.example", "steven@personal.example", "steven@personal.example"])

        let grouped = ProviderGrouping.byProvider(cards)
        XCTAssertEqual(grouped.map(\.provider), ["Claude", "Codex"])
        XCTAssertEqual(grouped[0].cards.count, 2)
        XCTAssertEqual(ProviderGrouping.accountLabel(for: cards[0]), "steven@work.example")

        // Collapsed summary: least left per limit, across both accounts.
        let accounts = grouped[0].cards.map { card in
            AccountGroup(id: card.email!, label: ProviderGrouping.accountLabel(for: card), plan: card.plan,
                         rows: card.metrics.map {
                             LimitRow(id: $0.label, metric: $0.label, remaining: $0.remainingPercent,
                                      used: $0.usedPercent, resetsAt: nil, rawLabel: $0.label,
                                      accountLabel: card.email)
                         })
        }
        let group = LimitGroup(id: "claude", provider: "Claude", accounts: accounts,
                               rows: LimitGroup.summaryRows(accounts))
        XCTAssertTrue(group.isMultiAccount)
        XCTAssertEqual(group.rows.map(\.remaining), [41, 32])
        XCTAssertEqual(group.rows.map(\.accountLabel), ["steven@personal.example", "steven@work.example"])
        XCTAssertNil(group.plan)
        XCTAssertEqual(group.accounts.map(\.lowest), [32, 41])
    }

    func testOpenCodeHandlesMissingPlanAndSignOut() {
        let noGo = #"{"data":{"budgets":[]}}"#
        XCTAssertNil(OpenCode.decode(Data(noGo.utf8)))

        let signedOut = #"{"error":"not signed in"}"#
        if case .failure(let problem) = OpenCode.decode(Data(signedOut.utf8)) {
            XCTAssertEqual(problem.fix, "Signed out. Run opencode auth login in a terminal.")
        } else {
            XCTFail("expected failure")
        }
    }
}
