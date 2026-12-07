import SwiftUI

enum SpendRange: String, CaseIterable {
    case today = "Today"
    case week = "7d"
    case month = "30d"

    var dayCount: Int {
        switch self {
        case .today: return 1
        case .week: return 7
        case .month: return 30
        }
    }

    init?(command: String) {
        switch command.lowercased() {
        case "today", "1d": self = .today
        case "7d", "week": self = .week
        case "30d", "month": self = .month
        default: return nil
        }
    }
}

/// Pure aggregation for the multi-day Spend trend view (7d / 30d).
struct SpendTrendData: Equatable {
    struct ToolRow: Identifiable, Equatable {
        var id: String          // Display name via Fmt.client
        var cost: Double
        var share: Double       // 0...100
        var tokens: Int
        var messages: Int
        /// Daily cost aligned with `SpendTrendData.dates`.
        var daily: [Double]
    }

    var dates: [Date]
    var dailyTotals: [Double]
    var tools: [ToolRow]
    var totalCost: Double
    var totalTokens: Int
    var totalMessages: Int
    var peakDayCost: Double
    var yMax: Double

    static func build(from days: [GraphDay], count: Int, now: Date) -> SpendTrendData {
        let cal = Calendar.current
        let todayStart = cal.startOfDay(for: now)
        let n = max(count, 1)
        let dates: [Date] = (0..<n).reversed().compactMap { offset in
            cal.date(byAdding: .day, value: -offset, to: todayStart)
        }
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let keys = dates.map { formatter.string(from: $0) }
        let byDate = Dictionary(days.map { ($0.date, $0) }, uniquingKeysWith: { _, latest in latest })

        var dailyTotals = Array(repeating: 0.0, count: dates.count)
        var toolDaily: [String: [Double]] = [:]
        var toolCost: [String: Double] = [:]
        var toolTokens: [String: Int] = [:]
        var toolMessages: [String: Int] = [:]
        var totalCost = 0.0
        var totalTokens = 0
        var totalMessages = 0

        for (i, key) in keys.enumerated() {
            guard let day = byDate[key] else { continue }
            dailyTotals[i] = day.totals.cost
            totalCost += day.totals.cost
            totalTokens += day.totals.tokens
            totalMessages += day.totals.messages
            for c in day.clients {
                let name = Fmt.client(c.client)
                if toolDaily[name] == nil {
                    toolDaily[name] = Array(repeating: 0.0, count: dates.count)
                }
                toolDaily[name]![i] += c.cost
                toolCost[name, default: 0] += c.cost
                toolTokens[name, default: 0] += c.totalTokens
                toolMessages[name, default: 0] += c.messages
            }
        }

        let denom = max(totalCost, 0.0001)
        let tools: [ToolRow] = toolCost
            .filter { $0.value > 0 }
            .map { name, cost in
                ToolRow(
                    id: name,
                    cost: cost,
                    share: (cost / denom) * 100,
                    tokens: toolTokens[name] ?? 0,
                    messages: toolMessages[name] ?? 0,
                    daily: toolDaily[name] ?? Array(repeating: 0, count: dates.count)
                )
            }
            .sorted { $0.cost != $1.cost ? $0.cost > $1.cost : $0.id < $1.id }

        let peakSeries = tools.flatMap(\.daily).max() ?? 0
        let peakDayCost = dailyTotals.max() ?? 0
        let yMax = niceCeiling(max(peakSeries, 10))

        return SpendTrendData(
            dates: dates,
            dailyTotals: dailyTotals,
            tools: tools,
            totalCost: totalCost,
            totalTokens: totalTokens,
            totalMessages: totalMessages,
            peakDayCost: peakDayCost,
            yMax: yMax
        )
    }

