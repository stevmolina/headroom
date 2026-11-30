import SwiftUI

/// Rings · Pulse dashboard. "Am I about to hit a wall, and what is running right now?"
struct DashPulse: View {
    @Environment(UsageStore.self) private var store
    var appeared: Bool
    var onSelect: (SessionRow) -> Void

    var body: some View {
        let hero = headline()
        VStack(alignment: .leading, spacing: 14) {
            if let hero {
                PulseHero(group: hero.group, row: hero.row, now: store.now, appeared: appeared)
            } else {
                Placeholder(text: store.isRefreshingUsage ? "Reading quotas…" : "No quota data yet")
            }
            let others = store.limitGroups.filter { $0.id != hero?.group.id }
            if !others.isEmpty {
                PulseMinis(groups: others, appeared: appeared)
            }
            PulseNow(onSelect: onSelect)
            PulseBurn(appeared: appeared)
            ProblemRows()
        }
    }

    /// Soonest to run out before its reset; otherwise the least left.
    private func headline() -> (group: LimitGroup, row: LimitRow)? {
        let all = store.limitGroups.filter { !store.hiddenProviders.contains($0.title) }
            .flatMap { g in g.rows.map { (group: g, row: $0) } }
        if let soon = all.filter({ $0.row.warning != nil && $0.row.remaining >= 0.5 })
            .min(by: { ($0.row.warning ?? 0) < ($1.row.warning ?? 0) }) { return soon }
        return all.min { $0.row.remaining < $1.row.remaining }
    }
}

// MARK: - Hero

fileprivate struct PulseHero: View {
    var group: LimitGroup
    var row: LimitRow
    var now: Date
    var appeared: Bool

    private let size: CGFloat = 120
    private let stroke: CGFloat = 10

    var body: some View {
        let level = Level(remaining: row.remaining)
        HStack(spacing: 16) {
            ZStack {
                Circle().stroke(Color.primary.opacity(0.09), lineWidth: stroke)
                Circle()
                    .trim(from: 0, to: max(0, min(1, appeared ? row.remaining / 100 : 0)))
                    .stroke(Theme.ring(for: level), style: StrokeStyle(lineWidth: stroke, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                if let pace = row.pace {
                    // Even-pace mark: a short radial capsule at the angle where the arc would end.
                    Capsule()
                        .fill(Color.primary.opacity(0.8))
                        .frame(width: 2.5, height: stroke + 8)
                        .offset(y: -size / 2 + stroke / 2)
                        .rotationEffect(.degrees(Double(max(0, min(100, pace))) / 100 * 360))
                        .opacity(appeared ? 1 : 0)
                        .help("Even pace: \(Fmt.percent(pace)) left")
                }
                VStack(spacing: 0) {
                    Text(Fmt.percent(row.remaining))
                        .font(.system(size: 30, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(Theme.text(for: level))
                        .contentTransition(.numericText(value: row.remaining))
                    Text(row.metric)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .padding(.horizontal, stroke + 4)
            }
            .frame(width: size - stroke, height: size - stroke)
            .padding(stroke / 2 + 4)
            .animation(.spring(response: 0.9, dampingFraction: 0.85), value: appeared)
            .animation(.spring(response: 0.7, dampingFraction: 0.86), value: row.remaining)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    ProviderMark(provider: group.provider, size: 15)
                    Text(group.group.map { "\(group.provider) \($0)" } ?? group.provider)
                        .font(.system(size: 12.5, weight: .semibold))
                        .lineLimit(1)
                    Text("· \(row.metric)")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if let r = row.resetsAt {
                    HStack(spacing: 4) {
                        Text("Resets").foregroundStyle(.tertiary)
                        Text(Fmt.reset(r, now: now)).foregroundStyle(.primary).monospacedDigit()
                    }
                    .font(.system(size: 11.5))
                }
                Text(paceSentence(row, group: group, now: now))
                    .font(.system(size: 11.5))
                    .foregroundStyle(row.warning != nil && row.remaining >= 0.5 ? Theme.amber : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.045)))
    }
}

// MARK: - Mini rings

fileprivate struct PulseMinis: View {
    var groups: [LimitGroup]
    var appeared: Bool

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(groups) { group in
                    let level = Level(remaining: group.lowest)
                    VStack(spacing: 4) {
                        ProviderRings(group: group, size: 30, stroke: 2.4, logo: 12, animateIn: appeared)
                        Text(Fmt.percent(group.lowest))
                            .font(.system(size: 10.5, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(Theme.text(for: level))
                            .contentTransition(.numericText(value: group.lowest))
                    }
                    .frame(minWidth: 44)
                    .padding(.vertical, 8)
                    .padding(.horizontal, 6)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.045)))
                    .help(group.rows.map { "\($0.metric) \(Fmt.percent($0.remaining))" }.joined(separator: "\n"))
                }
            }
        }
    }
}

