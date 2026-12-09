import XCTest
@testable import Headroom

final class HeadroomTests: XCTestCase {
    func testMuseMissingQuotaAndRecovery() throws {
        let missing = #"{"allowance":null,"reason":"server_sent_no_usage"}"#
        guard case .failure(var problem) = Muse.decode(Data(missing.utf8)) else {
            return XCTFail("Expected a missing quota error")
        }
        XCTAssertEqual(problem.fix, "Muse returned no quota. Retrying…")
        problem.lastReadingAt = Date()
        problem.quotaResetPassed = true
        XCTAssertTrue(problem.fix.contains("Quota out of date"))
        XCTAssertTrue(problem.fix.contains("Last reading"))

        let available = #"{"allowance":{"weekly":{"usedPercent":49}}}"#
        let card = try Muse.decode(Data(available.utf8)).get()
        XCTAssertEqual(card.metrics.first?.remainingPercent, 51)
    }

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

    func testGraphMergeAddsT3AntigravityDays() {
        let cm = GraphDay.ClientModel(client: "antigravity-cli", modelId: "gemini-4-neon", cost: 29.7, messages: 568, tokens: nil)
        let main = GraphReport(contributions: [
            GraphDay(date: "2026-12-06", totals: .init(tokens: 10, cost: 1, messages: 1), clients: []),
            GraphDay(date: "2026-12-07", totals: .init(tokens: 5, cost: 0.18, messages: 4), clients: []),
        ])
        let t3 = GraphReport(contributions: [
            GraphDay(date: "2026-12-07", totals: .init(tokens: 87, cost: 29.7, messages: 568), clients: [cm]),
            GraphDay(date: "2026-12-05", totals: .init(tokens: 3, cost: 2, messages: 2), clients: [cm]),
        ])
        let merged = main.merging(t3)
        XCTAssertEqual(merged.contributions.map(\.date), ["2026-12-05", "2026-12-06", "2026-12-07"])
        let today = merged.contributions[2]
        XCTAssertEqual(today.totals.cost, 29.88, accuracy: 0.001)
        XCTAssertEqual(today.totals.messages, 572)
        XCTAssertEqual(today.clients, [cm])
    }

    func testSessionsMergeSkipsDuplicates() throws {
        let json = #"{"sessions":[{"client":"antigravity-cli","sessionId":"a","models":[],"input":0,"output":0,"cacheRead":0,"cacheWrite":0,"reasoning":0,"cost":2,"messageCount":1,"turnCount":1,"subagentCount":0,"firstActiveMs":0,"lastActiveMs":0}],"totalCost":2}"#
        let one = try JSONDecoder().decode(SessionsReport.self, from: Data(json.utf8))
        let merged = one.merging(one)
        XCTAssertEqual(merged.sessions.count, 1)
        XCTAssertEqual(merged.totalCost, 2)
        let other = SessionsReport(sessions: [], totalCost: 0).merging(one)
        XCTAssertEqual(other.totalCost, 2)
    }

