import SwiftUI

// Rings · Providers dashboard. Four pages under one pill bar:
// Providers (a ring tile per provider, its limits next to today's spend),
// Spend (a donut by model, spend by tool, the last 7 days) and Agents
// (running now, then today's sessions by tool), plus quota and waste Insights.
// clicking a tile opens it; clicking a session opens its page.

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
    case providers = "Providers", spend = "Spend", agents = "Agents", insights = "Insights"

    init?(command: String) {
        guard let page = Self.allCases.first(where: { $0.rawValue.lowercased() == command.lowercased() }) else { return nil }
        self = page
    }
}

struct DashProviders: View {
    @Environment(UsageStore.self) private var store
    var appeared: Bool
    var onSelect: (SessionRow) -> Void

    @Binding var page: ProvidersPage
    @Binding var insightsMode: InsightsMode
    @Binding var selectedPlanID: String?
    var onOpenWaste: () -> Void

    /// Screenshot helper: `HEADROOM_OPEN_TILE=1` opens the first tile.
    @State private var open: String? = ProcessInfo.processInfo.environment["HEADROOM_OPEN_TILE"] != nil ? "__first__" : nil
    /// Active range inside Spend (`Today`, `7d`, `30d`).
    @State private var spendRange: SpendRange = ProcessInfo.processInfo.environment["HEADROOM_SPEND_RANGE"]
        .flatMap(SpendRange.init(command:)) ?? .today
    /// Day picked in the Spend "Last 7 days" chart; nil shows today.
    @State private var spendDay: Date?

    private static let shortDayFormat: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("EEE d")
        return f
    }()

    private var barTotal: Double? {
        guard page == .spend else { return store.today?.totals.cost }
        switch spendRange {
        case .today:
            if let spendDay, !Calendar.current.isDateInToday(spendDay) {
                return store.graphDay(on: spendDay)?.totals.cost ?? 0
            }
            return store.today?.totals.cost
        case .week: return store.weekSeries.reduce(0) { $0 + $1.cost }
        case .month:
            let src = store.month.isEmpty ? store.week : store.month
            return SpendTrendData.build(from: src, count: 30, now: store.now).totalCost
        }
    }

    private var barLabel: String {
        guard page == .spend else { return "today" }
        switch spendRange {
        case .today:
            if let spendDay, !Calendar.current.isDateInToday(spendDay) {
                return Self.shortDayFormat.string(from: spendDay).lowercased()
            }
            return "today"
        case .week: return "7d"
        case .month: return "30d"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ProvidersBar(page: $page, total: barTotal, totalLabel: barLabel,
                         planCount: store.limitGroups.filter { !$0.rows.isEmpty }.count)
            Group {
                switch page {
                case .providers: ProvidersPageView(appeared: appeared, onSelect: onSelect, open: $open)
                case .spend: ProvidersSpend(appeared: appeared, range: $spendRange, selectedDay: $spendDay)
                case .agents: ProvidersAgents(onSelect: onSelect)
                case .insights:
                    ProvidersInsights(appeared: appeared, mode: $insightsMode, selectedPlanID: $selectedPlanID,
                                      onOpenWaste: onOpenWaste)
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
        }
        .onChange(of: spendRange) { _, newValue in
            if newValue != .today { spendDay = nil }
        }
    }

    /// Automation: "tile:1", "tile:none", "hover:week:3", "hover:none", "spend:30d", "day:4".
    private func command(_ c: String) {
        if c.hasPrefix("tile:") {
            let arg = String(c.dropFirst(5))
            let tiles = ProviderTileItem.build(from: store.limitGroups)
            withAnimation(.smooth(duration: 0.3)) {
                open = Int(arg).flatMap { tiles.indices.contains($0) ? tiles[$0].id : nil }
            }
        } else if c.hasPrefix("hover:") {
            let arg = String(c.dropFirst(6))
            withAnimation(.easeOut(duration: 0.14)) { ProvidersHover.shared.forced = arg == "none" ? nil : arg }
        } else if c.hasPrefix("spend:"), let r = SpendRange(command: String(c.dropFirst(6))) {
            withAnimation(.smooth(duration: 0.25)) {
                page = .spend
                spendRange = r
            }
        } else if c.hasPrefix("day:") {
            let arg = String(c.dropFirst(4))
            let series = store.dailySeries
            withAnimation(.smooth(duration: 0.25)) {
                page = .spend
                spendRange = .today
                if arg == "today" || arg == "none" {
                    spendDay = nil
                } else if let idx = Int(arg) {
                    let resolved = idx < 0 ? series.count - 1 + idx : idx
                    if series.indices.contains(resolved) {
                        let d = series[resolved].date
                        spendDay = Calendar.current.isDateInToday(d) ? nil : d
                    }
                }
            }
        }
    }
}

// MARK: - Pill bar

fileprivate struct ProvidersBar: View {
    @Binding var page: ProvidersPage
    var total: Double?
    var totalLabel: String
    var planCount: Int
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 2) {
            ForEach(ProvidersPage.allCases, id: \.self) { p in
                let on = p == page
                Button {
                    withAnimation(.smooth(duration: 0.25)) { page = p }
                } label: {
                    Text(p.rawValue)
                        .font(.system(size: 11.5, weight: on ? .semibold : .medium))
                        .foregroundStyle(on ? .primary : .secondary)
                        .padding(.horizontal, 9)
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
            if page == .insights {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text("\(planCount)").font(.system(size: 12, weight: .semibold)).monospacedDigit()
                    Text("plans").font(.system(size: 10.5)).foregroundStyle(.secondary)
                }
                .fixedSize()
            } else if let total {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(Fmt.money(total))
                        .font(.system(size: 12, weight: .semibold))
                        .monospacedDigit()
                        .contentTransition(.numericText(value: total))
                    Text(totalLabel).font(.system(size: 10.5)).foregroundStyle(.secondary)
                }
            }
        }
    }
}

