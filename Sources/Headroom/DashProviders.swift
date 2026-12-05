import SwiftUI

// Rings · Providers dashboard. Three pages under one pill bar:
// Providers (a ring tile per provider, its limits next to today's spend),
// Spend (a donut by model, spend by tool, the last 7 days) and Agents
// (running now, then today's sessions by tool). Hovering shows details;
// clicking a tile opens it; clicking a session opens its page. Clicking a
// By tool row filters Spend to that tool; its chevron jumps to the Agents
// page filtered the same way.

/// What the pointer rests on, shared so the dashboard can lift that row above
/// its neighbours. Automation sets it too ("hover:limit:0:1", "hover:week:3").
@MainActor @Observable
final class ProvidersHover {
    static let shared = ProvidersHover()
    var key: String?
    /// Set by automation; real hovers never clear it.
    var forced: String?

    func isOn(_ k: String) -> Bool { (forced ?? key) == k }

    private var pending: DispatchWorkItem?

    /// Tooltips wait a moment so a pointer passing through does not flash them.
    func enter(_ k: String, delay: Double = 0.25) {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            withAnimation(.easeOut(duration: 0.14)) { self?.key = k }
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func leave(_ k: String) {
        pending?.cancel()
        if key == k { withAnimation(.easeOut(duration: 0.12)) { key = nil } }
    }
}

enum ProvidersPage: String, CaseIterable {
    case providers = "Providers", spend = "Spend", agents = "Agents"
}

struct DashProviders: View {
    @Environment(UsageStore.self) private var store
    var appeared: Bool
    var onSelect: (SessionRow) -> Void

    @State private var page: ProvidersPage = ProcessInfo.processInfo.environment["HEADROOM_DASHTAB"]
        .flatMap { v in ProvidersPage.allCases.first { $0.rawValue.lowercased() == v } } ?? .providers
    /// Screenshot helper: `HEADROOM_OPEN_TILE=1` opens the first tile.
    @State private var open: String? = ProcessInfo.processInfo.environment["HEADROOM_OPEN_TILE"] != nil ? "__first__" : nil
    /// Day picked in the Spend week chart (start of day); nil shows today.
    @State private var spendDay: Date?
    /// Tool picked in Spend's "By tool" list (display name); nil shows all.
    @State private var spendTool: String?
    /// Tool filter carried to the Agents page by the jump; cleared there.
    @State private var agentsTool: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ProvidersBar(page: $page, today: barTotal, label: barLabel)
            Group {
                switch page {
                case .providers: ProvidersPageView(appeared: appeared, onSelect: onSelect, open: $open)
                case .spend: ProvidersSpend(appeared: appeared, selectedDay: $spendDay, tool: $spendTool, onAgentsJump: jumpToAgents)
                case .agents: ProvidersAgents(onSelect: onSelect, toolFilter: agentsTool, onClearTool: clearAgentsTool)
                }
            }
            .id(page)
            .transition(.opacity)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .animation(.smooth(duration: 0.25), value: page)
        .onReceive(NotificationCenter.default.publisher(for: .headroomCommand)) { note in
            command(note.object as? String ?? "")
        }
        .onReceive(NotificationCenter.default.publisher(for: .headroomPanelClosed)) { _ in
            ProvidersHover.shared.key = nil
            spendDay = nil
            spendTool = nil
            agentsTool = nil
        }
        // Picking another day (week pick or "day:") refilters from scratch.
        .onChange(of: spendDay) { _, _ in
            if spendTool != nil { withAnimation(.smooth(duration: 0.25)) { spendTool = nil } }
        }
    }

    /// Cost shown at the right of the pill bar: the picked day on Spend, else today.
    private var barTotal: Double? {
        guard page == .spend, let spendDay, !Calendar.current.isDateInToday(spendDay) else {
            return store.today?.totals.cost
        }
        return store.graphDay(on: spendDay)?.totals.cost ?? 0
    }

    private var barLabel: String {
        guard page == .spend, let spendDay, !Calendar.current.isDateInToday(spendDay) else { return "today" }
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("EEE d")
        return f.string(from: spendDay).lowercased()
    }

    /// The chevron on a filtered tool row: Agents, filtered to that tool.
    private func jumpToAgents(_ tool: String) {
        withAnimation(.smooth(duration: 0.25)) {
            agentsTool = tool
            page = .agents
        }
    }

    /// The x on the Agents header: all tools again; Spend keeps its filter.
    private func clearAgentsTool() {
        withAnimation(.smooth(duration: 0.25)) { agentsTool = nil }
    }

    /// The Spend page's day on show, as clients: the picked one, else today.
    private var spendDayClients: [GraphDay.ClientModel] {
        if let spendDay { return store.graphDay(on: spendDay)?.clients ?? [] }
        return store.today?.clients ?? []
    }

    /// The By tool rows for the shown day, shared by the automation index.
    private var spendToolRows: [SpendTools.Row] { SpendTools.rows(spendDayClients) }

    /// The agents jump is offered only for today, like the row's chevron.
    private var spendShowsToday: Bool {
        spendDay.map { Calendar.current.isDateInToday($0) } ?? true
    }

