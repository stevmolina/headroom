import SwiftUI

/// The look of the Limits tab. Chosen in the `…` menu, or with
/// `HEADROOM_STYLE=card|rings|focus|classic` for screenshots.
enum PanelStyle: String, CaseIterable, Identifiable {
    case card, rings, focus, classic
    // Rings-based dashboards (prototypes): each owns the whole page under the header.
    case overview, providers, pulse, ringtabs

    var id: String { rawValue }

    /// True for the dashboards that draw the whole page themselves.
    var isDashboard: Bool { [.overview, .providers, .pulse, .ringtabs].contains(self) }

    var title: String {
        switch self {
        case .overview: return "Rings · Overview"
        case .providers: return "Rings · Providers"
        case .pulse: return "Rings · Pulse"
        case .ringtabs: return "Rings · Tabs"
        case .card: return "Card"
        case .rings: return "Rings"
        case .focus: return "Focus"
        case .classic: return "Classic"
        }
    }

    static var initial: PanelStyle {
        if let env = ProcessInfo.processInfo.environment["HEADROOM_STYLE"], let s = PanelStyle(rawValue: env) { return s }
        if let saved = UserDefaults.standard.string(forKey: "panelStyle"), let s = PanelStyle(rawValue: saved) { return s }
        return .card
    }
}

extension Theme {
    /// Bar fill for a healthy limit in the new styles: dark ink, like Pokebots.
    static let ink = Color.primary.opacity(0.82)
    /// Ring arcs for a healthy limit.
    static let ok = live

    static func ring(for level: Level) -> Color {
        switch level {
        case .normal: return ok
        case .low: return amber
        case .critical: return red
        }
    }
}

// MARK: - Shared pieces

/// The provider logo, or the two-letter monogram when there is no logo.
struct ProviderMark: View {
    var provider: String
    var size: CGFloat = 16

    var body: some View {
        if let image = ProviderLogos.image(for: provider) {
            Image(nsImage: image)
                .renderingMode(image.isTemplate ? .template : .original)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .foregroundStyle(.primary)
                .frame(width: size, height: size)
        } else {
            MonogramView(name: provider, size: size + 4)
        }
    }
}

/// A quota bar with a pace tick: the tick is where the fill would end at an
/// even pace. A fill that stops before the tick is spending too fast.
struct PaceBar: View {
    var row: LimitRow
    var animateIn: Bool
    var height: CGFloat = 5
    var ink: Color = Theme.ink
    /// When set, a healthy bar fills in this provider's color.
    var provider: String? = nil

    var body: some View {
        let level = Level(remaining: row.remaining)
        let tint = provider.map { ProviderPalette.color(for: $0) }
        GeometryReader { geo in
            let w = geo.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(tint.map { $0.opacity(0.18) } ?? Color.primary.opacity(0.09))
                    .frame(height: height)
                Capsule()
                    .fill(level == .normal ? (tint ?? ink) : Theme.color(for: level))
                    .frame(width: row.remaining <= 0 ? 0 : max(height, w * CGFloat(animateIn ? row.remaining / 100 : 0)),
                           height: height)
                if let pace = row.pace {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Color.primary.opacity(0.9))
                        .shadow(color: .black.opacity(0.25), radius: 0.5)
                        .frame(width: 2, height: height + 6)
                        .offset(x: min(w - 2, max(0, w * CGFloat(pace / 100) - 1)))
                        .help("Even pace: \(Fmt.percent(pace)) left")
                }
            }
            .frame(height: geo.size.height)
        }
        .frame(height: height + 6)
        .animation(.spring(response: 0.7, dampingFraction: 0.86), value: animateIn)
        .animation(.spring(response: 0.7, dampingFraction: 0.86), value: row.remaining)
    }
}

/// Up to two rings around the provider logo: outer is the longest window,
/// inner the shortest. Each arc is the share left.
struct ProviderRings: View {
    var group: LimitGroup
    var size: CGFloat = 34
    var stroke: CGFloat = 2.4
    var logo: CGFloat = 15
    var animateIn: Bool

