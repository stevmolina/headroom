import Foundation
import SwiftUI

enum PlanStatus: String, Equatable, Hashable {
    case hot, onTrack, underused, fresh, untouched, unknown

    fileprivate var sortOrder: Int {
        switch self {
        case .hot: return 0
        case .onTrack: return 1
        case .underused: return 2
        case .fresh: return 3
        case .untouched: return 4
        case .unknown: return 5
        }
    }
}

struct SubQuota: Hashable {
    var label: String
    var used: Double
}

struct PlanInsight: Identifiable, Hashable {
    var id: String
    var provider: String
    var group: String?
    var plan: String?
    var primaryMetric: String
    var usedPercent: Double
    var elapsedPercent: Double?
    var paceRatio: Double?
    var projectedPercent: Double?
    var status: PlanStatus
    var runsOutIn: TimeInterval?
    var resetsAt: Date?
    /// A shorter window projected to blow its cap, when the primary is calm.
    var hotQuotaLabel: String?
    var shortWindowNote: String?
    var subQuotas: [SubQuota]
    var lastWindowUnused: Double?
    var weekSpend: Double
    var weekMessages: Int
    var costPerMessage: Double?
    var cacheHitPercent: Double?

    var shortName: String {
        switch provider.lowercased() {
        case "opencode": return "OC"
        case "antigravity":
            let g = (group ?? "").lowercased()
            if g.contains("gemini") { return "AG·G" }
            if g.contains("claude") || g.contains("gpt") { return "AG·C" }
            return "AG"
        default: return provider
        }
    }