    /// Rounds the chart ceiling to a clean tick multiple ($20, $50, $100, $200, ...).
    static func niceCeiling(_ value: Double) -> Double {
        let steps: [Double] = [10, 20, 50, 100, 150, 200, 300, 400, 500, 600, 800, 1000, 1500, 2000]
        if let hit = steps.first(where: { $0 >= value * 1.08 }) { return hit }
        return ceil(value * 1.1 / 500) * 500
    }
}

/// Multi-day Spend view (7d / 30d): total, multi-tool daily cost area chart,
/// and per-tool breakdown with real provider icons and click-to-isolate.
struct SpendTrendView: View {
    @Environment(UsageStore.self) private var store
    var range: SpendRange
    var appeared: Bool
    @State private var selectedTool: String?
    @State private var hoveredDay: Int?

    private var sourceDays: [GraphDay] {
        if range == .month && !store.month.isEmpty { return store.month }
        return store.week
    }

    private var data: SpendTrendData {
        SpendTrendData.build(from: sourceDays, count: range.dayCount, now: store.now)
    }

    private var isLoadingMonth: Bool {
        range == .month && store.month.isEmpty && store.isRefreshingMonth
    }

    private var signInNotice: String? {
        store.problems.first { p in
            let f = p.fix.lowercased()
            return f.contains("signed out") || f.contains("login")
        }.map { "\($0.provider): \($0.fix)" }
    }