    var body: some View {
        let ordered = group.rows.sorted {
            (Burn.windowLength(label: $0.rawLabel) ?? 0) > (Burn.windowLength(label: $1.rawLabel) ?? 0)
        }
        let rings = Array([ordered.first, ordered.count > 1 ? ordered.last : nil].compactMap { $0 })
        ZStack {
            ForEach(Array(rings.enumerated()), id: \.offset) { index, row in
                let inset = CGFloat(index) * (stroke + 2.2)
                let level = Level(remaining: row.remaining)
                ZStack {
                    Circle().stroke(ProviderPalette.color(for: group.provider).opacity(0.18), lineWidth: stroke)
                    Circle()
                        .trim(from: 0, to: max(0, min(1, animateIn ? row.remaining / 100 : 0)))
                        .stroke(Theme.ring(for: level, provider: group.provider), style: StrokeStyle(lineWidth: stroke, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                .padding(inset + stroke / 2)
            }
            ProviderMark(provider: group.provider, size: logo)
        }
        .frame(width: size, height: size)
        .animation(.spring(response: 0.8, dampingFraction: 0.85), value: animateIn)
    }
}

/// Quiet tabs: plain words, the selected one on a soft capsule.
struct PillTabs: View {
    @Binding var tab: TabsLayout.Tab
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 2) {
            ForEach(TabsLayout.Tab.allCases, id: \.self) { t in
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
                                    .matchedGeometryEffect(id: "tab", in: ns)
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

/// One plain sentence about a limit: used up, running out, fast, or fine.
func paceSentence(_ row: LimitRow, group: LimitGroup, now: Date) -> String {
    let reset = row.resetsAt.map { Fmt.resetPhrase($0, now: now) } ?? "later"
    if row.remaining < 0.5 {
        let free = group.freeResets > 0 ? " You have \(group.freeResets) free reset\(group.freeResets == 1 ? "" : "s")." : ""
        return "Used up. Back \(reset).\(free)"
    }
    if let out = row.warning {
        return "At this pace it runs out in \(Fmt.about(out)), before it resets \(reset)."
    }
    if row.behindPace { return "A bit faster than an even pace. Resets \(reset)." }
    return "On pace. Resets \(reset)."
}

// MARK: - Card (Pokebots look)

struct CardLimits: View {
    @Environment(UsageStore.self) private var store
    var appeared: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if store.limitGroups.isEmpty {
                Placeholder(text: store.isRefreshingUsage ? "Reading quotas…" : "No quota data yet")
            }
            ForEach(Array(store.limitGroups.enumerated()), id: \.element.id) { index, group in
                if index > 0 { Rectangle().fill(Theme.hairline).frame(height: 1).padding(.vertical, 10) }
                HStack(alignment: .top, spacing: 12) {
                    ProviderRings(group: group, animateIn: appeared)
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(group.provider).font(.system(size: 13, weight: .semibold))
                            if let sub = group.group {
                                Text(sub).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            if let plan = group.plan {
                                Text(plan).font(.system(size: 10.5)).foregroundStyle(.tertiary)
                            }
                        }
                        ForEach(group.rows) { row in
                            CardRow(row: row, provider: group.provider, now: store.now, appeared: appeared)
                        }
                        if let note = note(for: group) {
                            Text(note)
                                .font(.system(size: 10.5))
                                .foregroundStyle(noteColor(for: group))
                                .padding(.top, 1)
                        }
                    }
                }
            }
            if !store.problems.isEmpty {
                Rectangle().fill(Theme.hairline).frame(height: 1).padding(.vertical, 10)
                ProblemRows()
            }
        }
    }

    /// One line under a provider only when something needs attention.
    private func note(for group: LimitGroup) -> String? {
        if let row = group.rows.first(where: { $0.warning != nil && $0.remaining >= 0.5 }), let out = row.warning {
            return "\(row.metric) runs out in \(Fmt.about(out)), before the reset"
        }
        if group.freeResets > 0, group.rows.contains(where: { $0.remaining < 0.5 }) {
            return "\(group.freeResets) free reset available"
        }
        return nil
    }

    private func noteColor(for group: LimitGroup) -> Color {
        group.rows.contains(where: { $0.warning != nil && $0.remaining >= 0.5 }) ? Theme.amber : .secondary
    }
}

private struct CardRow: View {
    var row: LimitRow
    var provider: String? = nil
    var now: Date
    var appeared: Bool

    var body: some View {
        let level = Level(remaining: row.remaining)
        HStack(spacing: 10) {
            Text(row.metric)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(width: 54, alignment: .leading)
            PaceBar(row: row, animateIn: appeared, provider: provider)
            Text("\(Fmt.percent(row.remaining)) left")
                .font(.system(size: 12, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(Theme.text(for: level))
                .contentTransition(.numericText(value: row.remaining))
                .frame(width: 66, alignment: .trailing)
            Text(row.resetsAt.map { Fmt.reset($0, now: now) } ?? "")
                .font(.system(size: 11.5))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(width: 58, alignment: .trailing)
                .help(row.resetsAt.map { "Resets \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "")
        }
    }
}

// MARK: - Rings (tiles)

struct RingsLimits: View {
    @Environment(UsageStore.self) private var store
    var appeared: Bool

    var body: some View {
        let groups = store.limitGroups
        VStack(alignment: .leading, spacing: 12) {
            if groups.isEmpty {
                Placeholder(text: store.isRefreshingUsage ? "Reading quotas…" : "No quota data yet")
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(groups) { group in
                    RingTile(group: group, now: store.now, appeared: appeared)
                }
            }
            if let watch = watchLine(groups) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10))
                    Text(watch).fixedSize(horizontal: false, vertical: true)
                }
                .font(.system(size: 11))
                .foregroundStyle(Theme.amber)
            }
            ProblemRows()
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

struct RingTile: View {
    var group: LimitGroup
    var now: Date
    var appeared: Bool
    @State private var hovering = false

    var body: some View {
        VStack(spacing: 8) {
            ProviderRings(group: group, size: 62, stroke: 5, logo: 22, animateIn: appeared)
            VStack(spacing: 1) {
                Text(group.group.map { "\(group.provider) \($0)" } ?? group.provider)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                if let plan = group.plan {
                    Text(plan).font(.system(size: 10)).foregroundStyle(.tertiary).lineLimit(1)
                }
            }
            VStack(spacing: 3) {
                ForEach(group.rows) { row in
                    let level = Level(remaining: row.remaining)
                    HStack(spacing: 4) {
                        Text(row.metric).foregroundStyle(.secondary).lineLimit(1)
                        Spacer(minLength: 2)
                        Text(Fmt.percent(row.remaining))
                            .fontWeight(.semibold)
                            .monospacedDigit()
                            .foregroundStyle(Theme.text(for: level))
                    }
                    .font(.system(size: 10.5))
                    .help(row.resetsAt.map { "Resets \(Fmt.reset($0, now: now))" } ?? "")
                }
                if group.freeResets > 0 {
                    Text("\(group.freeResets) free reset")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6).padding(.vertical, 1.5)
                        .background(Capsule().fill(Color.primary.opacity(0.06)))
                        .padding(.top, 2)
                }
            }
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 9)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(hovering ? 0.07 : 0.045))
        )
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hovering = h } }
    }
}