    var subtitle: String { [plan, group].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ") }

    var badgeText: String {
        switch status {
        case .hot:
            if let hotQuotaLabel { return "\(hotQuotaLabel) hot" }
            return String(format: "%.2f× · hot", paceRatio ?? 1)
        case .onTrack: return String(format: "%.2f× · on pace", paceRatio ?? 1)
        case .underused: return "~\(Int(max(0, 100 - (projectedPercent ?? 0)).rounded()))% unused"
        case .fresh: return "New" + (shortWindowNote.map { " · " + $0 } ?? "")
        case .untouched: return "Untouched"
        case .unknown: return "No pace"
        }
    }
}

struct ProviderWaste: Identifiable, Hashable {
    var id: String
    var displayName: String
    var providerKey: String
    var spend: Double
    var count: Int
}

struct WasteReport: Equatable {
    var totalSpend: Double
    var totalSessions: Int
    var tinyCount: Int
    var tinySpend: Double
    var tinyPercent: Double
    var coldCacheCount: Int
    var coldCacheSpend: Double
    var overallCacheHitPercent: Double?
    var byProvider: [ProviderWaste]
    var topTinySessions: [SessionRow]
}

enum InsightsEngine {
    static func plans(groups: [LimitGroup], weekSessions: [SessionRow],
                      peaks: [String: [QuotaHistory.WindowPeak]], now: Date) -> [PlanInsight] {
        // Count non-Antigravity cards per provider so multiple accounts of the
        // same provider do not double-count shared local sessions.
        var providerCardCounts: [String: Int] = [:]
        for group in groups where !group.rows.isEmpty {
            let key = ProviderPalette.key(for: group.provider)
            if key != "antigravity" {
                let bucket = key == "other" ? group.provider.lowercased() : key
                providerCardCounts[bucket, default: 0] += 1
            }
        }

        return groups.compactMap { group in
            // The headline quota is the longest window: weekly for most plans,
            // monthly for OpenCode Go. Ties and unknown windows keep the
            // first row, as `max(by:)` keeps the first maximum.
            guard let row = group.rows.max(by: { window($0) < window($1) }) else { return nil }
            let elapsed = Burn.elapsedPercent(label: label(row), resetsAt: row.resetsAt, now: now)
            let measuredElapsed = elapsed.flatMap { $0 >= 10 ? $0 : nil }
            let ratio = measuredElapsed.map { row.used / $0 }
            let projected = measuredElapsed.map { min(250, row.used / ($0 / 100)) }

            let otherRows = group.rows.filter { $0.id != row.id }
            // A shorter window can still blow its cap first (a weekly cap
            // under a calm monthly): keep that warning on the plan.
            let blowing = otherRows.compactMap { other -> (row: LimitRow, projected: Double)? in
                guard let otherElapsed = Burn.elapsedPercent(label: label(other), resetsAt: other.resetsAt, now: now),
                      otherElapsed >= 10 else { return nil }
                let otherProjected = min(250, other.used / (otherElapsed / 100))
                return otherProjected > 105 ? (other, otherProjected) : nil
            }.max { $0.projected < $1.projected }

            var status: PlanStatus
            if row.used < 0.5, row.resetsAt == nil || (elapsed ?? 100) >= 10 {
                status = .untouched
            } else if let elapsed, elapsed < 10 {
                status = .fresh
            } else if let projected {
                status = projected > 105 ? .hot : (projected >= 70 ? .onTrack : .underused)
            } else {
                status = .unknown
            }
            if blowing != nil { status = .hot }
            let shortWindow = otherRows.filter { window($0) > 0 && window($0) < window(row) }
                .min { window($0) < window($1) }
            let windowLen = window(row)
            let maxPeakAge = max(windowLen * 1.6, 10 * 86400)
            let referenceDate = row.resetsAt ?? now
            let previousPeak = peaks[row.id]?.filter { peak in
                let gap = referenceDate.timeIntervalSince(peak.resetsAt)
                if row.resetsAt != nil { return gap >= 600 && gap <= maxPeakAge }
                return gap >= 0 && gap <= maxPeakAge
            }.max { $0.resetsAt < $1.resetsAt }

            let key = ProviderPalette.key(for: group.provider)
            let bucket = key == "other" ? group.provider.lowercased() : key
            let ambiguousAccount = key != "antigravity" && (providerCardCounts[bucket] ?? 0) > 1
            let sessions = ambiguousAccount ? [] : weekSessions.filter { matches($0, group: group) }
            let spend = sessions.reduce(0) { $0 + $1.cost }
            let messages = sessions.reduce(0) { $0 + $1.messageCount }

            return PlanInsight(
                id: group.id, provider: group.provider, group: group.group, plan: group.plan,
                primaryMetric: row.metric, usedPercent: row.used, elapsedPercent: elapsed,
                paceRatio: ratio, projectedPercent: projected, status: status,
                runsOutIn: blowing?.row.runsOutIn ?? row.runsOutIn, resetsAt: row.resetsAt,
                hotQuotaLabel: (projected ?? 0) > 105 ? nil : blowing.map { $0.row.metric },
                shortWindowNote: status == .fresh ? shortWindow.map { "\(label($0)) \(Fmt.percent($0.used))" } : nil,
                subQuotas: otherRows.map { SubQuota(label: $0.metric, used: $0.used) },
                lastWindowUnused: previousPeak.map { max(0, 100 - $0.maxUsed) },
                weekSpend: spend, weekMessages: messages,
                costPerMessage: messages > 0 ? spend / Double(messages) : nil,
                cacheHitPercent: cacheHit(sessions)
            )
        }.sorted { lhs, rhs in
            if lhs.status != rhs.status { return lhs.status.sortOrder < rhs.status.sortOrder }
            switch lhs.status {
            case .hot: return (lhs.projectedPercent ?? 0) > (rhs.projectedPercent ?? 0)
            case .underused: return lhs.usedPercent > rhs.usedPercent
            default: return false
            }
        }
    }