    /// Automation: "page:spend", "tile:1", "tile:none", "hover:week:3", "hover:none",
    /// "day:3", "day:none", "tool:0" (filter Spend to By tool row 0; "tool:none"
    /// clears), "toolagents:0" (pick By tool row 0 and jump to the Agents page
    /// filtered to it, offered like the chevron while the shown day is today).
    private func command(_ c: String) {
        if c.hasPrefix("page:"), let p = ProvidersPage.allCases.first(where: { $0.rawValue.lowercased() == c.dropFirst(5) }) {
            withAnimation(.smooth(duration: 0.25)) { page = p }
        } else if c.hasPrefix("tile:") {
            let arg = String(c.dropFirst(5))
            let groups = store.limitGroups
            withAnimation(.smooth(duration: 0.3)) {
                open = Int(arg).flatMap { groups.indices.contains($0) ? groups[$0].id : nil }
            }
        } else if c.hasPrefix("hover:") {
            let arg = String(c.dropFirst(6))
            withAnimation(.easeOut(duration: 0.14)) { ProvidersHover.shared.forced = arg == "none" ? nil : arg }
        } else if c.hasPrefix("day:") {
            let arg = String(c.dropFirst(4))
            let series = store.weekSeries
            withAnimation(.smooth(duration: 0.25)) {
                if let i = Int(arg), series.indices.contains(i) {
                    let day = series[i].date
                    spendDay = Calendar.current.isDateInToday(day) ? nil : day
                } else {
                    spendDay = nil
                }
            }
        } else if c.hasPrefix("tool:") {
            let arg = String(c.dropFirst(5))
            let rows = spendToolRows
            withAnimation(.smooth(duration: 0.25)) {
                if let i = Int(arg), rows.indices.contains(i) {
                    spendTool = rows[i].id
                } else {
                    spendTool = nil
                }
            }
        } else if c.hasPrefix("toolagents:") {
            let arg = String(c.dropFirst(11))
            let rows = spendToolRows
            guard let i = Int(arg), rows.indices.contains(i), spendShowsToday else { return }
            withAnimation(.smooth(duration: 0.25)) {
                spendTool = rows[i].id
                agentsTool = rows[i].id
                page = .agents
            }
        }
    }
}

// MARK: - Pill bar

fileprivate struct ProvidersBar: View {
    @Binding var page: ProvidersPage
    var today: Double?
    var label: String = "today"
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 2) {
            ForEach(ProvidersPage.allCases, id: \.self) { p in
                let on = p == page
                Button {
                    withAnimation(.smooth(duration: 0.25)) { page = p }
                } label: {
                    Text(p.rawValue)
                        .font(.system(size: 12, weight: on ? .semibold : .medium))
                        .foregroundStyle(on ? .primary : .secondary)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 5)
                        .background {
                            if on {
                                Capsule().fill(Color.primary.opacity(0.08))
                                    .matchedGeometryEffect(id: "providers-page", in: ns)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
            if let today {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(Fmt.money(today))
                        .font(.system(size: 12, weight: .semibold))
                        .monospacedDigit()
                        .contentTransition(.numericText(value: today))
                    Text(label).font(.system(size: 10.5)).foregroundStyle(.secondary)
                }
            }
        }
    }
}

// MARK: - Providers page

fileprivate struct ProvidersPageView: View {
    @Environment(UsageStore.self) private var store
    var appeared: Bool
    var onSelect: (SessionRow) -> Void
    @Binding var open: String?
    private let hover = ProvidersHover.shared

    var body: some View {
        let groups = store.limitGroups
        let rows = layoutRows(groups)
        VStack(alignment: .leading, spacing: 12) {
            if groups.isEmpty {
                Placeholder(text: store.isRefreshingUsage ? "Reading quotas…" : "No quota data yet")
            }
            if let watch = watchLine(groups) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10))
                    Text(watch).lineLimit(1)
                }
                .font(.system(size: 11))
                .foregroundStyle(Theme.amber)
            }
            VStack(spacing: 8) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    Group {
                        if row.count == 1, row[0].group.id == open {
                            tile(row[0], side: .leading)
                        } else {
                            HStack(alignment: .top, spacing: 8) {
                                ForEach(Array(row.enumerated()), id: \.element.group.id) { i, item in
                                    tile(item, side: i == 0 ? .leading : .trailing)
                                        .zIndex(holdsHover(item.index) ? 1 : 0)
                                }
                                if row.count == 1 { Color.clear.frame(maxWidth: .infinity, maxHeight: 0) }
                            }
                        }
                    }
                    .zIndex(row.contains { holdsHover($0.index) } ? 1 : 0)
                }
            }
            ProblemRows()
        }
        .animation(.smooth(duration: 0.3), value: open)
        .onAppear { openFirstIfAsked() }
        .onChange(of: store.limitGroups.first?.id) { _, _ in openFirstIfAsked() }
    }

    private func openFirstIfAsked() {
        if open == "__first__", let first = store.limitGroups.first?.id { open = first }
    }

    /// A tile whose limit tooltip is showing sits above the tiles below it.
    private func holdsHover(_ index: Int) -> Bool {
        (hover.forced ?? hover.key)?.hasPrefix("limit:\(index):") == true
    }

    private func tile(_ item: (index: Int, group: LimitGroup), side: HorizontalAlignment) -> some View {
        let g = item.group
        return ProvidersTile(index: item.index, group: g, sessions: sessions(for: g), now: store.now,
                             appeared: appeared, expanded: open == g.id, side: side, onSelect: onSelect) {
            open = open == g.id ? nil : g.id
        }
        .frame(maxWidth: .infinity)
    }

    /// Pairs of tiles; the open one sits alone on a full-width row.
    private func layoutRows(_ groups: [LimitGroup]) -> [[(index: Int, group: LimitGroup)]] {
        var rows: [[(index: Int, group: LimitGroup)]] = []
        var pending: [(index: Int, group: LimitGroup)] = []
        for (i, g) in groups.enumerated() {
            if g.id == open {
                if !pending.isEmpty { rows.append(pending); pending = [] }
                rows.append([(i, g)])
            } else {
                pending.append((i, g))
                if pending.count == 2 { rows.append(pending); pending = [] }
            }
        }
        if !pending.isEmpty { rows.append(pending) }
        return rows
    }

    /// Today's sessions for a tile. Sessions carry no account, so they stay
    /// at provider level; Antigravity's are its Gemini/antigravity clients.
    private func sessions(for g: LimitGroup) -> [SessionRow] {
        let p = g.provider.lowercased()
        return store.sessions.filter { s in
            let c = s.client.lowercased()
            if p.contains("antigravity") {
                return c.contains("gemini") || c.contains("antigravity")
            }
            if p.contains("claude") { return c.contains("claude") }
            if p.contains("codex") { return c.contains("codex") }
            if p.contains("grok") { return c.contains("grok") }
            if p.contains("muse") { return c.contains("muse") }
            if p.contains("opencode") { return c.contains("opencode") }
            if p.contains("cursor") { return c.contains("cursor") }
            return false
        }
    }

    private func watchLine(_ groups: [LimitGroup]) -> String? {
        let soon = groups.flatMap { g in g.rows.map { (g, $0) } }
            .filter { $0.1.warning != nil && $0.1.remaining >= 0.5 }
            .min { ($0.1.warning ?? 0) < ($1.1.warning ?? 0) }
        guard let (g, r) = soon, let out = r.warning else { return nil }
        let who = g.isMultiAccount ? (r.accountLabel.map(ProvidersTile.shortAccount) ?? g.provider) : g.provider
        return "\(who) \(r.metric.lowercased()) runs out in \(Fmt.about(out)) at this pace."
    }
}

