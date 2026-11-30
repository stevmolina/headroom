import SwiftUI

/// Rings · Tabs dashboard. Three short pages, every one drawn with rings.
struct DashTabs: View {
    @Environment(UsageStore.self) private var store
    var appeared: Bool
    var onSelect: (SessionRow) -> Void

    /// Screenshot helper: `HEADROOM_DASHTAB=spend|agents` opens on that tab.
    @State private var tab: RingTabsPage = ProcessInfo.processInfo.environment["HEADROOM_DASHTAB"]
        .flatMap { v in RingTabsPage.allCases.first { $0.rawValue.lowercased() == v } } ?? .limits

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            RingTabsBar(tab: $tab)
            Group {
                switch tab {
                case .limits: RingTabsLimits(appeared: appeared)
                case .spend: RingTabsSpend(appeared: appeared)
                case .agents: RingTabsAgents(appeared: appeared, onSelect: onSelect)
                }
            }
            .id(tab)
            .transition(.opacity)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .animation(.smooth(duration: 0.25), value: tab)
    }
}

// MARK: - Tab bar

fileprivate enum RingTabsPage: String, CaseIterable {
    case limits = "Limits", spend = "Spend", agents = "Agents"
}

fileprivate struct RingTabsBar: View {
    @Binding var tab: RingTabsPage
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 2) {
            ForEach(RingTabsPage.allCases, id: \.self) { t in
                let on = t == tab
                Button {
                    withAnimation(.smooth(duration: 0.25)) { tab = t }
                } label: {
                    Text(t.rawValue)
                        .font(.system(size: 12, weight: on ? .semibold : .medium))
                        .foregroundStyle(on ? .primary : .secondary)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 5)
                        .background {
                            if on {
                                Capsule().fill(Color.primary.opacity(0.08))
                                    .matchedGeometryEffect(id: "ringtab", in: ns)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Limits

fileprivate struct RingTabsLimits: View {
    @Environment(UsageStore.self) private var store
    var appeared: Bool

    var body: some View {
        let groups = store.limitGroups
        let warned = groups.flatMap(\.rows).compactMap(\.warning).min()
        VStack(alignment: .leading, spacing: 12) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8, alignment: .top), count: 3), spacing: 8) {
                ForEach(groups) { g in
                    RingTile(group: g, now: store.now, appeared: appeared)
                }
            }
            if let warned {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.circle.fill").font(.system(size: 11))
                    Text("At this pace a limit runs out in \(Fmt.about(warned)).")
                        .font(.system(size: 11.5))
                }
                .foregroundStyle(Theme.amber)
            }
            ProblemRows()
        }
    }
}

// MARK: - Spend

fileprivate struct RingTabsSlice: Identifiable {
    var id: String
    var name: String
    var cost: Double
    var shade: Double
}

fileprivate struct RingTabsSpend: View {
    @Environment(UsageStore.self) private var store
    var appeared: Bool

    private var slices: [RingTabsSlice] {
        guard let clients = store.today?.clients else { return [] }
        var byModel: [String: Double] = [:]
        for c in clients { byModel[c.modelId, default: 0] += c.cost }
        let sorted = byModel.filter { $0.value > 0 }.sorted { $0.value > $1.value }
        let top = Array(sorted.prefix(5))
        let rest = sorted.dropFirst(5).reduce(0) { $0 + $1.value }
        var out = top.map { RingTabsSlice(id: $0.key, name: Fmt.model($0.key), cost: $0.value, shade: 0) }
        if rest > 0 { out.append(RingTabsSlice(id: "_other", name: "Other", cost: rest, shade: 0)) }
        let n = max(out.count - 1, 1)
        for i in out.indices { out[i].shade = 0.85 - 0.65 * Double(i) / Double(n) }
        return out
    }

    var body: some View {
        let slices = slices
        let total = slices.reduce(0) { $0 + $1.cost }
        let week = store.weekSeries
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 18) {
                ZStack {
                    RingTabsDonut(slices: slices, total: total, appeared: appeared)
                    VStack(spacing: 1) {
                        Text(Fmt.money(store.today?.totals.cost ?? total))
                            .font(.system(size: 24, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .contentTransition(.numericText())
                        Text(Fmt.tokens(store.today?.totals.tokens ?? 0))
                            .font(.system(size: 10.5))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .contentTransition(.numericText())
                    }
                }
                .frame(width: 130, height: 130)

                VStack(alignment: .leading, spacing: 7) {
                    if slices.isEmpty {
                        Text("No spend yet today").font(.system(size: 11.5)).foregroundStyle(.secondary)
                    }
                    ForEach(slices) { s in
                        HStack(spacing: 6) {
                            Circle().fill(Color.primary.opacity(s.shade)).frame(width: 7, height: 7)
                            Text(s.name).font(.system(size: 11.5)).lineLimit(1)
                            Spacer(minLength: 4)
                            Text(Fmt.money(s.cost))
                                .font(.system(size: 11.5, weight: .medium)).monospacedDigit()
                            Text(total > 0 ? "\(Int((s.cost / total * 100).rounded()))%" : "")
                                .font(.system(size: 10.5)).monospacedDigit()
                                .foregroundStyle(.tertiary)
                                .frame(width: 28, alignment: .trailing)
                        }
                    }
                }
                .frame(maxWidth: .infinity)
            }

            VStack(alignment: .leading, spacing: 8) {
                SectionHeader(title: "Last 7 days", trailing: Fmt.money(week.reduce(0) { $0 + $1.cost }))
                WeekBars(series: week, animateIn: appeared)
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.045)))
        }
    }
}