    static func waste(sessions: [SessionRow]) -> WasteReport {
        let totalSpend = sessions.reduce(0) { $0 + $1.cost }
        let tiny = sessions.filter { $0.messageCount <= 2 && $0.cost > 0 }
        let tinySpend = tiny.reduce(0) { $0 + $1.cost }
        let cold = sessions.filter { $0.cost > 0.05 && Double($0.input) + Double($0.cacheWrite) > Double($0.cacheRead) }
        let grouped = Dictionary(grouping: tiny) { Fmt.client($0.client) }
        let providers = grouped.map { name, rows -> ProviderWaste in
            let spend = rows.reduce(0.0) { $0 + $1.cost }
            return ProviderWaste(id: name, displayName: name, providerKey: ProviderPalette.key(for: name),
                                 spend: spend, count: rows.count)
        }
        let byProvider = providers.sorted { $0.spend == $1.spend ? $0.id < $1.id : $0.spend > $1.spend }

        return WasteReport(totalSpend: totalSpend, totalSessions: sessions.count,
                           tinyCount: tiny.count, tinySpend: tinySpend,
                           tinyPercent: totalSpend > 0 ? 100 * tinySpend / totalSpend : 0,
                           coldCacheCount: cold.count, coldCacheSpend: cold.reduce(0) { $0 + $1.cost },
                           overallCacheHitPercent: cacheHit(sessions), byProvider: byProvider,
                           topTinySessions: Array(tiny.sorted { $0.cost > $1.cost }.prefix(5)))
    }

    private static func label(_ row: LimitRow) -> String { row.rawLabel.isEmpty ? row.metric : row.rawLabel }
    private static func window(_ row: LimitRow) -> TimeInterval { Burn.windowLength(label: label(row)) ?? 0 }

    private static func matches(_ session: SessionRow, group: LimitGroup) -> Bool {
        let provider = ProviderPalette.key(for: group.provider)
        let client = ProviderPalette.key(for: session.client)
        guard client == provider else { return false }
        if provider == "other" {
            return Fmt.client(session.client).caseInsensitiveCompare(group.provider) == .orderedSame
        }
        // Antigravity reports separate quotas for Gemini and Claude/GPT models.
        if provider == "antigravity", group.provider.lowercased().contains("antigravity"), let name = group.group {
            let quota = name.lowercased()
            let model = session.primaryModel.lowercased()
            if quota.contains("gemini") { return model.contains("gemini") }
            if quota.contains("claude") || quota.contains("gpt") {
                return ["claude", "gpt", "opus", "sonnet", "haiku", "fable"].contains(where: model.contains)
            }
        }
        return true
    }

    private static func cacheHit(_ sessions: [SessionRow]) -> Double? {
        var reads = 0.0
        var total = 0.0
        for session in sessions {
            reads += Double(session.cacheRead)
            total += Double(session.input) + Double(session.cacheWrite) + Double(session.cacheRead)
        }
        return total > 0 ? 100 * reads / total : nil
    }
}

// MARK: - Insights tab

enum InsightsMode: String, CaseIterable { case pace = "Pace", forecast = "Forecast" }

struct ProvidersInsights: View {
    @Environment(UsageStore.self) private var store
    var appeared: Bool
    @Binding var mode: InsightsMode
    @Binding var selectedPlanID: String?
    var onOpenWaste: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Namespace private var modes

    var body: some View {
        let plans = InsightsEngine.plans(groups: store.limitGroups, weekSessions: store.weekSessions,
                                        peaks: store.windowPeaks, now: store.now)
        let waste = InsightsEngine.waste(sessions: store.weekSessions)
        VStack(alignment: .leading, spacing: 12) {
            modeRow(plans)
            if plans.isEmpty {
                Placeholder(text: store.isRefreshingUsage ? "Reading quotas…" : "No quota data yet")
            }
            switch mode {
            case .pace:
                VStack(spacing: 4) {
                    ForEach(plans) { plan in
                        InsightPaceRow(plan: plan, appeared: appeared, selected: selectedPlanID == plan.id) {
                            withAnimation(.smooth(duration: 0.22)) {
                                selectedPlanID = selectedPlanID == plan.id ? nil : plan.id
                            }
                        }
                    }
                }
                paceWasteCard(waste)
            case .forecast:
                if let active = plans.first(where: { $0.id == selectedPlanID }) ?? plans.first {
                    ForecastPlot(plans: plans, selectedPlanID: $selectedPlanID)
                    inspector(active)
                }
                forecastWasteCard(waste)
            }
        }
    }