// MARK: - Providers page

/// One tile on the Providers grid. Antigravity folds its non-Gemini model pools
/// (such as "Claude and GPT models") into the Gemini tile so they appear inside
/// its expanded view instead of taking an extra card on the grid.
struct ProviderTileItem: Identifiable, Equatable {
    var primary: LimitGroup
    var extras: [LimitGroup]

    var id: String { primary.id }

    static func build(from groups: [LimitGroup]) -> [ProviderTileItem] {
        let isAntigravity: (LimitGroup) -> Bool = { $0.provider.lowercased().contains("antigravity") }
        let isGemini: (LimitGroup) -> Bool = { ($0.group ?? "").lowercased().contains("gemini") }

        let antigravity = groups.filter(isAntigravity)
        guard let gemini = antigravity.first(where: isGemini) else {
            return groups.map { ProviderTileItem(primary: $0, extras: []) }
        }
        let others = antigravity.filter { $0.id != gemini.id }
        var result: [ProviderTileItem] = []
        for g in groups {
            if isAntigravity(g) {
                if g.id == gemini.id {
                    result.append(ProviderTileItem(primary: g, extras: others))
                }
            } else {
                result.append(ProviderTileItem(primary: g, extras: []))
            }
        }
        return result
    }
}

fileprivate struct ProvidersPageView: View {
    @Environment(UsageStore.self) private var store
    var appeared: Bool
    var onSelect: (SessionRow) -> Void
    @Binding var open: String?
    private let hover = ProvidersHover.shared

    var body: some View {
        let groups = store.limitGroups
        let tiles = ProviderTileItem.build(from: groups)
        let rows = layoutRows(tiles)
        VStack(alignment: .leading, spacing: 12) {
            if tiles.isEmpty {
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
                        if row.count == 1, row[0].item.id == open {
                            tile(row[0], side: .leading)
                        } else {
                            HStack(alignment: .top, spacing: 8) {
                                ForEach(Array(row.enumerated()), id: \.element.item.id) { i, entry in
                                    tile(entry, side: i == 0 ? .leading : .trailing)
                                        .zIndex(holdsHover(entry.index) ? 1 : 0)
                                }
                                if row.count == 1 { Color.clear.frame(maxWidth: .infinity, maxHeight: 0) }
                            }
                            .fixedSize(horizontal: false, vertical: true)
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
        if open == "__first__", let first = ProviderTileItem.build(from: store.limitGroups).first?.id { open = first }
    }

    /// A tile whose limit tooltip is showing sits above the tiles below it.
    private func holdsHover(_ index: Int) -> Bool {
        (hover.forced ?? hover.key)?.hasPrefix("limit:\(index):") == true
    }

    private func tile(_ entry: (index: Int, item: ProviderTileItem), side: HorizontalAlignment) -> some View {
        let g = entry.item.primary
        return ProvidersTile(index: entry.index, group: g, extras: entry.item.extras, sessions: sessions(for: g),
                             now: store.now, appeared: appeared, expanded: open == g.id, side: side, onSelect: onSelect) {
            open = open == g.id ? nil : g.id
        }
        .frame(maxWidth: .infinity)
    }

    /// Pairs of tiles; the open one sits alone on a full-width row.
    private func layoutRows(_ tiles: [ProviderTileItem]) -> [[(index: Int, item: ProviderTileItem)]] {
        var rows: [[(index: Int, item: ProviderTileItem)]] = []
        var pending: [(index: Int, item: ProviderTileItem)] = []
        for (i, item) in tiles.enumerated() {
            if item.id == open {
                if !pending.isEmpty { rows.append(pending); pending = [] }
                rows.append([(i, item)])
            } else {
                pending.append((i, item))
                if pending.count == 2 { rows.append(pending); pending = [] }
            }
        }
        if !pending.isEmpty { rows.append(pending) }
        return rows
    }

    /// Today's sessions for a tile. Antigravity counts on the Gemini group only.
    private func sessions(for g: LimitGroup) -> [SessionRow] {
        let p = g.provider.lowercased()
        let isGemini = (g.group ?? "").lowercased().contains("gemini")
        return store.sessions.filter { s in
            let c = s.client.lowercased()
            if p.contains("antigravity") {
                return isGemini && (c.contains("gemini") || c.contains("antigravity"))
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
        return "\(g.provider) \(r.metric.lowercased()) runs out in \(Fmt.about(out)) at this pace."
    }
}

fileprivate struct ProvidersTile: View {
    var index: Int
    var group: LimitGroup
    var extras: [LimitGroup] = []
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
                VStack(spacing: 4) {
                    ForEach(Array(group.rows.enumerated()), id: \.element.id) { i, row in limitLine(row, i) }
                }
                .frame(maxHeight: .infinity, alignment: .top)
                .zIndex((hover.forced ?? hover.key)?.hasPrefix("limit:\(index):") == true ? 1 : 0)
            }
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
                Text([group.group, group.plan].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                if group.freeResets > 0 {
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
        // Fixed height matching the ring so limit rows start at the same y across a row,
        // even when one header wraps or carries the free-reset pill.
        .frame(height: expanded ? 64 : 52, alignment: .top)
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

    private var detail: some View {
        VStack(alignment: .leading, spacing: 14) {
            quotaRows(for: group)
            ForEach(extras) { extra in
                VStack(alignment: .leading, spacing: 8) {
                    SectionHeader(title: extra.group ?? extra.provider, trailing: extra.plan)
                    quotaRows(for: extra)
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

    private func quotaRows(for target: LimitGroup) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            ForEach(target.rows) { row in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(row.metric).font(.system(size: 11.5, weight: .medium))
                        Spacer()
                        Text("\(Fmt.percent(row.remaining)) left")
                            .font(.system(size: 11.5, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(Theme.text(for: Level(remaining: row.remaining)))
                    }
                    PaceBar(row: row, animateIn: appeared, provider: target.provider)
                    Text(paceSentence(row, group: target, now: now))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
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
                Text("\(group.provider) · \(row.metric)").font(.system(size: 11, weight: .semibold))
                Spacer(minLength: 8)
                Text("\(Fmt.percent(row.remaining)) left")
                    .font(.system(size: 11, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Theme.text(for: Level(remaining: row.remaining)))
            }
            PaceBar(row: row, animateIn: true, provider: group.provider)
            Text(paceSentence(row, group: group, now: now))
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

fileprivate struct ProvidersSlice: Identifiable {
    var id: String
    var name: String
    var cost: Double
    var color: Color
}

fileprivate struct ProvidersSpend: View {
    @Environment(UsageStore.self) private var store
    var appeared: Bool
    @Binding var range: SpendRange
    @Binding var selectedDay: Date?
    @Namespace private var rangeNS
    private let hover = ProvidersHover.shared

    /// The day on show: the picked day when one is selected, otherwise today.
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

    private var slices: [ProvidersSlice] {
        guard let clients = day?.clients else { return [] }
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

    private var tools: [(id: String, cost: Double, messages: Int)] {
        guard let clients = day?.clients else { return [] }
        var by: [String: (Double, Int)] = [:]
        for c in clients {
            let key = Fmt.client(c.client)
            by[key, default: (0, 0)].0 += c.cost
            by[key, default: (0, 0)].1 += c.messages
        }
        return by.map { (id: $0.key, cost: $0.value.0, messages: $0.value.1) }
            .filter { $0.cost > 0 }
            .sorted { $0.cost > $1.cost }
    }

    private var hoveredSlice: Int? {
        guard let k = hover.forced ?? hover.key, k.hasPrefix("slice:") else { return nil }
        return Int(k.dropFirst(6))
    }

    private var rangeBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 2) {
                ForEach(SpendRange.allCases, id: \.self) { r in
                    let on = r == range
                    Button {
                        withAnimation(.smooth(duration: 0.22)) { range = r }
                    } label: {
                        Text(r.rawValue)
                            .font(.system(size: 10.5, weight: on ? .semibold : .medium))
                            .foregroundStyle(on ? .primary : .secondary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3.5)
                            .background {
                                if on {
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(Color(nsColor: .windowBackgroundColor))
                                        .shadow(color: .black.opacity(0.08), radius: 1.5, y: 0.5)
                                        .matchedGeometryEffect(id: "spend-range", in: rangeNS)
                                }
                            }
                            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.06)))
            Spacer(minLength: 4)
            Text(range == .today ? "By model & tool" : "Click a tool to isolate")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            rangeBar
            if range == .today {
                todayBody
            } else {
                SpendTrendView(range: range, appeared: appeared)
            }
        }
        .animation(.smooth(duration: 0.22), value: range)
    }

    private var todayBody: some View {
        let slices = slices
        let total = slices.reduce(0) { $0 + $1.cost }
        let focus = hoveredSlice.flatMap { slices.indices.contains($0) ? slices[$0] : nil }
        let tools = tools
        let toolMax = max(tools.first?.cost ?? 1, 0.01)

        return VStack(alignment: .leading, spacing: 16) {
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
                        Text(Fmt.money(focus?.cost ?? day?.totals.cost ?? total))
                            .font(.system(size: 24, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .contentTransition(.numericText())
                        Text(focus.map { $0.name } ?? Fmt.tokens(day?.totals.tokens ?? 0))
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
                    SectionHeader(title: "By tool", trailing: nil)
                    ForEach(Array(tools.enumerated()), id: \.element.id) { i, t in
                        let key = "tool:\(i)"
                        let on = hover.isOn(key)
                        HStack(spacing: 8) {
                            ProviderMark(provider: t.id, size: 13)
                                .frame(width: 16)
                            Text(t.id).font(.system(size: 11.5)).lineLimit(1).frame(width: 92, alignment: .leading)
                            GeometryReader { geo in
                                Capsule().fill(ProviderPalette.color(for: t.id).opacity(0.16))
                                    .overlay(alignment: .leading) {
                                        Capsule().fill(ProviderPalette.color(for: t.id).opacity(on ? 1 : 0.85))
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
                        .contentShape(Rectangle())
                        .onHover { h in h ? hover.enter(key, delay: 0) : hover.leave(key) }
                    }
                }
            }

            ProvidersWeek(series: store.dailySeries, appeared: appeared, selectedDay: $selectedDay)
        }
        .animation(.smooth(duration: 0.25), value: selectedDay)
        .onAppear { store.ensureMonthLoaded() }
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

/// Scrollable daily bar strip (up to 30 days, anchored to the latest 7).
/// Hovering a day shows its spend in the header; clicking any day loads it above.
fileprivate struct ProvidersWeek: View {
    var series: [(date: Date, cost: Double)]
    var appeared: Bool
    @Binding var selectedDay: Date?
    @State private var anchorIndex: Int?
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
    private static let dayNum: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("d")
        return f
    }()
    private static let long: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("EEE MMM d")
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
        let active = h ?? selected
        let canScroll = series.count > 7
        let currentEnd = anchorIndex ?? max(0, series.count - 1)

        ScrollViewReader { proxy in
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(canScroll ? "LAST \(series.count) DAYS" : "LAST 7 DAYS")
                        .font(.system(size: 10, weight: .semibold))
                        .tracking(0.7)
                        .foregroundStyle(.secondary)
                    if canScroll {
                        HStack(spacing: 2) {
                            Button {
                                let target = max(0, currentEnd - 7)
                                anchorIndex = target
                                withAnimation(.smooth(duration: 0.28)) {
                                    proxy.scrollTo(target, anchor: .trailing)
                                }
                            } label: {
                                Image(systemName: "chevron.left")
                                    .font(.system(size: 8.5, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 16, height: 16)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(currentEnd <= 6)
                            .opacity(currentEnd <= 6 ? 0.3 : 1)
                            .help("Earlier days")

                            Button {
                                let target = min(series.count - 1, currentEnd + 7)
                                anchorIndex = target
                                withAnimation(.smooth(duration: 0.28)) {
                                    proxy.scrollTo(target, anchor: .trailing)
                                }
                            } label: {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 8.5, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 16, height: 16)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(currentEnd >= series.count - 1)
                            .opacity(currentEnd >= series.count - 1 ? 0.3 : 1)
                            .help("Later days")
                        }
                    }
                    Spacer(minLength: 4)
                    if let active {
                        Text("\(Self.long.string(from: series[active].date)) · ")
                            .font(.system(size: 10.5)).foregroundStyle(.secondary)
                        + Text(Fmt.money(series[active].cost))
                            .font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.primary)
                    } else {
                        Text("\(Fmt.money(total)) · avg \(Fmt.money(total / Double(max(series.count, 1))))")
                            .font(.system(size: 10.5)).foregroundStyle(.secondary)
                    }
                }
                .monospacedDigit()

                GeometryReader { geo in
                    let slotWidth = max(36, geo.size.width / 7)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(alignment: .bottom, spacing: 0) {
                            ForEach(Array(series.enumerated()), id: \.offset) { i, day in
                                let isToday = i == series.count - 1
                                let isPicked = selected == i
                                let on = h == i || isPicked
                                Button {
                                    pick(day.date)
                                } label: {
                                    VStack(spacing: 3) {
                                        ZStack(alignment: .bottom) {
                                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                                .fill(ProviderPalette.accent.opacity(on ? 0.2 : 0.1))
                                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                                .fill(ProviderPalette.accent.opacity(on ? 1 : isToday && selected == nil ? 0.88 : 0.42))
                                                .frame(height: max(2, 46 * CGFloat(appeared ? day.cost / maxCost : 0)))
                                        }
                                        .frame(width: 22, height: 46)
                                        .overlay {
                                            if isPicked {
                                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                                    .strokeBorder(ProviderPalette.accent, lineWidth: 1.5)
                                                    .padding(-2)
                                            }
                                        }
                                        VStack(spacing: 0) {
                                            Text(Self.short.string(from: day.date))
                                                .font(.system(size: 9, weight: isToday || on ? .semibold : .regular))
                                                .foregroundStyle(on ? .primary : .secondary)
                                            Text(Self.dayNum.string(from: day.date))
                                                .font(.system(size: 8))
                                                .monospacedDigit()
                                                .foregroundStyle(on ? .secondary : .tertiary)
                                        }
                                    }
                                    .frame(width: slotWidth)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .id(i)
                                .onHover { inside in inside ? hover.enter("week:\(i)", delay: 0) : hover.leave("week:\(i)") }
                            }
                        }
                        .padding(.top, 2)
                        .animation(.spring(response: 0.8, dampingFraction: 0.85).delay(0.05), value: appeared)
                    }
                    .defaultScrollAnchor(.trailing)
                }
                .frame(height: 74)
            }
            .onChange(of: selectedDay) { _, _ in
                if let idx = selected {
                    anchorIndex = max(6, min(series.count - 1, idx + 3))
                    withAnimation(.smooth(duration: 0.25)) {
                        proxy.scrollTo(idx, anchor: .center)
                    }
                } else {
                    anchorIndex = max(0, series.count - 1)
                    withAnimation(.smooth(duration: 0.25)) {
                        proxy.scrollTo(max(0, series.count - 1), anchor: .trailing)
                    }
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.045)))
    }
}

// MARK: - Agents page

/// Today's agents by project: where the money went by tool, then one row
/// per project with a bar split by tool.
fileprivate struct ProvidersAgents: View {
    @Environment(UsageStore.self) private var store
    var onSelect: (SessionRow) -> Void

    var body: some View {
        AgentsByProject(sessions: store.sessions, live: store.liveSessions, onSelect: onSelect)
    }
}

/// "3h 28m" when close, else the weekday ("Sun"), so it fits a half-width tile.
fileprivate func providersShortReset(_ date: Date, now: Date) -> String {
    if date.timeIntervalSince(now) < 20 * 3600 { return Fmt.reset(date, now: now) }
    let f = DateFormatter()
    f.setLocalizedDateFormatFromTemplate("EEE")
    return f.string(from: date)
}