    private static let exactMoney: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .currency
        f.currencySymbol = "$"
        f.locale = Locale(identifier: "en_US")
        f.minimumFractionDigits = 2
        f.maximumFractionDigits = 2
        return f
    }()

    private static let shortDate: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("MMM d")
        return f
    }()

    private func moneyExact(_ v: Double) -> String {
        Self.exactMoney.string(from: NSNumber(value: v)) ?? Fmt.money(v)
    }

    private func shareLabel(_ pct: Double) -> String {
        if pct > 0 && pct < 0.1 { return "<0.1%" }
        return String(format: "%.1f%%", pct)
    }

    var body: some View {
        let d = data
        let activeTool = selectedTool.flatMap { id in d.tools.first { $0.id == id } }
        let displayTotal = activeTool?.cost ?? d.totalCost
        let displayTokens = activeTool?.tokens ?? d.totalTokens

        VStack(alignment: .leading, spacing: 12) {
            // Big total + tokens/API estimate
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(moneyExact(displayTotal))
                    .font(.system(size: 25, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText(value: displayTotal))
                Spacer(minLength: 4)
                if isLoadingMonth {
                    HStack(spacing: 5) {
                        ProgressView().controlSize(.mini)
                        Text("Loading 30d…")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text(displayTokens > 0 ? "\(Fmt.tokens(displayTokens)) tokens · API est." : "API estimate")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                }
            }

            // Daily cost chart card
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(range == .week ? "DAILY COST · LAST 7 DAYS" : "DAILY COST · LAST 30 DAYS")
                        .font(.system(size: 9.5, weight: .semibold))
                        .tracking(0.6)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 6)
                    chartTrailingLabel(data: d, activeTool: activeTool)
                        .monospacedDigit()
                }
                DailyCostChart(
                    data: d,
                    selectedTool: selectedTool,
                    hoveredDay: $hoveredDay
                )
                .frame(height: 118)
            }
            .padding(.horizontal, 11)
            .padding(.top, 9)
            .padding(.bottom, 7)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.045)))

            // Tool breakdown list
            if d.tools.isEmpty {
                Text(isLoadingMonth ? "Reading 30-day history…" : "No spend recorded in this window.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(d.tools) { t in
                        toolRow(t)
                    }
                }
            }

            if let notice = store.antigravityNotice {
                Text(notice)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .padding(.top, 2)
            }

            if let notice = signInNotice {
                Text(notice)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .padding(.top, 2)
            }
        }
        .onAppear {
            if range == .month { store.ensureMonthLoaded() }
        }
        .onChange(of: range) { _, newValue in
            selectedTool = nil
            hoveredDay = nil
            if newValue == .month { store.ensureMonthLoaded() }
        }
        .animation(.smooth(duration: 0.2), value: selectedTool)
    }

    @ViewBuilder
    private func chartTrailingLabel(data d: SpendTrendData, activeTool: SpendTrendData.ToolRow?) -> some View {
        if let h = hoveredDay, d.dates.indices.contains(h) {
            let value = activeTool.map { $0.daily[h] } ?? d.dailyTotals[h]
            HStack(spacing: 3) {
                Text(Self.shortDate.string(from: d.dates[h]))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Text("·")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                Text(Fmt.money(value))
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.primary)
            }
        } else if let activeTool {
            Button {
                withAnimation(.smooth(duration: 0.2)) { selectedTool = nil }
            } label: {
                HStack(spacing: 3) {
                    Text(activeTool.id)
                    Image(systemName: "xmark").font(.system(size: 7.5, weight: .bold))
                }
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color.primary.opacity(0.08)))
            }
            .buttonStyle(.plain)
        } else {
            Text("peak \(Fmt.money(d.peakDayCost))/d")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
        }
    }

    private func toolRow(_ t: SpendTrendData.ToolRow) -> some View {
        let isSelected = selectedTool == t.id
        let isDimmed = selectedTool != nil && !isSelected
        let tint = ProviderPalette.color(for: t.id)
        return Button {
            withAnimation(.smooth(duration: 0.2)) {
                selectedTool = isSelected ? nil : t.id
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(tint)
                        .frame(width: 7, height: 7)
                    ProviderMark(provider: t.id, size: 14)
                        .frame(width: 16, height: 16)
                    Text(t.id)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                    Text("\(Fmt.count(t.messages)) msgs")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(moneyExact(t.cost))
                        .font(.system(size: 12, weight: .semibold))
                        .monospacedDigit()
                }
                Text(t.tokens > 0
                     ? "\(shareLabel(t.share)) of cost · \(Fmt.tokens(t.tokens)) tokens"
                     : "\(shareLabel(t.share)) of cost")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .padding(.leading, 13)
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isSelected ? Color.primary.opacity(0.06) : .clear)
            )
            .opacity(isDimmed ? 0.36 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Smooth multi-series area/line chart drawn with native Canvas.
fileprivate struct DailyCostChart: View {
    var data: SpendTrendData
    var selectedTool: String?
    @Binding var hoveredDay: Int?

    private static let axisDate: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("MMM d")
        return f
    }()

    var body: some View {
        let count = data.dates.count
        let padL: CGFloat = 36
        let padR: CGFloat = 6
        let padT: CGFloat = 6
        let padB: CGFloat = 16

        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let plotW = max(1, w - padL - padR)
            let plotH = max(1, h - padT - padB)
            let baseY = padT + plotH

            Canvas { ctx, size in
                let yMax = max(data.yMax, 1)
                let ticks: [Double] = [0, yMax / 2, yMax]

                // Gridlines + Y-axis labels
                for val in ticks {
                    let y = baseY - CGFloat(val / yMax) * plotH
                    var grid = Path()
                    grid.move(to: CGPoint(x: padL, y: y))
                    grid.addLine(to: CGPoint(x: size.width - padR, y: y))
                    ctx.stroke(grid, with: .color(.primary.opacity(0.08)), lineWidth: 1)

                    let lbl = val == 0 ? "0" : "$\(Int(val))"
                    let text = Text(lbl)
                        .font(.system(size: 8.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                    ctx.draw(ctx.resolve(text), at: CGPoint(x: padL - 5, y: y), anchor: .trailing)
                }

                // X-axis date labels (start, mid, end)
                if count >= 2 {
                    let marks: [(Int, UnitPoint)] = [
                        (0, .topLeading),
                        (count / 2, .top),
                        (count - 1, .topTrailing),
                    ]
                    for (idx, anchor) in marks where data.dates.indices.contains(idx) {
                        let x = padL + CGFloat(idx) / CGFloat(count - 1) * plotW
                        let label = Self.axisDate.string(from: data.dates[idx]).uppercased()
                        let text = Text(label)
                            .font(.system(size: 8.5))
                            .foregroundStyle(.secondary)
                        ctx.draw(ctx.resolve(text), at: CGPoint(x: x, y: baseY + 4), anchor: anchor)
                    }
                }

                // Series (drawn smallest -> largest so top tool sits cleanly)
                let primaryID = data.tools.first?.id
                for tool in data.tools.reversed() where count >= 2 {
                    let isSelected = selectedTool == tool.id
                    let isDimmed = selectedTool != nil && !isSelected
                    let color = ProviderPalette.color(for: tool.id)

                    let pts: [CGPoint] = (0..<count).map { idx in
                        let v = idx < tool.daily.count ? tool.daily[idx] : 0
                        let x = padL + CGFloat(idx) / CGFloat(count - 1) * plotW
                        let y = baseY - CGFloat(min(yMax, max(0, v)) / yMax) * plotH
                        return CGPoint(x: x, y: y)
                    }

                    let line = smoothPath(pts, maxY: baseY)
                    var area = line
                    if let last = pts.last, let first = pts.first {
                        area.addLine(to: CGPoint(x: last.x, y: baseY))
                        area.addLine(to: CGPoint(x: first.x, y: baseY))
                        area.closeSubpath()
                    }

                    let fillOp: Double = isDimmed ? 0.02 : (isSelected || tool.id == primaryID ? 0.14 : 0.05)
                    let strokeOp: Double = isDimmed ? 0.14 : 0.92
                    let strokeW: CGFloat = isSelected ? 2.1 : (tool.id == primaryID ? 1.7 : 1.25)

                    ctx.fill(area, with: .color(color.opacity(fillOp)))
                    ctx.stroke(line, with: .color(color.opacity(strokeOp)),
                               style: StrokeStyle(lineWidth: strokeW, lineCap: .round, lineJoin: .round))
                }

                // Hover hairline
                if let idx = hoveredDay, count >= 2, idx >= 0, idx < count {
                    let x = padL + CGFloat(idx) / CGFloat(count - 1) * plotW
                    var guide = Path()
                    guide.move(to: CGPoint(x: x, y: padT))
                    guide.addLine(to: CGPoint(x: x, y: baseY))
                    ctx.stroke(guide, with: .color(.primary.opacity(0.22)),
                               style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let pt):
                    guard count >= 2, pt.x >= padL, pt.x <= w - padR else { hoveredDay = nil; return }
                    let frac = (pt.x - padL) / plotW
                    let idx = Int((frac * CGFloat(count - 1)).rounded())
                    hoveredDay = min(max(0, idx), count - 1)
                case .ended:
                    hoveredDay = nil
                }
            }
        }
    }

    /// Catmull-Rom cubic Bezier spline clamped to `maxY` so curves never dip below 0.
    private func smoothPath(_ pts: [CGPoint], maxY: CGFloat) -> Path {
        var path = Path()
        guard pts.count >= 2 else { return path }
        path.move(to: pts[0])
        for i in 0..<(pts.count - 1) {
            let p0 = pts[max(0, i - 1)]
            let p1 = pts[i]
            let p2 = pts[i + 1]
            let p3 = pts[min(pts.count - 1, i + 2)]
            let c1 = CGPoint(
                x: p1.x + (p2.x - p0.x) / 6,
                y: min(maxY, p1.y + (p2.y - p0.y) / 6)
            )
            let c2 = CGPoint(
                x: p2.x - (p3.x - p1.x) / 6,
                y: min(maxY, p2.y - (p3.y - p1.y) / 6)
            )
            path.addCurve(to: p2, control1: c1, control2: c2)
        }
        return path
    }
}