    private func modeRow(_ plans: [PlanInsight]) -> some View {
        let hot = plans.filter { $0.status == .hot }.count
        let under = plans.filter { $0.status == .underused || $0.status == .untouched }.count
        return HStack(spacing: 9) {
            HStack(spacing: 2) {
                ForEach(InsightsMode.allCases, id: \.self) { option in
                    Button {
                        withAnimation(.smooth(duration: 0.22)) { mode = option }
                    } label: {
                        Text(option.rawValue)
                            .font(.system(size: 11, weight: mode == option ? .semibold : .medium))
                            .foregroundStyle(mode == option ? .primary : .secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background {
                                if mode == option {
                                    Capsule()
                                        .fill(colorScheme == .dark ? Color.primary.opacity(0.10)
                                              : Color(nsColor: .controlBackgroundColor))
                                        .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
                                        .matchedGeometryEffect(id: "insights-mode", in: modes)
                                }
                            }
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(mode == option ? .isSelected : [])
                }
            }
            .padding(2)
            .background(Color.primary.opacity(0.06), in: Capsule())
            Spacer(minLength: 0)
            if hot > 0 { statusDot("\(hot) hot", color: ProviderPalette.color(key: "claude")) }
            if under > 0 { statusDot("\(under) under", color: ProviderPalette.color(key: "antigravity")) }
            if !plans.isEmpty, hot == 0, under == 0 {
                if plans.allSatisfy({ $0.status == .onTrack && $0.paceRatio != nil }) {
                    statusDot("All on pace", color: Theme.live)
                } else {
                    Text("No pace alerts").font(.system(size: 10.5)).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func paceWasteCard(_ waste: WasteReport) -> some View {
        Button(action: onOpenWaste) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    SectionHeader(title: "Token waste · 7d")
                    Text(store.weekSessionsFetchedAt == nil ? "—" : "\(tinyPercent(waste)) (\(Fmt.money(waste.tinySpend)))")
                        .font(.system(size: 11, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(Theme.amber)
                    insightChevron
                }
                insightHairline
                HStack(alignment: .top, spacing: 8) {
                    wasteMetric("Tiny chats (≤2)", value: store.weekSessionsFetchedAt == nil ? "—" : Fmt.count(waste.tinyCount))
                    wasteMetric("Cold cache", value: store.weekSessionsFetchedAt == nil ? "—" : Fmt.count(waste.coldCacheCount))
                    wasteMetric("Cache hit", value: waste.overallCacheHitPercent.map(Fmt.percent) ?? "—",
                                color: (waste.overallCacheHitPercent ?? 0) >= 80 ? Theme.live : .primary)
                }
            }
            .padding(10)
            .modifier(InsightCard(radius: 11))
        }
        .buttonStyle(.plain)
    }

    private func wasteMetric(_ title: String, value: String, color: Color = .primary) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 10)).foregroundStyle(.secondary)
            Text(value).font(.system(size: 12, weight: .semibold)).monospacedDigit().foregroundStyle(color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func forecastWasteCard(_ waste: WasteReport) -> some View {
        Button(action: onOpenWaste) {
            HStack(spacing: 6) {
                statusDot(store.weekSessionsFetchedAt == nil ? "Token waste" : "\(tinyPercent(waste)) token waste",
                          color: Theme.amber)
                Spacer(minLength: 0)
                if store.weekSessionsFetchedAt != nil {
                    Text("\(Fmt.count(waste.tinyCount)) tiny chats · \(Fmt.money(waste.tinySpend))")
                        .foregroundStyle(.secondary)
                }
                insightChevron
            }
            .font(.system(size: 10.5))
            .monospacedDigit()
            .padding(10)
            .modifier(InsightCard(radius: 10, fill: Theme.amber.opacity(0.10)))
        }
        .buttonStyle(.plain)
    }

    private func inspector(_ plan: PlanInsight) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: [plan.provider, plan.subtitle].filter { !$0.isEmpty }.joined(separator: " · "),
                          trailing: "Click any bar")
                .padding(.bottom, 4)
            insightHairline
            DetailLine(label: "\(plan.primaryMetric) quota pace", value: paceSummary(plan))
            if plan.status == .underused || (plan.subQuotas.isEmpty && plan.lastWindowUnused != nil) {
                let projected = plan.projectedPercent.map { "~\(Fmt.percent(max(0, 100 - $0))) projected" }
                let last = plan.lastWindowUnused.map { "\(Fmt.percent($0)) last reset" }
                DetailLine(label: "Left unused at reset", value: [projected, last].compactMap { $0 }.joined(separator: " · "))
            } else {
                DetailLine(label: "Other quotas", value: subQuotaSummary(plan) ?? "No sub-quotas")
            }
            DetailLine(label: "Efficiency (7d)", value: efficiency(plan, cacheLabel: "cached")
                       ?? (store.isRefreshingWeekSessions ? "Reading sessions…" : "No 7d sessions"), last: true)
        }
        .padding(.horizontal, 2)
    }

    private func paceSummary(_ plan: PlanInsight) -> String {
        let used = Fmt.percent(plan.usedPercent)
        switch plan.status {
        case .untouched: return "\(used) used (untouched)"
        case .fresh: return "Just reset" + (plan.shortWindowNote.map { " · " + $0 } ?? "")
        default:
            guard let elapsed = plan.elapsedPercent, let ratio = plan.paceRatio else { return "\(used) used" }
            let period = ["weekly", "week"].contains(plan.primaryMetric.lowercased()) ? "week" : "window"
            return "\(used) at \(Fmt.percent(elapsed)) of \(period) (\(String(format: "%.2f×", ratio)))"
        }
    }
}

private struct InsightPaceRow: View {
    var plan: PlanInsight
    var appeared: Bool
    var selected: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    ProviderMark(provider: plan.provider, size: 13)
                    Text(plan.provider).font(.system(size: 12, weight: .semibold)).lineLimit(1).layoutPriority(1)
                    if !plan.subtitle.isEmpty {
                        Text(plan.subtitle).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 2)
                    Text(Fmt.percent(plan.usedPercent))
                        .font(.system(size: 11.5, weight: .semibold))
                    Text(plan.badgeText).font(.system(size: 10)).foregroundStyle(badgeColor)
                }
                .lineLimit(1)
                .monospacedDigit()
                UtilizationPaceBar(usedPercent: plan.usedPercent, elapsedPercent: plan.elapsedPercent,
                                   tint: ProviderPalette.color(for: plan.provider), appeared: appeared)
                if selected {
                    HStack(spacing: 6) {
                        let quotas = subQuotaSummary(plan) ?? "No sub-quotas"
                        Text(quotas).lineLimit(1).help(quotas)
                        Spacer(minLength: 0)
                        if let detail { Text(detail).lineLimit(1).help(detail).layoutPriority(1) }
                    }
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .modifier(InsightCard(radius: 8, fill: Color.primary.opacity(selected ? 0.05 : 0)))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var badgeColor: Color {
        switch plan.status {
        case .hot: return ProviderPalette.color(key: "claude")
        case .untouched: return ProviderPalette.color(key: "antigravity")
        default: return .secondary
        }
    }

    private var detail: String? {
        if let runsOut = plan.runsOutIn { return "Runs out in \(Fmt.about(runsOut))" }
        if let unused = plan.lastWindowUnused {
            let period = ["weekly", "week"].contains(plan.primaryMetric.lowercased()) ? "Last wk" : "Last reset"
            return "\(period): \(Fmt.percent(unused)) unused"
        }
        return efficiency(plan, cacheLabel: "cache")
    }
}

private struct UtilizationPaceBar: View {
    var usedPercent: Double
    var elapsedPercent: Double?
    var tint: Color
    var appeared: Bool

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(tint.opacity(0.18)).frame(height: 6)
                Capsule().fill(tint)
                    .frame(width: appeared ? width * min(100, max(0, usedPercent)) / 100 : 0, height: 6)
                if let elapsedPercent {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Color.primary.opacity(0.88))
                        .frame(width: 2, height: 12)
                        .offset(x: max(0, min(width - 2, width * elapsedPercent / 100 - 1)))
                }
            }
            .frame(height: geo.size.height)
        }
        .frame(height: 12)
        .animation(.spring(response: 0.7, dampingFraction: 0.86), value: appeared)
        .animation(.spring(response: 0.7, dampingFraction: 0.86), value: usedPercent)
        .help(elapsedPercent.map { "\(Fmt.percent($0)) of window elapsed" } ?? "Window elapsed unavailable")
        .accessibilityHidden(true)
    }
}