fileprivate struct ProvidersTile: View {
    var index: Int
    var group: LimitGroup
    var sessions: [SessionRow]
    var now: Date
    var appeared: Bool
    var expanded: Bool
    var side: HorizontalAlignment
    var onSelect: (SessionRow) -> Void
    var toggle: () -> Void
    @State private var hovering = false
    private let hover = ProvidersHover.shared

    private var spend: Double { sessions.reduce(0) { $0 + $1.cost } }
    private var tileKey: String { "tile:\(index)" }
    private var tint: Color { ProviderPalette.color(for: group.provider) }
    private var lit: Bool { hovering || hover.isOn(tileKey) || expanded }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if !expanded {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(group.rows.enumerated()), id: \.element.id) { i, row in limitLine(row, i) }
                    if group.isMultiAccount {
                        Text("Lowest of \(group.accounts.count) \(group.accountsNoun) · tap for each one")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .padding(.top, 1)
                    }
                }
                .zIndex((hover.forced ?? hover.key)?.hasPrefix("limit:\(index):") == true ? 1 : 0)
            }
            Spacer(minLength: 0)
            Rectangle().fill(Theme.hairline).frame(height: 1)
            stats
            if expanded { detail.transition(.opacity) }
        }
        .padding(11)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(lit ? 0.07 : 0.045))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(lit ? 0.08 : 0), lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onTapGesture { toggle() }
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hovering = h } }
        .opacity(appeared ? 1 : 0)
        .offset(y: appeared ? 0 : 6)
        .animation(.smooth(duration: 0.4), value: appeared)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 9) {
            ProviderRings(group: group, size: expanded ? 64 : 52, stroke: 4, logo: expanded ? 22 : 18, animateIn: appeared)
            VStack(alignment: .leading, spacing: 1) {
                Text(group.provider)
                    .font(.system(size: expanded ? 14 : 12.5, weight: .semibold))
                    .lineLimit(1)
                Text(headerSubtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                if group.isMultiAccount {
                    Text("\(group.accounts.count) \(group.accountsNoun)")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(tint)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 6).padding(.vertical, 1.5)
                        .background(Capsule().fill(tint.opacity(0.12)))
                        .padding(.top, 2)
                }
                if !group.isMultiAccount, group.freeResets > 0 {
                    Text("\(group.freeResets) free reset\(group.freeResets == 1 ? "" : "s")")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .padding(.horizontal, 6).padding(.vertical, 1.5)
                        .background(Capsule().fill(Color.primary.opacity(0.06)))
                        .padding(.top, 2)
                }
            }
            .padding(.top, 3)
            .layoutPriority(1)
            Spacer(minLength: 0)
            Image(systemName: "chevron.down")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.secondary)
                .rotationEffect(.degrees(expanded ? 180 : 0))
                .opacity(lit ? 1 : 0)
                .padding(.top, 4)
        }
        // Fixed height so the limit rows start at the same y in every tile,
        // even when one header wraps or carries the free-reset pill.
        .frame(height: expanded ? 64 : 52, alignment: .top)
    }

    /// Collapsed subtitle: the plan when accounts share one; with several
    /// accounts and mixed plans, the account count carries the meaning.
    private var headerSubtitle: String {
        if group.isMultiAccount {
            // Both plans live in the open tile; collapsed shows the first.
            return group.plan ?? group.accounts.first?.plan ?? ""
        }
        return [group.accounts.first?.label, group.plan].compactMap { $0 }.joined(separator: " · ")
    }

    /// "steven@personal.example" → "steven (personal)", for one-line warnings.
    static func shortAccount(_ label: String) -> String {
        guard let at = label.firstIndex(of: "@") else { return label }
        let domain = label[label.index(after: at)...].split(separator: ".").first.map(String.init) ?? ""
        return domain.isEmpty ? String(label[..<at]) : "\(label[..<at]) (\(domain))"
    }

    private func limitLine(_ row: LimitRow, _ i: Int) -> some View {
        let level = Level(remaining: row.remaining)
        let key = "limit:\(index):\(i)"
        let on = hover.isOn(key)
        return HStack(spacing: 4) {
            Text(row.metric).foregroundStyle(on ? .primary : .secondary).lineLimit(1)
            Spacer(minLength: 2)
            Text(Fmt.percent(row.remaining))
                .fontWeight(.semibold)
                .monospacedDigit()
                .foregroundStyle(Theme.text(for: level))
                .contentTransition(.numericText(value: row.remaining))
            Text(row.resetsAt.map { providersShortReset($0, now: now) } ?? "")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(minWidth: 34, alignment: .trailing)
        }
        .font(.system(size: 10.5))
        .padding(.horizontal, 4).padding(.vertical, 1.5)
        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.primary.opacity(on ? 0.07 : 0)))
        .padding(.horizontal, -4)
        .contentShape(Rectangle())
        .onHover { h in h ? hover.enter(key) : hover.leave(key) }
        .overlay(alignment: side == .leading ? .topLeading : .topTrailing) {
            if on {
                LimitTip(row: row, group: group, now: now)
                    .offset(y: 22)
                    .transition(.opacity.combined(with: .offset(y: -3)))
                    .allowsHitTesting(false)
            }
        }
        .zIndex(on ? 1 : 0)
    }

    private var stats: some View {
        HStack(spacing: 0) {
            stat(sessions.isEmpty ? "—" : Fmt.money(spend), "today")
            Spacer(minLength: 4)
            stat(sessions.isEmpty ? "—" : "\(sessions.count)", sessions.count == 1 ? "session" : "sessions")
        }
    }

    private func stat(_ value: String, _ label: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(value)
                .font(.system(size: 11, weight: .semibold))
                .monospacedDigit()
                .contentTransition(.numericText())
            Text(label).font(.system(size: 10)).foregroundStyle(.secondary)
        }
    }

    // MARK: Open tile

    /// One account's heading inside the open tile: who it is, its plan, and
    /// the tightest limit it has, so the two accounts read at a glance.
    private func accountHeader(_ account: AccountGroup) -> some View {
        HStack(spacing: 7) {
            Circle().fill(tint.opacity(0.9)).frame(width: 7, height: 7)
            Text(account.label ?? group.provider)
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
            if let plan = account.plan, plan != group.plan || group.isMultiAccount {
                Text(plan)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6).padding(.vertical, 1.5)
                    .background(Capsule().fill(Color.primary.opacity(0.06)))
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if account.freeResets > 0 {
                Text("\(account.freeResets) free reset\(account.freeResets == 1 ? "" : "s")")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Text("\(Fmt.percent(account.lowest)) left")
                .font(.system(size: 10.5, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(Theme.text(for: Level(remaining: account.lowest)))
        }
    }

    private var detail: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(group.accounts.enumerated()), id: \.element.id) { accountIndex, account in
                VStack(alignment: .leading, spacing: 11) {
                    if group.isMultiAccount || account.label != nil { accountHeader(account) }
                    ForEach(account.rows) { row in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(row.metric).font(.system(size: 11.5, weight: .medium))
                                Spacer()
                                Text("\(Fmt.percent(row.remaining)) left")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(Theme.text(for: Level(remaining: row.remaining)))
                            }
                            PaceBar(row: row, animateIn: appeared, provider: group.provider)
                            Text(paceSentence(row, now: now))
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                if accountIndex < group.accounts.count - 1 {
                    Rectangle().fill(Theme.hairline).frame(height: 1)
                }
            }
            if !models.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    SectionHeader(title: "Models today", trailing: nil)
                    ForEach(models, id: \.name) { m in
                        VStack(spacing: 3) {
                            HStack {
                                Text(Fmt.model(m.name)).foregroundStyle(.secondary).lineLimit(1)
                                Spacer()
                                Text(Fmt.money(m.cost)).monospacedDigit()
                            }
                            .font(.system(size: 11))
                            GeometryReader { geo in
                                Capsule().fill(tint.opacity(0.16))
                                    .overlay(alignment: .leading) {
                                        Capsule().fill(ProviderPalette.color(for: group.provider))
                                            .frame(width: geo.size.width * (appeared ? m.cost / max(spend, 0.01) : 0))
                                    }
                            }
                            .frame(height: 3)
                        }
                    }
                }
            }
            if !sessions.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    SectionHeader(title: "Latest sessions", trailing: "\(sessions.count) today").padding(.bottom, 2)
                    ForEach(recent) { s in
                        Button { onSelect(s) } label: {
                            HStack(spacing: 8) {
                                Text(Redact.project(s.projectName)).lineLimit(1)
                                Spacer(minLength: 6)
                                Text(Fmt.model(s.primaryModel)).foregroundStyle(.secondary).lineLimit(1)
                                Text(Fmt.money(s.cost)).monospacedDigit().frame(minWidth: 40, alignment: .trailing)
                                Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold)).foregroundStyle(.tertiary)
                            }
                            .font(.system(size: 11))
                            .padding(.vertical, 4)
                            .hoverRow()
                        }
                        .buttonStyle(.plain)
                    }
                }
            } else {
                Text("No sessions today.").font(.system(size: 10.5)).foregroundStyle(.secondary)
            }
        }
    }

    private var models: [(name: String, cost: Double)] {
        var by: [String: Double] = [:]
        for s in sessions { by[s.primaryModel, default: 0] += s.cost }
        return by.map { (name: $0.key, cost: $0.value) }.sorted { $0.cost > $1.cost }.prefix(4).map { $0 }
    }

    private var recent: [SessionRow] {
        Array(sessions.sorted { $0.lastActiveMs > $1.lastActiveMs }.prefix(4))
    }
}