    func testAntigravitySyncParsing() {
        let sync = """
          Antigravity sync
          cache: /tmp/antigravity-cache
          known sessions: 3
          detected connections: 1
          detected sessions: 2
          cached sessions after sync: 5
        """
        XCTAssertEqual(AntigravitySync.parse(sync), AntigravitySync(cachedSessions: 5, detectedConnections: 1))
        let status = "  detected connections: 0\n  cached sessions: 0\n"
        XCTAssertEqual(AntigravitySync.parse(status), AntigravitySync(cachedSessions: 0, detectedConnections: 0))
        XCTAssertNil(AntigravitySync.parse("no numbers here"))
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

    func testLocateUsesTokscaleInsideTheAppBundle() throws {
        let fm = FileManager.default
        let app = fm.temporaryDirectory.appendingPathComponent("hr-\(UUID().uuidString).app")
        defer { try? fm.removeItem(at: app) }
        let resources = app.appendingPathComponent("Contents/Resources")
        try fm.createDirectory(at: resources, withIntermediateDirectories: true)
        try fm.createDirectory(at: app.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        let bundle = try XCTUnwrap(Bundle(url: app))
        // No bundled binary: the bundle contributes a path, but nothing is found there.
        XCTAssertFalse(Tokscale.bundledPaths(in: bundle).contains { fm.isExecutableFile(atPath: $0) })
        let bin = resources.appendingPathComponent("tokscale")
        try "#!/bin/sh\n".write(to: bin, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.path)
        let found = try XCTUnwrap(Tokscale.locate(override: nil, bundle: bundle))
        XCTAssertEqual(found.executable.resolvingSymlinksInPath().path, bin.resolvingSymlinksInPath().path)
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
        // T3 appends a second hash segment to the t3-<hash> folder.
        XCTAssertEqual(ProjectNamer.fromSlug("-Users-me--t3-worktrees-rooms-t3-668bbc18-30cc69e2b58d46eb", home: home), "rooms")
        XCTAssertEqual(ProjectNamer.fromSlug("-Users-me--t3-worktrees-halorx-engine-t3-d6ef1e66-f57fa6a50461b0b5", home: home), "halorx-engine")
        // Named T3 worktree: <repo>/<branch>--<hash>, repo folder gone.
        XCTAssertEqual(ProjectNamer.fromSlug("-Users-me--t3-worktrees-halorx-engine-fix-staging-audit-2026--86650ea150d0b9c5", home: home), "halorx-engine-fix-staging-audit-2026")
        XCTAssertEqual(ProjectNamer.resolve(workspace: nil, path: "/Users/me/OpenBot/Agents/agent-1", home: home), "OpenBot agent")
        XCTAssertEqual(ProjectNamer.resolve(workspace: nil, path: nil, home: home), "No project")
    }

    func testT3RepoNameUsesLongestWorktreeFolder() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("hr-\(UUID().uuidString)").path
        try fm.createDirectory(atPath: home + "/.t3/worktrees/halorx", withIntermediateDirectories: true)
        try fm.createDirectory(atPath: home + "/.t3/worktrees/halorx-engine", withIntermediateDirectories: true)
        let slug = "-Users-me--t3-worktrees-halorx-engine-fix-staging-audit-2026--86650ea150d0b9c5"
        XCTAssertEqual(ProjectNamer.fromSlug(slug, home: home), "halorx-engine")
        try? fm.removeItem(atPath: home)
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

    func testAntigravityFoldsNonGeminiPoolsIntoGeminiTile() {
        let claude = LimitGroup(id: "Claude", provider: "Claude", group: nil, plan: "Team 5x", rows: [])
        let agGemini = LimitGroup(id: "Antigravity/Gemini Models", provider: "Antigravity", group: "Gemini Models", plan: nil, rows: [])
        let agOther = LimitGroup(id: "Antigravity/Claude and GPT models", provider: "Antigravity", group: "Claude and GPT models", plan: nil, rows: [])
        let grok = LimitGroup(id: "Grok", provider: "Grok", group: nil, plan: nil, rows: [])

        // One tile per provider: both Antigravity pools are tabs in one tile.
        let tiles = ProviderTileItem.build(from: [claude, agGemini, agOther, grok])
        XCTAssertEqual(tiles.map(\.id), ["claude", "antigravity", "grok"])
        XCTAssertEqual(tiles[1].accounts.map(\.id), ["Antigravity/Gemini Models", "Antigravity/Claude and GPT models"])
        XCTAssertTrue(tiles[1].isMultiAccount)
        XCTAssertEqual(tiles[1].accountsNoun, "groups")

        // Order-independent: provider order follows first appearance.
        let reversed = ProviderTileItem.build(from: [agOther, claude, agGemini])
        XCTAssertEqual(reversed.map(\.id), ["antigravity", "claude"])
        XCTAssertEqual(reversed[0].accounts.count, 2)

        // Fallback when no Gemini group exists: keep the card visible.
        let fallback = ProviderTileItem.build(from: [claude, agOther])
        XCTAssertEqual(fallback.map(\.id), ["claude", "antigravity"])
        XCTAssertEqual(fallback[1].accounts.map(\.id), ["Antigravity/Claude and GPT models"])
    }

    func testSpendToolRowsAndFilter() {
        let day: [GraphDay.ClientModel] = [
            .init(client: "claude", modelId: "claude-opus-5-5", cost: 3.0, messages: 100),
            .init(client: "claude", modelId: "claude-sonnet-5-5", cost: 1.0, messages: 43),
            .init(client: "antigravity-cli", modelId: "gemini-3-pro", cost: 2.0, messages: 50),
            .init(client: "codex", modelId: "gpt-6.1-sol", cost: 0, messages: 5),
        ]
        XCTAssertEqual(SpendTools.rows(day), [
            .init(id: "Claude Code", cost: 4.0, messages: 143),
            .init(id: "Antigravity", cost: 2.0, messages: 50),
        ])
        XCTAssertEqual(SpendTools.filtered(day, tool: "Claude Code").map(\.modelId),
                       ["claude-opus-5-5", "claude-sonnet-5-5"])
        XCTAssertEqual(SpendTools.filtered(day, tool: nil).count, 4)
        XCTAssertTrue(SpendTools.filtered(day, tool: "Nothing here").isEmpty)
    }

    func testClaudeExtraAccountDecoding() {
        // The keychain service pairs a config dir with its credentials:
        // first 8 hex of the SHA-256 of the dir's absolute path.
        XCTAssertEqual(ClaudeExtraAccounts.keychainService(forDir: "/Users/usuario/.claude_personal"),
                       "Claude Code-credentials-6a4d98d1")
        let json = """
        {"limits":[
          {"kind":"session","percent":60,"percent_precise":59.7,"resets_at":"2026-12-03T01:20:00Z","scope":null},
          {"kind":"weekly_all","percent":48,"percent_precise":47.2,"resets_at":"2026-12-04T19:00:00Z","scope":null},
          {"kind":"weekly_scoped","percent":10,"percent_precise":10,"resets_at":null,"scope":{"model":{"display_name":"Fable"}}}]}
        """
        let card = ClaudeExtraAccounts.decode(Data(json.utf8), email: "me@personal.example", plan: "Pro")
        XCTAssertEqual(card?.provider, "Claude")
        XCTAssertEqual(card?.email, "me@personal.example")
        XCTAssertEqual(card?.metrics.map(\.label), ["Session", "Weekly", "Fable"])
        XCTAssertEqual(card?.metrics[0].remainingPercent ?? 0, 40.3, accuracy: 0.001)
        XCTAssertEqual(card?.metrics[1].remainingPercent ?? 0, 52.8, accuracy: 0.001)
        XCTAssertNil(ClaudeExtraAccounts.decode(Data("{}".utf8), email: nil, plan: nil))
    }

    func testTwoClaudeAccountsShareOneTileWithTabs() throws {
        let json = """
        [{"provider":"Claude","plan":"Team 5x","email":"steven@work.example",
          "metrics":[{"label":"Session","used_percent":4,"remaining_percent":96,"remaining_label":null,"resets_at":null},
                     {"label":"Weekly","used_percent":68,"remaining_percent":32,"remaining_label":null,"resets_at":null}]},
         {"provider":"Claude","plan":"Max 20x","email":"steven@personal.example",
          "metrics":[{"label":"Session","used_percent":59,"remaining_percent":41,"remaining_label":null,"resets_at":null},
                     {"label":"Weekly","used_percent":22,"remaining_percent":78,"remaining_label":null,"resets_at":null}]}]
        """
        let cards = try Tokscale.decoder.decode([ProviderUsage].self, from: Data(json.utf8))
        XCTAssertEqual(cards.map(\.email), ["steven@work.example", "steven@personal.example"])

        let groups = cards.map { card in
            LimitGroup(id: card.email!, provider: card.provider, group: nil, plan: card.plan, email: card.email,
                       rows: card.metrics.map {
                           LimitRow(id: $0.label, metric: $0.label, remaining: $0.remainingPercent,
                                    used: $0.usedPercent, resetsAt: nil, rawLabel: $0.label)
                       })
        }
        let tiles = ProviderTileItem.build(from: groups)
        XCTAssertEqual(tiles.count, 1)
        XCTAssertTrue(tiles[0].isMultiAccount)
        XCTAssertEqual(tiles[0].accountsNoun, "accounts")
        XCTAssertEqual(tiles[0].accounts.map(\.accountLabel), ["steven@work.example", "steven@personal.example"])
        // Collapsed summary: least left per limit across both accounts.
        XCTAssertEqual(tiles[0].primary.rows.map(\.remaining), [41, 32])
        XCTAssertNil(tiles[0].primary.plan)
        // Tabs read as the account's organisation, warnings as name (org).
        XCTAssertEqual(tiles[0].accounts.map(ProviderTileItem.tabTitle(for:)), ["Work", "Personal"])
        XCTAssertEqual(ProviderTileItem.shortAccount("steven@personal.example"), "steven (personal)")
    }
}

extension HeadroomTests {
    func testElapsedPercentFollowsTheKnownWindowAndClampsAtReset() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(try XCTUnwrap(Burn.elapsedPercent(label: "Session", resetsAt: now.addingTimeInterval(3600), now: now)),
                       80, accuracy: 0.001)
        XCTAssertEqual(Burn.elapsedPercent(label: "5h", resetsAt: now.addingTimeInterval(5 * 3600 + 60), now: now), 0)
        XCTAssertNil(Burn.elapsedPercent(label: "5h", resetsAt: now.addingTimeInterval(6 * 3600), now: now))
        XCTAssertNil(Burn.elapsedPercent(label: "5h", resetsAt: now, now: now))
        XCTAssertNil(Burn.elapsedPercent(label: "5h", resetsAt: nil, now: now))
        XCTAssertNil(Burn.elapsedPercent(label: "unknown", resetsAt: now.addingTimeInterval(3600), now: now))
    }

    func testWindowPeaksTrackEveryPollAndKeepEightLongWindows() throws {
        var history = QuotaHistory()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let week: TimeInterval = 7 * 86400
        let reset = start.addingTimeInterval(week)
        func metric(_ label: String, _ used: Double, _ resetsAt: Date?) -> ProviderUsage.Metric {
            .init(label: label, usedPercent: used, remainingPercent: 100 - used, remainingLabel: nil, resetsAt: resetsAt)
        }
        func usage(_ used: Double, reset: Date) -> [ProviderUsage] {
            [.init(provider: "Antigravity", plan: "Pro", account: .init(id: "g", label: "Gemini Models"),
                   metrics: [metric("Weekly", used, reset), metric("5h", used, reset), metric("Daily", used, nil)],
                   resetCredits: nil)]
        }

        history.record(usage(10, reset: reset), at: start)
        history.record(usage(66, reset: reset.addingTimeInterval(599)), at: start.addingTimeInterval(60))
        history.record(usage(50, reset: reset), at: start.addingTimeInterval(120))
        let key = "Antigravity/Gemini Models#Weekly"
        XCTAssertEqual(history.samples[key]?.last?.used, 50)
        XCTAssertEqual(history.windowPeaks[key], [.init(resetsAt: reset, maxUsed: 66)])
        XCTAssertNil(history.windowPeaks["Antigravity/Gemini Models#5h"])
        XCTAssertNil(history.windowPeaks["Antigravity/Gemini Models#Daily"])

        let nextReset = reset.addingTimeInterval(week)
        history.record(usage(4, reset: nextReset), at: reset)
        XCTAssertEqual(history.windowPeaks[key]?.map(\.maxUsed), [66, 4])

        for index in 2...9 {
            let offset = Double(index) * week
            history.record(usage(Double(index), reset: reset.addingTimeInterval(offset)), at: start.addingTimeInterval(offset))
        }
        XCTAssertEqual(history.windowPeaks[key]?.map(\.maxUsed), (2...9).map(Double.init))
        let restored = try JSONDecoder().decode(QuotaHistory.self, from: JSONEncoder().encode(history))
        XCTAssertEqual(restored.windowPeaks, history.windowPeaks)
        XCTAssertEqual(restored.samples, history.samples)
    }

    func testLegacyQuotaHistoryLoadsSamplesWithoutWindowPeaks() throws {
        let json = #"{"samples":{"Codex#Weekly":[{"at":100,"used":42,"resetsAt":200}]}}"#
        let history = try JSONDecoder().decode(QuotaHistory.self, from: Data(json.utf8))
        XCTAssertEqual(history.samples["Codex#Weekly"]?.first?.used, 42)
        XCTAssertEqual(history.samples["Codex#Weekly"]?.first?.resetsAt, Date(timeIntervalSinceReferenceDate: 200))
        XCTAssertTrue(history.windowPeaks.isEmpty)
    }

    func testPlansNormalizeByTheirOwnWindowAndSortByStatus() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let week: TimeInterval = 7 * 86400
        let reset = now.addingTimeInterval(week * 0.63)
        let hot = quotaRow("Claude", "Weekly", used: 47, resetsAt: reset)
        let other = quotaRow("Claude", "5h", used: 15, resetsAt: now.addingTimeInterval(3600))
        let groups = [
            plan("Grok", [quotaRow("Grok", "Weekly", used: 0, resetsAt: reset)]),
            plan("Cursor", [quotaRow("Cursor", "Weekly", used: 11, resetsAt: now.addingTimeInterval(week * 0.6))]),
            plan("Antigravity", [quotaRow("Antigravity", "Weekly", used: 0, resetsAt: now.addingTimeInterval(week * 0.95)),
                                 quotaRow("Antigravity", "5h", used: 5, resetsAt: now.addingTimeInterval(3600))]),
            plan("Codex", [quotaRow("Codex", "Weekly", used: 45, resetsAt: now.addingTimeInterval(week * 0.5))]),
            plan("OpenCode", [quotaRow("OpenCode", "Monthly", used: 22, resetsAt: now.addingTimeInterval(86400)),
                              quotaRow("OpenCode", "Week", used: 33, resetsAt: now.addingTimeInterval(week * 0.5))]),
            plan("Claude", [other, hot]),
            plan("Muse", [quotaRow("Muse", "Day", used: 40, resetsAt: now.addingTimeInterval(86400 * 0.9))])
        ]
        let peaks: [String: [QuotaHistory.WindowPeak]] = [
            hot.id: [.init(resetsAt: reset.addingTimeInterval(30), maxUsed: 47),
                     .init(resetsAt: reset.addingTimeInterval(-week), maxUsed: 66),
                     .init(resetsAt: reset.addingTimeInterval(-2 * week), maxUsed: 88)]
        ]
        let plans = InsightsEngine.plans(groups: groups, weekSessions: [], peaks: peaks, now: now)
        XCTAssertEqual(plans.map(\.id), ["Muse", "Claude", "Codex", "OpenCode", "Cursor", "Antigravity", "Grok"])
        XCTAssertEqual(plans.map(\.status), [.hot, .hot, .onTrack, .underused, .underused, .fresh, .untouched])
        XCTAssertEqual(plans[0].projectedPercent, 250)
        XCTAssertEqual(plans[1].primaryMetric, "Weekly")
        XCTAssertEqual(try XCTUnwrap(plans[1].paceRatio), 1.27, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(plans[1].projectedPercent), 127.027, accuracy: 0.001)
        XCTAssertEqual(plans[1].subQuotas, [.init(label: "5h", used: 15)])
        XCTAssertEqual(plans[1].lastWindowUnused, 34)
        XCTAssertEqual(plans[3].primaryMetric, "Monthly")
        XCTAssertEqual(try XCTUnwrap(plans[3].paceRatio), 0.228, accuracy: 0.001)
        XCTAssertEqual(plans[3].subQuotas, [.init(label: "Week", used: 33)])
        XCTAssertEqual(plans[3].badgeText, "~77% unused")
        XCTAssertNil(plans[5].paceRatio)
        XCTAssertNil(plans[5].projectedPercent)
        XCTAssertEqual(plans[5].badgeText, "New · 5h 5%")
        XCTAssertEqual(plans[6].badgeText, "Untouched")
    }