private struct ForecastPlot: View {
    var plans: [PlanInsight]
    @Binding var selectedPlanID: String?

    private let gutter: CGFloat = 54
    private let baseline: CGFloat = 131
    private let scaleHeight: CGFloat = 114

    var body: some View {
        let maxProjected = plans.compactMap(\.projectedPercent).max() ?? 0
        let maxScale = max(140, ceil((maxProjected + 15) / 10) * 10)
        VStack(alignment: .leading, spacing: 6) {
            SectionHeader(title: "Projected use by reset", trailing: "% of each plan")
            GeometryReader { geo in
                let plotWidth = max(0, geo.size.width - gutter)
                let columnWidth = plotWidth / CGFloat(max(1, min(plans.count, 7)))
                let capY = baseline - scaleHeight * 100 / maxScale
                let bandHeight = scaleHeight * 25 / maxScale
                ZStack(alignment: .topLeading) {
                    Rectangle().fill(Theme.live.opacity(0.10))
                        .frame(width: plotWidth, height: bandHeight)
                        .offset(y: capY)
                    Path { path in
                        path.move(to: CGPoint(x: 0, y: capY))
                        path.addLine(to: CGPoint(x: plotWidth, y: capY))
                    }
                    .stroke(Color.primary.opacity(0.28), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    chartLabel("100% cap", y: capY - 6)
                    chartLabel("sweet spot", y: capY + max(8, bandHeight / 2))

                    ScrollViewReader { reader in
                        ScrollView(.horizontal, showsIndicators: plans.count > 7) {
                            HStack(spacing: 0) {
                                ForEach(plans) { plan in
                                    column(plan, width: columnWidth, scale: maxScale)
                                        .id(plan.id)
                                }
                            }
                        }
                        .scrollDisabled(plans.count <= 7)
                        .onChange(of: selectedPlanID, initial: true) { _, selection in
                            if let selection, plans.count > 7 {
                                reader.scrollTo(selection, anchor: .center)
                            }
                        }
                    }
                    .frame(width: plotWidth)
                }
            }
            .frame(height: 150)
            if plans.contains(where: { $0.status == .fresh }) {
                let allWeekly = plans.filter { $0.status == .fresh }
                    .allSatisfy { ["weekly", "week"].contains($0.primaryMetric.lowercased()) }
                Text(allWeekly ? "*Weekly window reset recently" : "*Quota window reset recently")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12))
    }

    private func chartLabel(_ text: String, y: CGFloat) -> some View {
        Text(text)
            .font(.system(size: 9))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .offset(y: y - 5)
    }

    private func column(_ plan: PlanInsight, width: CGFloat, scale: Double) -> some View {
        let activeID = selectedPlanID.flatMap { id in plans.contains { $0.id == id } ? id : nil } ?? plans.first?.id
        let selected = activeID == plan.id
        let dimmed = !selected && activeID != nil
        let tint = ProviderPalette.color(for: plan.provider)
        let projected = plan.projectedPercent
        let placeholder = plan.status == .untouched || plan.status == .fresh || plan.status == .unknown || projected == nil
        let height = placeholder ? 10 : max(1, scaleHeight * (projected ?? 0) / scale)
        let label = plan.status == .untouched ? "0%" : plan.status == .fresh ? "New*" : projected.map(Fmt.percent) ?? "—"

        return Button {
            withAnimation(.smooth(duration: 0.2)) { selectedPlanID = plan.id }
        } label: {
            VStack(spacing: 4) {
                VStack(spacing: 3) {
                    Text(verbatim: label).font(.system(size: 10, weight: .semibold)).monospacedDigit()
                    RoundedRectangle(cornerRadius: 6)
                        .fill(placeholder && plan.status != .fresh ? .clear : tint.opacity(plan.status == .fresh ? 0.9 : 1))
                        .overlay {
                            if placeholder && plan.status != .fresh {
                                RoundedRectangle(cornerRadius: 6)
                                    .strokeBorder(tint, style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                            }
                        }
                        .overlay {
                            if selected {
                                RoundedRectangle(cornerRadius: 7)
                                    .strokeBorder(tint, lineWidth: 1.5)
                                    .padding(-2)
                            }
                        }
                        .frame(width: min(32, max(8, width - 8)), height: height)
                }
                .frame(height: baseline, alignment: .bottom)
                Text(plan.shortName)
                    .font(.system(size: 10, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? .primary : .secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .padding(.horizontal, 2)
            }
            .frame(width: width)
            .contentShape(Rectangle())
            // No wash on unselected bars: the outline and label weight
            // already mark the selection, and 45% opacity made every
            // other provider colour read as pastel.
            .opacity(dimmed ? 0.92 : 1)
        }
        .buttonStyle(.plain)
        .accessibilityLabel([plan.provider, plan.subtitle, label].filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help([plan.provider, plan.subtitle].filter { !$0.isEmpty }.joined(separator: " · "))
    }
}

// MARK: - Token waste drilldown

struct WasteDetailView: View {
    @Environment(UsageStore.self) private var store
    var onBack: () -> Void
    var onSelect: (SessionRow) -> Void
    @State private var pageHeight: CGFloat = 520

    var body: some View {
        let waste = InsightsEngine.waste(sessions: store.weekSessions)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Button(action: onBack) {
                    HStack(spacing: 3) {
                        Image(systemName: "chevron.left").font(.system(size: 11, weight: .semibold))
                        Text("Insights")
                    }
                }
                .buttonStyle(IconButtonStyle())
                .keyboardShortcut(.cancelAction)
                Spacer()
                Text("Last 7 days").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            insightHairline

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    if store.weekSessionsFetchedAt != nil {
                        hero(waste)
                        providerBreakdown(waste)
                        cacheStatus(waste)
                        tinySessions(waste)
                    } else {
                        Placeholder(text: store.isRefreshingWeekSessions ? "Reading 7-day sessions…" : "7-day sessions unavailable")
                    }
                }
                .padding(16)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { pageHeight = $0 }
            }
            .frame(height: min(pageHeight, PanelSize.pageMax))
        }
    }

    private func hero(_ waste: WasteReport) -> some View {
        HStack(alignment: .bottom, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: tinyPercent(waste))
                    .font(.system(size: 28, weight: .semibold, design: .rounded))
                    .foregroundStyle(Theme.amber)
                Text("of 7-day spend in ≤2-msg chats").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 3) {
                Text(Fmt.money(waste.tinySpend)).font(.system(size: 18, weight: .semibold))
                Text("\(Fmt.count(waste.tinyCount)) of \(Fmt.count(waste.totalSessions)) chats")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .monospacedDigit()
    }

    private func providerBreakdown(_ waste: WasteReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Where waste comes from", trailing: "Tiny chats (≤2 msgs)")
            if waste.byProvider.isEmpty {
                Text("No paid tiny chats").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            ForEach(waste.byProvider.prefix(4)) { provider in
                let tint = ProviderPalette.color(key: provider.providerKey)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(provider.displayName).fontWeight(.medium)
                        Spacer(minLength: 0)
                        Text("\(Fmt.money(provider.spend)) · \(provider.count == 1 ? "1 chat" : "\(Fmt.count(provider.count)) chats")")
                            .foregroundStyle(.secondary).monospacedDigit()
                    }
                    .font(.system(size: 11))
                    GeometryReader { geo in
                        Capsule().fill(tint.opacity(0.14))
                            .overlay(alignment: .leading) {
                                Capsule().fill(tint)
                                    .frame(width: geo.size.width * min(1, provider.spend / max(waste.tinySpend, 0.0001)))
                            }
                    }
                    .frame(height: 5)
                }
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 11))
    }

