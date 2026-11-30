import SwiftUI

/// Rings · Overview dashboard. Everything at a glance on one page, no tabs.
struct DashOverview: View {
    @Environment(UsageStore.self) private var store
    var appeared: Bool
    var onSelect: (SessionRow) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if store.limitGroups.isEmpty {
                Placeholder(text: store.isRefreshingUsage ? "Reading quotas…" : "No quota data yet")
            } else {
                OverviewRingGrid(groups: store.limitGroups, now: store.now, appeared: appeared)
            }
            if let warning = warningLine {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10))
                    Text(warning).fixedSize(horizontal: false, vertical: true)
                }
                .font(.system(size: 11))
                .foregroundStyle(Theme.amber)
            }
            statStrip
            weekSection
            modelSection
            ProblemRows()
        }
        .opacity(appeared ? 1 : 0)
        .offset(y: appeared ? 0 : 6)
        .animation(.spring(response: 0.55, dampingFraction: 0.85), value: appeared)
    }

    // MARK: Warning

    private var warningLine: String? {
        let soon = store.limitGroups.flatMap { g in g.rows.map { (g, $0) } }
            .filter { $0.1.warning != nil && $0.1.remaining >= 0.5 }
            .min { ($0.1.warning ?? 0) < ($1.1.warning ?? 0) }
        guard let (g, r) = soon, let out = r.warning else { return nil }
        return "\(g.provider) \(r.metric.lowercased()) runs out in \(Fmt.about(out)), before it resets."
    }

    // MARK: Stats

    private var statStrip: some View {
        let live = store.liveSessions.count
        return HStack(spacing: 6) {
            OverviewStat(value: Fmt.money(store.today?.totals.cost ?? 0), label: "Today")
            OverviewStat(value: Fmt.tokens(store.today?.totals.tokens ?? 0), label: "Tokens")
            OverviewStat(value: Fmt.count(store.today?.totals.messages ?? 0), label: "Messages")
            OverviewStat(value: "\(live)", label: "Running", live: live > 0)
        }
    }

    // MARK: Week

    private var weekSection: some View {
        let total = store.weekSeries.reduce(0) { $0 + $1.cost }
        return VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Last 7 days", trailing: Fmt.money(total))
            WeekBars(series: store.weekSeries, animateIn: appeared)
        }
    }

    // MARK: Models

    private var modelSection: some View {
        let parts = modelParts
        return Group {
            if !parts.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    SectionHeader(title: "Spend by model", trailing: "Today")
                    OverviewStackBar(parts: parts, appeared: appeared)
                    OverviewLegend(parts: parts)
                }
            }
        }
    }

    private var modelParts: [OverviewPart] {
        guard let clients = store.today?.clients, !clients.isEmpty else { return [] }
        var byModel: [String: Double] = [:]
        for c in clients { byModel[c.modelId, default: 0] += c.cost }
        let sorted = byModel.sorted { $0.value > $1.value }
        let total = sorted.reduce(0) { $0 + $1.value }
        guard total > 0 else { return [] }
        let opacities = [0.85, 0.6, 0.4, 0.25]
        var parts = sorted.prefix(4).enumerated().map {
            OverviewPart(name: Fmt.model($1.key), cost: $1.value, opacity: opacities[$0])
        }
        let rest = sorted.dropFirst(4).reduce(0) { $0 + $1.value }
        if rest > 0 { parts.append(OverviewPart(name: "Other", cost: rest, opacity: 0.12)) }
        return parts
    }
}

// MARK: - Pieces

fileprivate struct OverviewPart: Identifiable {
    var name: String
    var cost: Double
    var opacity: Double
    var id: String { name }
}

fileprivate struct OverviewRingGrid: View {
    var groups: [LimitGroup]
    var now: Date
    var appeared: Bool

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
            ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                OverviewRingTile(group: group, now: now, appeared: appeared)
                    .opacity(appeared ? 1 : 0)
                    .scaleEffect(appeared ? 1 : 0.94)
                    .animation(.spring(response: 0.5, dampingFraction: 0.8).delay(Double(index) * 0.04), value: appeared)
            }
        }
    }
}

fileprivate struct OverviewRingTile: View {
    var group: LimitGroup
    var now: Date
    var appeared: Bool
    @State private var hovering = false

    private var name: String {
        if let sub = group.group {
            if group.provider == "Antigravity" {
                return sub.lowercased().contains("gemini") ? "Gemini" : "Claude+GPT"
            }
            return sub
        }
        return group.provider
    }

    var body: some View {
        let level = Level(remaining: group.lowest)
        VStack(spacing: 5) {
            ProviderRings(group: group, size: 44, stroke: 3.2, logo: 16, animateIn: appeared)
            VStack(spacing: 1) {
                Text(name)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text(Fmt.percent(group.lowest))
                    .font(.system(size: 11.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Theme.text(for: level))
                    .contentTransition(.numericText(value: group.lowest))
            }
        }
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(hovering ? 0.075 : 0.045))
        )
        .scaleEffect(hovering ? 1.02 : 1)
        .onHover { h in withAnimation(.easeOut(duration: 0.14)) { hovering = h } }
        .help(helpText)
    }

    private var helpText: String {
        let lines = group.rows.map { row -> String in
            let reset = row.resetsAt.map { ", resets \(Fmt.reset($0, now: now))" } ?? ""
            return "\(row.metric): \(Fmt.percent(row.remaining)) left\(reset)"
        }
        return ([group.title] + lines).joined(separator: "\n")
    }
}

fileprivate struct OverviewStat: View {
    var value: String
    var label: String
    var live = false
    @State private var hovering = false

    var body: some View {
        VStack(spacing: 3) {
            HStack(spacing: 4) {
                Text(value)
                    .font(.system(size: 17, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .contentTransition(.numericText())
                if live { LiveDot() }
            }
            Text(label)
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(hovering ? 0.075 : 0.045))
        )
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hovering = h } }
    }
}

fileprivate struct OverviewStackBar: View {
    var parts: [OverviewPart]
    var appeared: Bool

    var body: some View {
        let total = max(parts.reduce(0) { $0 + $1.cost }, 0.0001)
        GeometryReader { geo in
            let gap: CGFloat = 1.5
            let usable = geo.size.width - gap * CGFloat(parts.count - 1)
            HStack(spacing: gap) {
                ForEach(parts) { part in
                    Capsule()
                        .fill(Color.primary.opacity(part.opacity))
                        .frame(width: appeared ? max(3, usable * CGFloat(part.cost / total)) : 0)
                        .help("\(part.name): \(Fmt.money(part.cost))")
                }
            }
            .frame(width: geo.size.width, alignment: .leading)
        }
        .frame(height: 6)
        .animation(.spring(response: 0.7, dampingFraction: 0.86), value: appeared)
    }
}

fileprivate struct OverviewLegend: View {
    var parts: [OverviewPart]

    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)],
                  alignment: .leading, spacing: 4) {
            ForEach(parts) { part in
                HStack(spacing: 6) {
                    Circle().fill(Color.primary.opacity(part.opacity)).frame(width: 6, height: 6)
                    Text(part.name)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    Text(Fmt.money(part.cost))
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                }
            }
        }
    }
}