    func testPlansStayHotWhenShorterWindowBlowsUnderCalmLongest() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let week: TimeInterval = 7 * 86400
        let month: TimeInterval = 30 * 86400
        let groups = [
            plan("OpenCode", [quotaRow("OpenCode", "Monthly", used: 30, resetsAt: now.addingTimeInterval(month * 0.5)),
                              quotaRow("OpenCode", "Weekly", used: 80, resetsAt: now.addingTimeInterval(week * 0.5)),
                              quotaRow("OpenCode", "5h", used: 10, resetsAt: now.addingTimeInterval(3600))])
        ]
        let plans = InsightsEngine.plans(groups: groups, weekSessions: [], peaks: [:], now: now)
        XCTAssertEqual(plans.count, 1)
        XCTAssertEqual(plans[0].primaryMetric, "Monthly")
        XCTAssertEqual(try XCTUnwrap(plans[0].projectedPercent), 60, accuracy: 0.001)
        XCTAssertEqual(plans[0].status, .hot)
        XCTAssertEqual(plans[0].hotQuotaLabel, "Weekly")
        XCTAssertEqual(plans[0].badgeText, "Weekly hot")
    }

    func testPlansFallbackToLongestThenFirstMetricAndMatchWeeklyEfficiency() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var claude = plan("Claude", [quotaRow("Claude", "Session", used: 1),
                                    quotaRow("Claude", "Monthly", used: 8)])
        claude.plan = "Max"
        let cursor = plan("Cursor", [quotaRow("Cursor", "Included", used: 2),
                                     quotaRow("Cursor", "Extra", used: 10)])
        let sessions = try [
            session("claude", "a", messages: 4, cost: 0.25, input: 4, cacheWrite: 1, cacheRead: 95),
            session("claude", "b", messages: 2, cost: 0.25),
            session("codex", "c", messages: 6, cost: 5)
        ]
        let plans = InsightsEngine.plans(groups: [cursor, claude], weekSessions: sessions, peaks: [:], now: now)
        XCTAssertEqual(plans.map(\.primaryMetric), ["Included", "Monthly"])
        XCTAssertEqual(plans.map(\.status), [.unknown, .unknown])
        XCTAssertEqual(plans[0].badgeText, "No pace")
        XCTAssertNil(plans[1].paceRatio)
        XCTAssertEqual(plans[1].subtitle, "Max")
        XCTAssertEqual(plans[1].weekSpend, 0.5)
        XCTAssertEqual(plans[1].weekMessages, 6)
        XCTAssertEqual(try XCTUnwrap(plans[1].costPerMessage), 0.0833, accuracy: 0.0001)
        XCTAssertEqual(plans[1].cacheHitPercent, 95)
        XCTAssertNil(plans[0].costPerMessage)
        XCTAssertNil(plans[0].cacheHitPercent)
    }

    func testAuditEdgeCasesFreeResetDuplicateAccountsAndStalePeaks() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let week: TimeInterval = 7 * 86400
        let reset = now.addingTimeInterval(week * 0.5)

        // Free reset: sharp drop on same reset window starts a new peak.
        var history = QuotaHistory()
        let makeCard: (Double) -> [ProviderUsage] = { used in
            [ProviderUsage(provider: "Codex", plan: "Plus", account: nil,
                           metrics: [.init(label: "Weekly", usedPercent: used, remainingPercent: 100 - used,
                                           remainingLabel: nil, resetsAt: reset)], resetCredits: nil)]
        }
        history.record(makeCard(80), at: now)
        history.record(makeCard(5), at: now.addingTimeInterval(600))
        XCTAssertEqual(history.windowPeaks["Codex#Weekly"]?.map(\.maxUsed), [80, 5])

        // Duplicate provider accounts do not double-count shared local sessions,
        // and peaks older than ~1.6 windows are ignored for "last window".
        var claudeA = plan("Claude", [quotaRow("Claude", "Weekly", used: 40, resetsAt: reset)])
        claudeA.id = "Claude/Work"
        var claudeB = plan("Claude", [quotaRow("Claude", "Weekly", used: 20, resetsAt: reset)])
        claudeB.id = "Claude/Personal"
        let stalePeak: [String: [QuotaHistory.WindowPeak]] = [
            "Claude#Weekly": [.init(resetsAt: reset.addingTimeInterval(-3 * week), maxUsed: 90)]
        ]
        let sessions = try [session("claude", "s1", messages: 4, cost: 2, input: 10, cacheRead: 90)]
        let plans = InsightsEngine.plans(groups: [claudeA, claudeB], weekSessions: sessions, peaks: stalePeak, now: now)
        XCTAssertEqual(plans.count, 2)
        XCTAssertNil(plans[0].costPerMessage)
        XCTAssertNil(plans[1].costPerMessage)
        XCTAssertNil(plans[0].lastWindowUnused)
    }

    func testWasteAggregatesTinyChatsAndWeightedCacheHits() throws {
        let sessions = try [
            session("claude", "low", messages: 2, cost: 0.10),
            session("codex", "large", messages: 3, cost: 10, input: 10, cacheRead: 190),
            session("claude", "tiny", messages: 1, cost: 2, input: 15, cacheWrite: 15, cacheRead: 10),
            session("antigravity-cli", "one", messages: 2, cost: 3, input: 20, cacheRead: 20),
            session("antigravity-extension", "two", messages: 0, cost: 1),
            session("codex", "cold", messages: 2, cost: 0.50, cacheWrite: 10),
            session("cursor", "boundary", messages: 1, cost: 0.05, input: 10),
            session("cursor", "free", messages: 1, cost: 0)
        ]
        let waste = InsightsEngine.waste(sessions: sessions)
        XCTAssertEqual(waste.totalSessions, 8)
        XCTAssertEqual(waste.totalSpend, 16.65, accuracy: 0.0001)
        XCTAssertEqual(waste.tinyCount, 6)
        XCTAssertEqual(waste.tinySpend, 6.65, accuracy: 0.0001)
        XCTAssertEqual(waste.tinyPercent, 100 * 6.65 / 16.65, accuracy: 0.0001)
        XCTAssertEqual(waste.coldCacheCount, 2)
        XCTAssertEqual(waste.coldCacheSpend, 2.50)
        XCTAssertEqual(try XCTUnwrap(waste.overallCacheHitPercent), 100 * 220 / 300, accuracy: 0.0001)
        XCTAssertEqual(waste.byProvider.map(\.displayName), ["Antigravity", "Claude Code", "Codex", "Cursor"])
        XCTAssertEqual(waste.byProvider.first, .init(id: "Antigravity", displayName: "Antigravity",
                                                     providerKey: "antigravity", spend: 4, count: 2))
        XCTAssertEqual(waste.topTinySessions.map(\.sessionId), ["one", "tiny", "two", "cold", "low"])
        let empty = InsightsEngine.waste(sessions: [])
        XCTAssertEqual(empty.tinyPercent, 0)
        XCTAssertNil(empty.overallCacheHitPercent)
        XCTAssertTrue(empty.byProvider.isEmpty)
    }

    func testSpendTrendAggregatesDaysToolsAndTokens() throws {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        let now = try XCTUnwrap(f.date(from: "2026-12-02"))
        let json = """
        {
          "contributions": [
            {
              "date": "2026-12-01",
              "totals": {"tokens": 3000, "cost": 30.0, "messages": 12},
              "clients": [
                {"client": "claude", "modelId": "claude-opus-5-5", "cost": 20.0, "messages": 8,
                 "tokens": {"input": 500, "output": 500, "cacheRead": 1000, "cacheWrite": 0, "reasoning": 0}},
                {"client": "codex", "modelId": "gpt-6-luna", "cost": 10.0, "messages": 4,
                 "tokens": {"input": 400, "output": 600, "cacheRead": 0, "cacheWrite": 0, "reasoning": 0}}
              ]
            },
            {
              "date": "2026-12-02",
              "totals": {"tokens": 5000, "cost": 70.0, "messages": 20},
              "clients": [
                {"client": "claude", "modelId": "claude-sonnet-5-5", "cost": 70.0, "messages": 20}
              ]
            }
          ]
        }
        """
        let report = try JSONDecoder().decode(GraphReport.self, from: Data(json.utf8))
        let trend = SpendTrendData.build(from: report.contributions, count: 7, now: now)

        XCTAssertEqual(trend.dates.count, 7)
        XCTAssertEqual(trend.totalCost, 100.0, accuracy: 0.001)
        XCTAssertEqual(trend.totalTokens, 8000)
        XCTAssertEqual(trend.totalMessages, 32)
        XCTAssertEqual(trend.peakDayCost, 70.0, accuracy: 0.001)
        XCTAssertEqual(trend.yMax, 100.0)
        XCTAssertEqual(trend.tools.map(\.id), ["Claude Code", "Codex"])
        XCTAssertEqual(trend.tools[0].cost, 90.0, accuracy: 0.001)
        XCTAssertEqual(trend.tools[0].share, 90.0, accuracy: 0.001)
        XCTAssertEqual(trend.tools[0].tokens, 2000)
        XCTAssertEqual(trend.tools[0].daily, [0, 0, 0, 0, 0, 20, 70])
        XCTAssertEqual(trend.tools[1].daily, [0, 0, 0, 0, 0, 10, 0])

        let dec1 = try XCTUnwrap(f.date(from: "2026-12-01"))
        let nov29 = try XCTUnwrap(f.date(from: "2026-11-29"))
        XCTAssertEqual(UsageStore.graphDay(in: report.contributions, on: dec1)?.totals.cost, 30.0)
        XCTAssertNil(UsageStore.graphDay(in: report.contributions, on: nov29))
    }

    private func quotaRow(_ provider: String, _ label: String, used: Double, resetsAt: Date? = nil) -> LimitRow {
        .init(id: provider + "#" + label, metric: label, remaining: 100 - used, used: used,
              resetsAt: resetsAt, runsOutIn: nil, pace: nil, rawLabel: label)
    }

    private func plan(_ provider: String, _ rows: [LimitRow]) -> LimitGroup {
        .init(id: provider, provider: provider, group: nil, plan: nil, rows: rows)
    }

    private func session(_ client: String, _ id: String, messages: Int, cost: Double,
                         input: Int = 0, cacheWrite: Int = 0, cacheRead: Int = 0) throws -> SessionRow {
        let json = """
        {"client":"\(client)","sessionId":"\(id)","messageCount":\(messages),"cost":\(cost),
         "input":\(input),"cacheWrite":\(cacheWrite),"cacheRead":\(cacheRead)}
        """
        return try JSONDecoder().decode(SessionRow.self, from: Data(json.utf8))
    }
}