// MARK: - Focus (one headline, then the rest)

struct FocusLimits: View {
    @Environment(UsageStore.self) private var store
    var appeared: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let hero = headline() {
                FocusHero(group: hero.group, row: hero.row, now: store.now, appeared: appeared)
            } else {
                Placeholder(text: store.isRefreshingUsage ? "Reading quotas…" : "No quota data yet")
            }
            VStack(alignment: .leading, spacing: 10) {
                ForEach(store.limitGroups) { group in
                    HStack(alignment: .center, spacing: 10) {
                        ProviderMark(provider: group.provider, size: 16)
                            .frame(width: 20)
                        Text(group.group.map { "\(group.provider) \($0)" } ?? group.provider)
                            .font(.system(size: 12.5, weight: .medium))
                            .lineLimit(1)
                            .frame(width: 56, alignment: .leading)
                        HStack(spacing: 4) {
                            ForEach(group.rows) { row in Chip(row: row).fixedSize() }
                        }
                        Spacer(minLength: 0)
                    }
                }
            }
            ProblemRows()
        }
    }

    /// The limit to watch: one that runs out before its reset, soonest first;
    /// otherwise the one with the least left (the same one the pill shows).
    private func headline() -> (group: LimitGroup, row: LimitRow)? {
        let all = store.limitGroups.filter { !store.hiddenProviders.contains($0.title) }
            .flatMap { g in g.rows.map { (group: g, row: $0) } }
        if let soon = all.filter({ $0.row.warning != nil && $0.row.remaining >= 0.5 })
            .min(by: { ($0.row.warning ?? 0) < ($1.row.warning ?? 0) }) { return soon }
        return all.min { $0.row.remaining < $1.row.remaining }
    }
}