/// The card that floats under a limit while the pointer rests on it.
fileprivate struct LimitTip: View {
    var row: LimitRow
    var group: LimitGroup
    var now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text([group.provider, row.accountLabel].compactMap { $0 }.joined(separator: " · ") + " · \(row.metric)")
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text("\(Fmt.percent(row.remaining)) left")
                    .font(.system(size: 11, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Theme.text(for: Level(remaining: row.remaining)))
            }
            PaceBar(row: row, animateIn: true, provider: group.provider)
            Text(paceSentence(row, now: now))
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(width: 228, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .windowBackgroundColor))
                .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
        )
    }
}

// MARK: - Spend page

/// Pure By-tool helpers, so the Spend list, its filter and the automation
/// index all see the same rows.
enum SpendTools {
    struct Row: Equatable {
        /// Display name, as Fmt.client renders the raw client.
        var id: String
        var cost: Double
        var messages: Int
    }

    /// Cost and messages per tool for one day's clients, costliest first.
    static func rows(_ clients: [GraphDay.ClientModel]) -> [Row] {
        var by: [String: (Double, Int)] = [:]
        for c in clients {
            let key = Fmt.client(c.client)
            by[key, default: (0, 0)].0 += c.cost
            by[key, default: (0, 0)].1 += c.messages
        }
        return by.map { Row(id: $0.key, cost: $0.value.0, messages: $0.value.1) }
            .filter { $0.cost > 0 }
            .sorted { $0.cost != $1.cost ? $0.cost > $1.cost : $0.id < $1.id }
    }