    private func cacheStatus(_ waste: WasteReport) -> some View {
        HStack(spacing: 6) {
            if let hit = waste.overallCacheHitPercent {
                statusDot("Overall cache \(Fmt.percent(hit))", color: Theme.live)
            } else {
                Text("Cache hit unavailable").foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Text("\(Fmt.count(waste.coldCacheCount)) cold starts (\(Fmt.money(waste.coldCacheSpend)))")
                .foregroundStyle(.secondary)
        }
        .font(.system(size: 10.5))
        .monospacedDigit()
        .padding(9)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder private func tinySessions(_ waste: WasteReport) -> some View {
        if !waste.topTinySessions.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                SectionHeader(title: "Costliest tiny chats", trailing: "Click to inspect")
                    .padding(.bottom, 6)
                ForEach(waste.topTinySessions) { session in
                    insightHairline
                    Button { onSelect(session) } label: {
                        HStack(spacing: 8) {
                            ProviderMark(provider: session.client, size: 13)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(Redact.project(session.projectName)).font(.system(size: 12, weight: .semibold))
                                Text("\(Fmt.model(session.primaryModel)) · \(session.messageCount == 1 ? "1 msg" : "\(session.messageCount) msgs") · \(Fmt.tokens(session.totalTokens)) tokens")
                                    .font(.system(size: 10)).foregroundStyle(.secondary)
                            }
                            .lineLimit(1)
                            Spacer(minLength: 0)
                            Text(Fmt.money(session.cost)).font(.system(size: 11.5, weight: .semibold)).monospacedDigit()
                            insightChevron
                        }
                        .padding(.vertical, 7)
                        .hoverRow()
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

// MARK: - Shared Insights pieces

private var insightHairline: some View { Rectangle().fill(Theme.hairline).frame(height: 1) }

private var insightChevron: some View {
    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary)
}

private func statusDot(_ text: String, color: Color) -> some View {
    HStack(spacing: 4) {
        Circle().fill(color).frame(width: 5, height: 5)
        Text(text).font(.system(size: 10.5, weight: .medium)).monospacedDigit()
    }
    .foregroundStyle(color)
}

private func tinyPercent(_ waste: WasteReport) -> String { String(format: "%.1f%%", waste.tinyPercent) }

private func subQuotaSummary(_ plan: PlanInsight) -> String? {
    guard !plan.subQuotas.isEmpty else { return nil }
    return plan.subQuotas.map { "\($0.label) \(Fmt.percent($0.used))" }.joined(separator: " · ")
}

private func efficiency(_ plan: PlanInsight, cacheLabel: String) -> String? {
    let cost = plan.costPerMessage.map { value in
        value < 1 ? String(format: "%.1f¢/msg", value * 100) : "\(Fmt.money(value))/msg"
    }
    let hit = plan.cacheHitPercent.map { "\(Fmt.percent($0)) \(cacheLabel)" }
    let parts = [cost, hit].compactMap { $0 }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
}

private struct InsightCard: ViewModifier {
    var radius: CGFloat
    var fill: Color = Color.primary.opacity(0.045)
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: radius)
                    .fill(fill)
                    .overlay {
                        RoundedRectangle(cornerRadius: radius)
                            .fill(Color.primary.opacity(hovering ? 0.04 : 0))
                    }
            }
            .contentShape(RoundedRectangle(cornerRadius: radius))
            .onHover { value in withAnimation(.easeOut(duration: 0.12)) { hovering = value } }
    }
}