private struct FocusHero: View {
    var group: LimitGroup
    var row: LimitRow
    var now: Date
    var appeared: Bool

    var body: some View {
        let level = Level(remaining: row.remaining)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                ProviderMark(provider: group.provider, size: 15)
                Text("\(group.provider) · \(row.metric)")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(status)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(statusColor)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(statusColor.opacity(0.13)))
            }
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(Fmt.percent(row.remaining))
                    .font(.system(size: 40, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Theme.text(for: level))
                    .contentTransition(.numericText(value: row.remaining))
                Text("left").font(.system(size: 14, weight: .medium)).foregroundStyle(.secondary)
                Spacer()
                if let r = row.resetsAt {
                    VStack(alignment: .trailing, spacing: 0) {
                        Text("resets").font(.system(size: 10)).foregroundStyle(.tertiary)
                        Text(Fmt.reset(r, now: now)).font(.system(size: 13, weight: .medium)).monospacedDigit()
                    }
                }
            }
            PaceBar(row: row, animateIn: appeared, height: 8, provider: group.provider)
            Text(paceSentence(row, group: group, now: now))
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.045)))
    }

    private var status: String {
        if row.remaining < 0.5 { return "Used up" }
        if row.warning != nil { return "Runs out early" }
        if row.behindPace { return "Fast" }
        return "On pace"
    }

    private var statusColor: Color {
        if row.remaining < 0.5 { return Theme.red }
        if row.warning != nil || row.behindPace { return Theme.amber }
        return Theme.live
    }
}

/// "Session 43%" on a soft capsule, tinted when low.
struct Chip: View {
    var row: LimitRow

    var body: some View {
        let level = Level(remaining: row.remaining)
        let tint: Color = level == .normal ? .primary : Theme.text(for: level)
        HStack(spacing: 4) {
            Text(row.metric).foregroundStyle(.secondary)
            Text(Fmt.percent(row.remaining)).fontWeight(.semibold).monospacedDigit().foregroundStyle(tint)
        }
        .font(.system(size: 10.5))
        .lineLimit(1)
        .padding(.horizontal, 6).padding(.vertical, 3)
        .background(Capsule().fill(level == .normal ? Color.primary.opacity(0.06) : tint.opacity(0.13)))
    }
}

// MARK: - Providers with no reading

/// Providers that are set up but gave no reading: their mark, name and what
/// to do, so nothing silently disappears from the panel.
struct ProblemRows: View {
    @Environment(UsageStore.self) private var store

    var body: some View {
        if !store.problems.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(store.problems) { problem in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        ProviderMark(provider: problem.provider, size: 15)
                            .opacity(0.55)
                            .frame(width: 20)
                            .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
                        VStack(alignment: .leading, spacing: 1) {
                            Text(problem.provider)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(.secondary)
                            Text(problem.fix)
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                        }
                        Spacer(minLength: 0)
                    }
                    .help(problem.message)
                }
            }
        }
    }
}