    /// The clients behind one tool, by display name; nil keeps them all.
    static func filtered(_ clients: [GraphDay.ClientModel], tool: String?) -> [GraphDay.ClientModel] {
        guard let tool else { return clients }
        return clients.filter { Fmt.client($0.client) == tool }
    }
}

fileprivate struct ProvidersSlice: Identifiable {
    var id: String
    var name: String
    var cost: Double
    var color: Color
}

fileprivate struct ProvidersSpend: View {
    @Environment(UsageStore.self) private var store
    var appeared: Bool
    @Binding var selectedDay: Date?
    /// Tool picked in the By tool list (display name); nil shows all tools.
    @Binding var tool: String?
    /// The chevron on the picked row: switch to Agents filtered to that tool.
    var onAgentsJump: (String) -> Void
    private let hover = ProvidersHover.shared

    /// The day on show: the picked one, or today when none is picked.
    private var day: GraphDay? {
        if let selectedDay { return store.graphDay(on: selectedDay) }
        return store.today
    }

    private var isPickedPastDay: Bool {
        selectedDay.map { !Calendar.current.isDateInToday($0) } ?? false
    }

    private static let pickedDayFormat: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("EEEE d")
        return f
    }()

    /// Donut and model list, from the clients the tool filter leaves.
    private var slices: [ProvidersSlice] {
        slices(from: SpendTools.filtered(day?.clients ?? [], tool: tool))
    }

    private func slices(from clients: [GraphDay.ClientModel]) -> [ProvidersSlice] {
        var byModel: [String: Double] = [:]
        for c in clients { byModel[c.modelId, default: 0] += c.cost }
        let sorted = byModel.filter { $0.value > 0 }.sorted { $0.value > $1.value }
        let top = Array(sorted.prefix(5))
        let rest = sorted.dropFirst(5).reduce(0) { $0 + $1.value }
        var seen: [String: Int] = [:]
        var out = top.map { entry -> ProvidersSlice in
            let key = ProviderPalette.key(for: entry.key)
            let step = seen[key, default: 0]
            seen[key] = step + 1
            return ProvidersSlice(id: entry.key, name: Fmt.model(entry.key), cost: entry.value,
                                  color: ProviderPalette.color(key: key, step: step))
        }
        if rest > 0 {
            out.append(ProvidersSlice(id: "_other", name: "Other", cost: rest,
                                      color: ProviderPalette.color(key: "other", step: 0)))
        }
        return out
    }

    /// The By tool list always shows every tool; picking one filters.
    private var tools: [SpendTools.Row] {
        SpendTools.rows(day?.clients ?? [])
    }

    private var hoveredSlice: Int? {
        guard let k = hover.forced ?? hover.key, k.hasPrefix("slice:") else { return nil }
        return Int(k.dropFirst(6))
    }

    var body: some View {
        let slices = slices
        let total = slices.reduce(0) { $0 + $1.cost }
        let focus = hoveredSlice.flatMap { slices.indices.contains($0) ? slices[$0] : nil }
        let tools = tools
        let toolMax = max(tools.first?.cost ?? 1, 0.01)
        let picked = tool.flatMap { t in tools.first { $0.id == t } }
        let centreCost = focus?.cost ?? (tool == nil ? day?.totals.cost ?? total : picked?.cost ?? total)
        let centreSub = focus?.name
            ?? (tool != nil ? "\(Fmt.count(picked?.messages ?? 0)) msgs" : Fmt.tokens(day?.totals.tokens ?? 0))

        VStack(alignment: .leading, spacing: 16) {
            if isPickedPastDay, let selectedDay {
                HStack(spacing: 6) {
                    Image(systemName: "calendar").font(.system(size: 10.5))
                    Text(Self.pickedDayFormat.string(from: selectedDay))
                        .font(.system(size: 11.5, weight: .semibold))
                    Text("· \(Fmt.money(day?.totals.cost ?? 0)) · \(Fmt.tokens(day?.totals.tokens ?? 0))")
                        .font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
                    Spacer(minLength: 4)
                    Button {
                        withAnimation(.smooth(duration: 0.25)) { self.selectedDay = nil }
                    } label: {
                        Text("Today")
                            .font(.system(size: 10.5, weight: .medium))
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Capsule().fill(Color.primary.opacity(0.08)))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            HStack(alignment: .center, spacing: 18) {
                ZStack {
                    ProvidersDonut(slices: slices, total: total, appeared: appeared, focus: hoveredSlice)
                    VStack(spacing: 1) {
                        Text(Fmt.money(centreCost))
                            .font(.system(size: 24, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .contentTransition(.numericText())
                        Text(centreSub)
                            .font(.system(size: 10.5))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .frame(maxWidth: 90)
                    }
                    .animation(.smooth(duration: 0.2), value: hoveredSlice)
                }
                .frame(width: 130, height: 130)

                VStack(alignment: .leading, spacing: 4) {
                    if slices.isEmpty {
                        Text(isPickedPastDay ? "No spend that day" : "No spend yet today")
                            .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    }
                    ForEach(Array(slices.enumerated()), id: \.element.id) { i, s in
                        let key = "slice:\(i)"
                        let dim = hoveredSlice != nil && hoveredSlice != i
                        HStack(spacing: 6) {
                            Circle().fill(s.color).frame(width: 8, height: 8)
                            Text(s.name).font(.system(size: 11.5)).lineLimit(1)
                            Spacer(minLength: 4)
                            Text(Fmt.money(s.cost))
                                .font(.system(size: 11.5, weight: .medium)).monospacedDigit()
                            Text(total > 0 ? "\(Int((s.cost / total * 100).rounded()))%" : "")
                                .font(.system(size: 10.5)).monospacedDigit()
                                .foregroundStyle(.secondary)
                                .frame(width: 28, alignment: .trailing)
                        }
                        .padding(.vertical, 1.5)
                        .opacity(dim ? 0.4 : 1)
                        .contentShape(Rectangle())
                        .onHover { h in h ? hover.enter(key, delay: 0) : hover.leave(key) }
                    }
                }
                .frame(maxWidth: .infinity)
            }

            if !tools.isEmpty {
                VStack(alignment: .leading, spacing: 7) {
                    toolHeader
                    ForEach(Array(tools.enumerated()), id: \.element.id) { i, t in
                        toolRow(t, index: i, max: toolMax)
                    }
                }
            }

            ProvidersWeek(series: store.weekSeries, appeared: appeared, selectedDay: $selectedDay)
        }
        .animation(.smooth(duration: 0.25), value: selectedDay)
        .animation(.smooth(duration: 0.25), value: tool)
    }

    /// Section header, plus the clear chip once a tool is picked.
    private var toolHeader: some View {
        HStack(spacing: 6) {
            Text("BY TOOL")
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.7)
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            if let tool {
                Button {
                    withAnimation(.smooth(duration: 0.25)) { self.tool = nil }
                } label: {
                    HStack(spacing: 4) {
                        Text(tool).lineLimit(1)
                        Image(systemName: "xmark").font(.system(size: 8, weight: .semibold))
                    }
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(Color.primary.opacity(0.08)))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear tool filter")
            }
        }
    }

    /// One By tool row: a click toggles the filter; the picked row also
    /// offers the jump to Agents, but only while the shown day is today.
    private func toolRow(_ t: SpendTools.Row, index i: Int, max toolMax: Double) -> some View {
        let key = "tool:\(i)"
        let on = hover.isOn(key)
        let selected = tool == t.id
        let dim = tool != nil && !selected
        return HStack(spacing: 8) {
            Button {
                withAnimation(.smooth(duration: 0.25)) { tool = selected ? nil : t.id }
            } label: {
                HStack(spacing: 8) {
                    ProviderMark(provider: t.id, size: 13)
                        .frame(width: 16)
                    Text(t.id).font(.system(size: 11.5)).lineLimit(1).frame(width: 92, alignment: .leading)
                    GeometryReader { geo in
                        Capsule().fill(ProviderPalette.color(for: t.id).opacity(0.16))
                            .overlay(alignment: .leading) {
                                Capsule().fill(ProviderPalette.color(for: t.id).opacity(on || selected ? 1 : 0.85))
                                    .frame(width: geo.size.width * (appeared ? t.cost / toolMax : 0))
                                    .animation(.smooth(duration: 0.7).delay(0.04 * Double(i)), value: appeared)
                            }
                    }
                    .frame(height: 5)
                    Text(on ? "\(Fmt.count(t.messages)) msgs" : Fmt.money(t.cost))
                        .font(.system(size: 11.5, weight: .medium)).monospacedDigit()
                        .foregroundStyle(on ? .secondary : .primary)
                        .frame(minWidth: 52, alignment: .trailing)
                }
                .padding(.vertical, 2)
                .opacity(dim ? 0.4 : 1)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(t.id), \(Fmt.money(t.cost))")
            .accessibilityAddTraits(selected ? .isSelected : [])
            .onHover { h in h ? hover.enter(key, delay: 0) : hover.leave(key) }

            if selected, !isPickedPastDay {
                Button {
                    onAgentsJump(t.id)
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 14, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Show \(t.id) agent sessions")
            }
        }
        .animation(.smooth(duration: 0.25), value: tool)
    }
}

fileprivate struct ProvidersDonut: View {
    var slices: [ProvidersSlice]
    var total: Double
    var appeared: Bool
    var focus: Int?
    private let hover = ProvidersHover.shared

    var body: some View {
        let gap = 2.0 / 360.0
        let single = slices.count <= 1
        GeometryReader { geo in
            ZStack {
                Circle().stroke(Color.primary.opacity(0.06), lineWidth: 14)
                if total > 0 {
                    ForEach(Array(slices.enumerated()), id: \.element.id) { i, s in
                        let before = slices.prefix(i).reduce(0) { $0 + $1.cost } / total
                        let span = s.cost / total
                        let from = before + (single ? 0 : gap / 2)
                        let to = max(from, before + span - (single ? 0 : gap / 2))
                        let on = focus == i
                        Circle()
                            .trim(from: from, to: appeared ? to : from)
                            .stroke(s.color.opacity(focus == nil || on ? 1 : 0.35),
                                    style: StrokeStyle(lineWidth: on ? 18 : 14, lineCap: .butt))
                            .rotationEffect(.degrees(-90))
                            .animation(.smooth(duration: 0.9).delay(0.05 * Double(i)), value: appeared)
                            .animation(.smooth(duration: 0.2), value: focus)
                    }
                }
            }
            .padding(7)
            .contentShape(Circle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let p):
                    let c = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
                    let dx = p.x - c.x, dy = p.y - c.y
                    let r = (dx * dx + dy * dy).squareRoot()
                    guard r > geo.size.width / 2 - 26, total > 0 else { clear(); return }
                    var a = atan2(dx, -dy) / (2 * .pi)
                    if a < 0 { a += 1 }
                    var acc = 0.0
                    for (i, s) in slices.enumerated() {
                        acc += s.cost / total
                        if a <= acc { hover.enter("slice:\(i)", delay: 0); return }
                    }
                case .ended:
                    clear()
                }
            }
        }
    }

    private func clear() {
        if let k = hover.key, k.hasPrefix("slice:") { hover.leave(k) }
    }
}

/// The last 7 days. Hovering a day shows its spend in the header;
/// clicking one loads that day into the Spend stats above.
fileprivate struct ProvidersWeek: View {
    var series: [(date: Date, cost: Double)]
    var appeared: Bool
    @Binding var selectedDay: Date?
    private let hover = ProvidersHover.shared

    private var selected: Int? {
        guard let selectedDay else { return nil }
        return series.firstIndex { Calendar.current.isDate($0.date, inSameDayAs: selectedDay) }
    }

    private func pick(_ day: Date) {
        withAnimation(.smooth(duration: 0.25)) {
            if Calendar.current.isDateInToday(day) {
                selectedDay = nil
            } else if let current = selectedDay, Calendar.current.isDate(current, inSameDayAs: day) {
                selectedDay = nil
            } else {
                selectedDay = day
            }
        }
    }

    private static let short: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("EEEEE")
        return f
    }()
    private static let long: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("EEEE d")
        return f
    }()

    private var hovered: Int? {
        guard let k = hover.forced ?? hover.key, k.hasPrefix("week:") else { return nil }
        return Int(k.dropFirst(5))
    }

    var body: some View {
        let maxCost = max(series.map(\.cost).max() ?? 1, 0.01)
        let total = series.reduce(0) { $0 + $1.cost }
        let h = hovered.flatMap { series.indices.contains($0) ? $0 : nil }
        let sel = selected
        let headerIndex = h ?? sel
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("LAST 7 DAYS")
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.7)
                    .foregroundStyle(.secondary)
                Spacer()
                if let headerIndex {
                    Text("\(Self.long.string(from: series[headerIndex].date)) · ")
                        .font(.system(size: 10.5)).foregroundStyle(.secondary)
                    + Text(Fmt.money(series[headerIndex].cost))
                        .font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.primary)
                } else {
                    Text("\(Fmt.money(total)) · avg \(Fmt.money(total / Double(max(series.count, 1))))")
                        .font(.system(size: 10.5)).foregroundStyle(.secondary)
                }
            }
            .monospacedDigit()
            HStack(alignment: .bottom, spacing: 0) {
                ForEach(Array(series.enumerated()), id: \.offset) { i, day in
                    let isToday = i == series.count - 1
                    let on = h == i
                    let picked = sel == i
                    Button { pick(day.date) } label: {
                        VStack(spacing: 5) {
                            ZStack(alignment: .bottom) {
                                RoundedRectangle(cornerRadius: 3, style: .continuous)
                                    .fill(ProviderPalette.accent.opacity(on || picked ? 0.2 : 0.1))
                                RoundedRectangle(cornerRadius: 3, style: .continuous)
                                    .fill(ProviderPalette.accent.opacity(on || picked ? 1 : isToday ? 0.88 : 0.42))
                                    .frame(height: max(2, 46 * CGFloat(appeared ? day.cost / maxCost : 0)))
                            }
                            .frame(width: 22, height: 46)
                            .overlay {
                                if picked {
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .strokeBorder(ProviderPalette.accent, lineWidth: 1.5)
                                        .frame(width: 26, height: 50)
                                }
                            }
                            Text(Self.short.string(from: day.date))
                                .font(.system(size: 9, weight: isToday || on || picked ? .semibold : .regular))
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(Self.long.string(from: day.date)), \(Fmt.money(day.cost))")
                    .accessibilityAddTraits(picked ? [.isButton, .isSelected] : .isButton)
                    .onHover { inside in inside ? hover.enter("week:\(i)", delay: 0) : hover.leave("week:\(i)") }
                }
            }
            .animation(.spring(response: 0.8, dampingFraction: 0.85).delay(0.05), value: appeared)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.045)))
    }
}