// MARK: - Now

fileprivate struct PulseNow: View {
    @Environment(UsageStore.self) private var store
    var onSelect: (SessionRow) -> Void

    var body: some View {
        let live = store.liveSessions
        let top = live.sorted { $0.cost > $1.cost }.prefix(5)
        VStack(alignment: .leading, spacing: 6) {
            SectionHeader(title: "Now", trailing: live.isEmpty ? nil : "\(live.count) running")
            if live.isEmpty {
                Placeholder(text: "No agent is working right now")
            }
            ForEach(Array(top)) { s in
                Button { onSelect(s) } label: {
                    HStack(spacing: 8) {
                        LiveDot()
                        VStack(alignment: .leading, spacing: 1) {
                            Text(Redact.project(s.projectName))
                                .font(.system(size: 12, weight: .medium))
                                .lineLimit(1)
                            Text("\(Fmt.client(s.client)) · \(Fmt.model(s.primaryModel))")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 6)
                        Text(Fmt.duration(store.now.timeIntervalSince(s.firstActive)))
                            .font(.system(size: 10.5))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Text(Fmt.money(s.cost))
                            .font(.system(size: 12, weight: .medium))
                            .monospacedDigit()
                            .contentTransition(.numericText(value: s.cost))
                            .frame(minWidth: 44, alignment: .trailing)
                    }
                    .padding(.vertical, 3)
                    .hoverRow()
                }
                .buttonStyle(.plain)
            }
            if live.count > 5 {
                Text("+\(live.count - 5) more")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .padding(.leading, 18)
            }
        }
    }
}

// MARK: - Burn

fileprivate struct PulseBurn: View {
    @Environment(UsageStore.self) private var store
    var appeared: Bool

    private static func hourly(_ sessions: [SessionRow]) -> [Double] {
        var buckets = Array(repeating: 0.0, count: 24)
        for s in sessions { buckets[Calendar.current.component(.hour, from: s.lastActive)] += s.cost }
        return buckets
    }

    var body: some View {
        let cal = Calendar.current
        let todays = store.sessions.filter { cal.isDate($0.lastActive, inSameDayAs: store.now) }
        let spend = store.today?.totals.cost ?? 0
        let start = todays.map(\.firstActive).min()
        let hours = start.map { max(1, store.now.timeIntervalSince($0) / 3600) } ?? 0
        let buckets = Self.hourly(todays)
        let peak = max(buckets.max() ?? 0, 0.01)
        let current = cal.component(.hour, from: store.now)

        HStack(alignment: .bottom, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("TODAY")
                    .font(.system(size: 10, weight: .semibold)).tracking(0.7)
                    .foregroundStyle(.tertiary)
                Text(Fmt.money(spend))
                    .font(.system(size: 22, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText(value: spend))
                Text(hours > 0 ? "\(Fmt.money(spend / hours)) / hour" : "No spend yet")
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(0..<24, id: \.self) { h in
                    let isNow = h == current
                    ZStack(alignment: .bottom) {
                        Capsule().fill(Color.primary.opacity(0.06))
                        Capsule()
                            .fill(Color.primary.opacity(isNow ? 0.7 : 0.28))
                            .frame(height: buckets[h] > 0 ? max(3, 28 * CGFloat(appeared ? buckets[h] / peak : 0)) : 0)
                    }
                    .frame(width: 4, height: 28)
                    .help("\(h):00  \(Fmt.money(buckets[h]))")
                }
            }
            .animation(.spring(response: 0.8, dampingFraction: 0.85).delay(0.05), value: appeared)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.045)))
    }
}