fileprivate struct RingTabsDonut: View {
    var slices: [RingTabsSlice]
    var total: Double
    var appeared: Bool

    var body: some View {
        let gap = 2.0 / 360.0
        let single = slices.count <= 1
        ZStack {
            Circle().stroke(Color.primary.opacity(0.06), lineWidth: 14)
            if total > 0 {
                ForEach(Array(slices.enumerated()), id: \.element.id) { i, s in
                    let before = slices.prefix(i).reduce(0) { $0 + $1.cost } / total
                    let span = s.cost / total
                    let from = before + (single ? 0 : gap / 2)
                    let to = max(from, before + span - (single ? 0 : gap / 2))
                    Circle()
                        .trim(from: from, to: appeared ? to : from)
                        .stroke(Color.primary.opacity(s.shade), style: StrokeStyle(lineWidth: 14, lineCap: .butt))
                        .rotationEffect(.degrees(-90))
                        .animation(.smooth(duration: 0.9).delay(0.05 * Double(i)), value: appeared)
                }
            }
        }
        .padding(7)
    }
}

// MARK: - Agents

fileprivate struct RingTabsAgents: View {
    @Environment(UsageStore.self) private var store
    var appeared: Bool
    var onSelect: (SessionRow) -> Void

    private struct ClientGroup: Identifiable {
        var id: String
        var name: String
        var total: Double
        var rows: [SessionRow]
    }

    var body: some View {
        let sessions = store.sessions
        let sum = sessions.reduce(0) { $0 + $1.cost }
        let denom = max(store.today?.totals.cost ?? sum, sum, 0.01)
        let live = Set(store.liveSessions.map(\.id))
        let groups: [ClientGroup] = Dictionary(grouping: sessions, by: \.client)
            .map { k, v in
                ClientGroup(id: k, name: Fmt.client(k), total: v.reduce(0) { $0 + $1.cost },
                      rows: v.sorted { $0.cost > $1.cost })
            }
            .sorted { $0.total > $1.total }

        VStack(alignment: .leading, spacing: 14) {
            if groups.isEmpty {
                Text("No agent sessions yet today")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            ForEach(groups) { g in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(g.name).font(.system(size: 12, weight: .semibold))
                        Text("\(g.rows.count)").font(.system(size: 10.5)).monospacedDigit().foregroundStyle(.tertiary)
                        Spacer()
                        Text(Fmt.money(g.total))
                            .font(.system(size: 12, weight: .semibold)).monospacedDigit()
                            .contentTransition(.numericText())
                    }
                    .padding(.horizontal, 6).padding(.bottom, 3)
                    ForEach(g.rows.prefix(6)) { s in
                        Button { onSelect(s) } label: {
                            HStack(spacing: 8) {
                                Group {
                                    if live.contains(s.id) {
                                        LiveDot()
                                    } else {
                                        RingTabsMiniRing(share: s.cost / denom, appeared: appeared)
                                    }
                                }
                                .frame(width: 16, height: 16)
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(Redact.project(s.projectName))
                                        .font(.system(size: 12)).lineLimit(1)
                                    Text("\(Fmt.model(s.primaryModel)) · \(Fmt.duration(s.duration))")
                                        .font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer(minLength: 4)
                                Text(Fmt.money(s.cost))
                                    .font(.system(size: 11.5, weight: .medium)).monospacedDigit()
                            }
                            .padding(.horizontal, 6).padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .hoverRow()
                    }
                    if g.rows.count > 6 {
                        Text("+\(g.rows.count - 6) more")
                            .font(.system(size: 10.5)).foregroundStyle(.tertiary)
                            .padding(.horizontal, 6).padding(.top, 2)
                    }
                }
            }
        }
    }
}

fileprivate struct RingTabsMiniRing: View {
    var share: Double
    var appeared: Bool

    var body: some View {
        ZStack {
            Circle().stroke(Color.primary.opacity(0.1), lineWidth: 2.5)
            Circle()
                .trim(from: 0, to: appeared ? max(0.04, min(1, share)) : 0)
                .stroke(Theme.fill, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.smooth(duration: 0.7), value: appeared)
        }
        .padding(1)
    }
}