// MARK: - Agents page

fileprivate struct ProvidersAgents: View {
    @Environment(UsageStore.self) private var store
    var onSelect: (SessionRow) -> Void
    /// Tool filter jumped from Spend (display name); nil shows every tool.
    var toolFilter: String?
    var onClearTool: () -> Void

    private struct ToolGroup: Identifiable {
        var id: String
        var name: String
        var total: Double
        var rows: [SessionRow]
    }

    var body: some View {
        let sessions = store.sessions
        let liveAll = store.liveSessions
        // The filter speaks display names, so "antigravity-cli" sessions land
        // in the same Antigravity group the Spend row shows.
        let live = toolFilter.map { f in liveAll.filter { Fmt.client($0.client) == f } } ?? liveAll
        let liveIDs = Set(liveAll.map(\.id))
        let allGroups: [ToolGroup] = Dictionary(grouping: sessions.filter { !liveIDs.contains($0.id) }, by: \.client)
            .map { k, v in
                ToolGroup(id: k, name: Fmt.client(k), total: v.reduce(0) { $0 + $1.cost },
                          rows: v.sorted { $0.cost > $1.cost })
            }
            .sorted { $0.total > $1.total }
        let groups = toolFilter.map { f in allGroups.filter { $0.name == f } } ?? allGroups

        VStack(alignment: .leading, spacing: 16) {
            if let f = toolFilter {
                HStack(spacing: 7) {
                    ProviderMark(provider: f, size: 13)
                    Text(f).font(.system(size: 12, weight: .semibold))
                    Spacer(minLength: 4)
                    Button(action: onClearTool) {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(5)
                            .background(Capsule().fill(Color.primary.opacity(0.08)))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear tool filter")
                }
            }
            if sessions.isEmpty, toolFilter == nil {
                Text("No agent sessions yet today")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let f = toolFilter, groups.isEmpty, live.isEmpty {
                Text("No \(f) agent sessions yet today")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if !live.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    SectionHeader(title: "Running now", trailing: "\(live.count)").padding(.bottom, 3)
                    ForEach(live.prefix(5)) { s in row(s, live: true) }
                    if live.count > 5 {
                        Text("+\(live.count - 5) more").font(.system(size: 10.5)).foregroundStyle(.secondary)
                    }
                }
            }
            ForEach(groups) { g in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 7) {
                        ProviderMark(provider: g.id, size: 12)
                        Text(g.name).font(.system(size: 12, weight: .semibold))
                        Text("\(g.rows.count)").font(.system(size: 10.5)).monospacedDigit().foregroundStyle(.secondary)
                        Spacer()
                        Text(Fmt.money(g.total))
                            .font(.system(size: 12, weight: .semibold)).monospacedDigit()
                    }
                    .padding(.bottom, 3)
                    ForEach(g.rows.prefix(3)) { s in row(s, live: false) }
                    if g.rows.count > 3 {
                        Text("+\(g.rows.count - 3) more")
                            .font(.system(size: 10.5)).foregroundStyle(.secondary)
                            .padding(.top, 2)
                    }
                }
            }
        }
    }

    private func row(_ s: SessionRow, live: Bool) -> some View {
        Button { onSelect(s) } label: {
            HStack(spacing: 8) {
                Group {
                    if live { LiveDot() } else { Circle().fill(Color.primary.opacity(0.18)).frame(width: 5, height: 5) }
                }
                .frame(width: 12)
                VStack(alignment: .leading, spacing: 0) {
                    Text(Redact.project(s.projectName)).font(.system(size: 12)).lineLimit(1)
                    Text("\(live ? Fmt.client(s.client) + " · " : "")\(Fmt.model(s.primaryModel)) · \(Fmt.duration(s.duration))")
                        .font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                Text(Fmt.money(s.cost))
                    .font(.system(size: 11.5, weight: .medium)).monospacedDigit()
                Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold)).foregroundStyle(.tertiary)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverRow()
    }
}

/// "3h 28m" when close, else the weekday ("Sun"), so it fits a half-width tile.
fileprivate func providersShortReset(_ date: Date, now: Date) -> String {
    if date.timeIntervalSince(now) < 20 * 3600 { return Fmt.reset(date, now: now) }
    let f = DateFormatter()
    f.setLocalizedDateFormatFromTemplate("EEE")
    return f.string(from: date)
}
