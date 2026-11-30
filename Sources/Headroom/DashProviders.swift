import SwiftUI

/// Rings · Providers dashboard: one ring tile per provider, limits joined with today's spend.
struct DashProviders: View {
    @Environment(UsageStore.self) private var store
    var appeared: Bool
    var onSelect: (SessionRow) -> Void
    /// Screenshot helper: `HEADROOM_OPEN_TILE=1` opens the first tile.
    @State private var open: String? = ProcessInfo.processInfo.environment["HEADROOM_OPEN_TILE"] != nil ? "__first__" : nil

    var body: some View {
        let groups = store.limitGroups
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
                ForEach(Array(layoutRows(groups).enumerated()), id: \.offset) { _, row in
                    if row.count == 1, row[0].id == open {
                        tile(row[0])
                    } else {
                        HStack(alignment: .top, spacing: 8) {
                            ForEach(row) { g in tile(g) }
                            if row.count == 1 { Color.clear.frame(maxWidth: .infinity, maxHeight: 0) }
                        }
                    }
                }
            }
            ProblemRows()
        }
        .animation(.smooth(duration: 0.3), value: open)
        .onChange(of: store.limitGroups.first?.id) { _, first in
            if open == "__first__", let first { open = first }
        }
    }

    private func tile(_ g: LimitGroup) -> some View {
        ProvidersTile(group: g, sessions: sessions(for: g), now: store.now, appeared: appeared,
                      expanded: open == g.id, onSelect: onSelect) {
            open = open == g.id ? nil : g.id
        }
        .frame(maxWidth: .infinity)
    }

    /// Pairs of tiles; the open one sits alone on a full-width row.
    private func layoutRows(_ groups: [LimitGroup]) -> [[LimitGroup]] {
        var rows: [[LimitGroup]] = []
        var pending: [LimitGroup] = []
        for g in groups {
            if g.id == open {
                if !pending.isEmpty { rows.append(pending); pending = [] }
                rows.append([g])
            } else {
                pending.append(g)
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
    var group: LimitGroup
    var sessions: [SessionRow]
    var now: Date
    var appeared: Bool
    var expanded: Bool
    var onSelect: (SessionRow) -> Void
    var toggle: () -> Void
    @State private var hovering = false

    private var spend: Double { sessions.reduce(0) { $0 + $1.cost } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            VStack(spacing: 4) {
                ForEach(group.rows) { row in limitLine(row) }
            }
            Rectangle().fill(Theme.hairline).frame(height: 1)
            stats
            if expanded { detail.transition(.opacity) }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(hovering ? 0.07 : 0.045))
        )
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onTapGesture { toggle() }
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hovering = h } }
        .opacity(appeared ? 1 : 0)
        .offset(y: appeared ? 0 : 6)
        .animation(.smooth(duration: 0.4), value: appeared)
    }

    private var header: some View {
        HStack(spacing: 9) {
            ProviderRings(group: group, size: 52, stroke: 4, logo: 18, animateIn: appeared)
            VStack(alignment: .leading, spacing: 1) {
                Text(group.provider)
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                Text([group.group, group.plan].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .lineLimit(2)
                if group.freeResets > 0 {
                    Text("\(group.freeResets) free reset\(group.freeResets == 1 ? "" : "s")")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6).padding(.vertical, 1.5)
                        .background(Capsule().fill(Color.primary.opacity(0.06)))
                        .padding(.top, 2)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func limitLine(_ row: LimitRow) -> some View {
        let level = Level(remaining: row.remaining)
        return HStack(spacing: 4) {
            Text(row.metric).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 2)
            Text(Fmt.percent(row.remaining))
                .fontWeight(.semibold)
                .monospacedDigit()
                .foregroundStyle(Theme.text(for: level))
                .contentTransition(.numericText(value: row.remaining))
            Text(row.resetsAt.map { providersShortReset($0, now: now) } ?? "")
                .monospacedDigit()
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .frame(minWidth: 34, alignment: .trailing)
        }
        .font(.system(size: 10.5))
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
            Text(label).font(.system(size: 10)).foregroundStyle(.tertiary)
        }
    }

    // MARK: Expanded

    private var detail: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 9) {
                ForEach(group.rows) { row in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(row.metric).font(.system(size: 11, weight: .medium))
                            Spacer()
                            Text("\(Fmt.percent(row.remaining)) left")
                                .font(.system(size: 11, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(Theme.text(for: Level(remaining: row.remaining)))
                        }
                        PaceBar(row: row, animateIn: appeared)
                        Text(paceSentence(row, group: group, now: now))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if !models.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    SectionHeader(title: "Models today", trailing: nil)
                    ForEach(models, id: \.name) { m in
                        HStack {
                            Text(Fmt.model(m.name)).foregroundStyle(.secondary).lineLimit(1)
                            Spacer()
                            Text(Fmt.money(m.cost)).monospacedDigit()
                        }
                        .font(.system(size: 11))
                    }
                }
            }
            if !sessions.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    SectionHeader(title: "Latest sessions", trailing: nil).padding(.bottom, 2)
                    ForEach(recent) { s in
                        Button { onSelect(s) } label: {
                            HStack(spacing: 8) {
                                Text(Redact.project(s.projectName)).lineLimit(1)
                                Spacer(minLength: 6)
                                Text(Fmt.model(s.primaryModel)).foregroundStyle(.secondary).lineLimit(1)
                                Text(Fmt.money(s.cost)).monospacedDigit().frame(minWidth: 40, alignment: .trailing)
                            }
                            .font(.system(size: 11))
                            .padding(.vertical, 4)
                            .hoverRow()
                        }
                        .buttonStyle(.plain)
                    }
                }
            } else {
                Text("No sessions today.").font(.system(size: 10.5)).foregroundStyle(.tertiary)
            }
        }
    }

    private var models: [(name: String, cost: Double)] {
        var by: [String: Double] = [:]
        for s in sessions { by[s.primaryModel, default: 0] += s.cost }
        return by.map { (name: $0.key, cost: $0.value) }.sorted { $0.cost > $1.cost }.prefix(4).map { $0 }
    }

    private var recent: [SessionRow] {
        Array(sessions.sorted { $0.lastActiveMs > $1.lastActiveMs }.prefix(3))
    }
}

/// "3h 28m" when close, else the weekday ("Sun"), so it fits a half-width tile.
fileprivate func providersShortReset(_ date: Date, now: Date) -> String {
    if date.timeIntervalSince(now) < 20 * 3600 { return Fmt.reset(date, now: now) }
    let f = DateFormatter()
    f.setLocalizedDateFormatFromTemplate("EEE")
    return f.string(from: date)
}
