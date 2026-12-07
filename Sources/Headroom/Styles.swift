import SwiftUI

extension Theme {
    /// Bar fill for a healthy limit in the new styles: dark ink, like Pokebots.
    static let ink = Color.primary.opacity(0.82)
    /// Ring arcs for a healthy limit.
    static let ok = live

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

// MARK: - Providers with no reading

struct MuseQuotaNotice: View {
    @Environment(UsageStore.self) private var store
    var problem: ProviderProblem

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(store.isRecoveringMuse ? "Refreshing Muse quota…" : problem.fix)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if problem.missingMuseQuota == true && !store.isRecoveringMuse {
                Button("Refresh Muse quota") { store.recoverMuseQuota() }
                    .font(.system(size: 10.5, weight: .medium))
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(!store.canRecoverMuse)
                    .help("Uses one Muse prompt if the quota is still missing")
                Text("May use one Muse prompt")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
            }
        }
        .help(problem.message)
    }
}

/// Providers that are set up but gave no reading: their mark, name and what
/// to do, so nothing silently disappears from the panel.
struct ProblemRows: View {
    @Environment(UsageStore.self) private var store

    var body: some View {
        let problems = store.problems.filter { problem in
            problem.provider != "Muse" || !store.limitGroups.contains { $0.provider == "Muse" }
        }
        if !problems.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(problems) { problem in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        ProviderMark(provider: problem.provider, size: 15)
                            .opacity(0.55)
                            .frame(width: 20)
                            .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
                        VStack(alignment: .leading, spacing: 1) {
                            Text(problem.provider)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(.secondary)
                            if problem.provider == "Muse" {
                                MuseQuotaNotice(problem: problem)
                            } else {
                                Text(problem.fix)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.tertiary)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .textSelection(.enabled)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .help(problem.message)
                }
            }
        }
    }
}
