import SwiftUI

/// Alternative Agents layouts, picked with `HEADROOM_AGENTS_LAYOUT`
/// (tiles, projects, timeline) or the automation command "agents:<name>".
enum AgentsLayout: String, CaseIterable {
    case list, tiles, projects, timeline

    static var initial: AgentsLayout {
        AgentsLayout(rawValue: ProcessInfo.processInfo.environment["HEADROOM_AGENTS_LAYOUT"] ?? "") ?? .list
    }
}

/// Header styles for the projects layout: `HEADROOM_AGENTS_HEADER` or "agentsheader:<name>".
enum AgentsHeader: String, CaseIterable {
    case cards, divided, sentence, share, live

    static var initial: AgentsHeader {
        AgentsHeader(rawValue: ProcessInfo.processInfo.environment["HEADROOM_AGENTS_HEADER"] ?? "") ?? .cards
    }
}

/// Today's sessions grouped by tool, shared by the layouts.
struct AgentsToolGroup: Identifiable {
    var id: String
    var name: String
    var total: Double
    var rows: [SessionRow]

    static func build(_ sessions: [SessionRow]) -> [AgentsToolGroup] {
        Dictionary(grouping: sessions, by: \.client)
            .map { k, v in
                AgentsToolGroup(id: k, name: Fmt.client(k), total: v.reduce(0) { $0 + $1.cost },
                                rows: v.sorted { $0.cost > $1.cost })
            }
            .sorted { $0.total > $1.total }
    }
}

// MARK: - Shared pieces

/// One bar split by tool share of today's spend.
private struct ToolShareBar: View {
    var groups: [AgentsToolGroup]
    var height: CGFloat = 8

    var body: some View {
        let total = max(groups.reduce(0) { $0 + $1.total }, 0.0001)
        GeometryReader { geo in
            HStack(spacing: 2) {
                ForEach(groups) { g in
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(ProviderPalette.color(for: g.id))
                        .frame(width: max(3, (geo.size.width - CGFloat(groups.count - 1) * 2) * g.total / total))
                }
            }
        }
        .frame(height: height)
        .clipShape(RoundedRectangle(cornerRadius: height / 2, style: .continuous))
    }
}

/// Small rounded card used by the tile and stat layouts.
private struct Card<Content: View>: View {
    var tint: Color? = nil
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill((tint ?? Color.primary).opacity(tint == nil ? 0.045 : 0.09))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.06))
            )
    }
}

/// Spend per hour of the day, attributed to the hour each session last ran.
private func hourly(_ rows: [SessionRow]) -> [Double] {
    var bins = Array(repeating: 0.0, count: 24)
    let cal = Calendar.current
    for s in rows { bins[cal.component(.hour, from: s.lastActive)] += s.cost }
    return bins
}

private struct HourSpark: View {
    var values: [Double]
    var color: Color
    var nowHour: Int

    var body: some View {
        let peak = max(values.max() ?? 0, 0.0001)
        HStack(alignment: .bottom, spacing: 1.5) {
            ForEach(0..<24, id: \.self) { h in
                RoundedRectangle(cornerRadius: 1, style: .continuous)
                    .fill(h > nowHour ? Color.primary.opacity(0.05) : color.opacity(values[h] > 0 ? 0.9 : 0.15))
                    .frame(height: max(2, 22 * values[h] / peak))
            }
        }
        .frame(height: 22, alignment: .bottom)
    }
}

private struct LiveChip: View {
    var s: SessionRow
    var onSelect: (SessionRow) -> Void

    var body: some View {
        Button { onSelect(s) } label: {
            HStack(spacing: 6) {
                LiveDot()
                ProviderMark(provider: s.client, size: 11)
                VStack(alignment: .leading, spacing: 0) {
                    Text(Redact.project(s.projectName)).font(.system(size: 11.5, weight: .medium)).lineLimit(1)
                    Text("\(Fmt.model(s.primaryModel)) · \(Fmt.duration(s.duration))")
                        .font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                }
                Text(Fmt.money(s.cost)).font(.system(size: 11, weight: .semibold)).monospacedDigit()
            }
            .padding(.horizontal, 9).padding(.vertical, 6)
            .background(Capsule().fill(Theme.live.opacity(0.1)))
            .overlay(Capsule().strokeBorder(Theme.live.opacity(0.25)))
        }
        .buttonStyle(.plain)
    }
}

private struct LiveStrip: View {
    var live: [SessionRow]
    var onSelect: (SessionRow) -> Void

    var body: some View {
        if !live.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                SectionHeader(title: "Running now", trailing: "\(live.count)")
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) { ForEach(live) { LiveChip(s: $0, onSelect: onSelect) } }
                }
            }
        }
    }
}

// MARK: - Option A: tool tiles

/// A 2-column grid of tool cards, each with its spend, share and hourly rhythm.
struct AgentsTiles: View {
    var sessions: [SessionRow]
    var live: [SessionRow]
    var now: Date
    var onSelect: (SessionRow) -> Void

    var body: some View {
        let groups = AgentsToolGroup.build(sessions)
        let total = groups.reduce(0) { $0 + $1.total }
        let nowHour = Calendar.current.component(.hour, from: now)
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(sessions.count) sessions").font(.system(size: 12, weight: .semibold))
                    Text("across \(groups.count) tools").font(.system(size: 11)).foregroundStyle(.secondary)
                    Spacer()
                }
                ToolShareBar(groups: groups)
            }
            LiveStrip(live: live, onSelect: onSelect)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                ForEach(groups) { g in tile(g, total: total, nowHour: nowHour) }
            }
        }
    }

    private func tile(_ g: AgentsToolGroup, total: Double, nowHour: Int) -> some View {
        let color = ProviderPalette.color(for: g.id)
        return Card {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    ProviderMark(provider: g.id, size: 13)
                    Text(g.name).font(.system(size: 11.5, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 0)
                    Text("\(Int((g.total / max(total, 0.0001) * 100).rounded()))%")
                        .font(.system(size: 10, weight: .medium)).monospacedDigit().foregroundStyle(color)
                }
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(Fmt.money(g.total)).font(.system(size: 18, weight: .semibold)).monospacedDigit()
                    Text("\(g.rows.count) sess").font(.system(size: 10)).foregroundStyle(.secondary)
                }
                HourSpark(values: hourly(g.rows), color: color, nowHour: nowHour)
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(g.rows.prefix(2)) { s in
                        Button { onSelect(s) } label: {
                            HStack(spacing: 4) {
                                Text(Redact.project(s.projectName)).font(.system(size: 10.5)).lineLimit(1)
                                Spacer(minLength: 2)
                                Text(Fmt.money(s.cost)).font(.system(size: 10.5)).monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

// MARK: - Option B: by project

/// Four headline stats, then one row per project with a bar split by tool.
struct AgentsProjects: View {
    var sessions: [SessionRow]
    var live: [SessionRow]
    var onSelect: (SessionRow) -> Void
    @State private var header = AgentsHeader.initial

    private struct Project: Identifiable {
        var id: String
        var total: Double
        var rows: [SessionRow]
        var byTool: [(tool: String, cost: Double)]
        var time: TimeInterval
    }

    var body: some View {
        let projects = Dictionary(grouping: sessions, by: { Redact.project($0.projectName) })
            .map { k, v -> Project in
                let tools = Dictionary(grouping: v, by: \.client)
                    .map { (tool: $0.key, cost: $0.value.reduce(0) { $0 + $1.cost }) }
                    .sorted { $0.cost > $1.cost }
                return Project(id: k, total: v.reduce(0) { $0 + $1.cost }, rows: v.sorted { $0.cost > $1.cost },
                               byTool: tools, time: v.reduce(0) { $0 + $1.duration })
            }
            .sorted { $0.total > $1.total }
        let top = max(projects.first?.total ?? 0, 0.0001)
        let total = sessions.reduce(0) { $0 + $1.cost }
        let topModel = Dictionary(grouping: sessions, by: \.primaryModel)
            .max { $0.value.reduce(0) { $0 + $1.cost } < $1.value.reduce(0) { $0 + $1.cost } }?.key

        VStack(alignment: .leading, spacing: 14) {
            headerView(total: total, topModel: topModel)
            VStack(alignment: .leading, spacing: 2) {
                SectionHeader(title: "Projects", trailing: "\(projects.count)").padding(.bottom, 4)
                ForEach(projects.prefix(8)) { p in projectRow(p, top: top) }
                if projects.count > 8 {
                    Text("+\(projects.count - 8) more").font(.system(size: 10.5)).foregroundStyle(.secondary)
                        .padding(.top, 2)
                }
            }
        }
    }

    @ViewBuilder
    private func headerView(total: Double, topModel: String?) -> some View {
        let avg = Fmt.money(sessions.isEmpty ? 0 : total / Double(sessions.count))
        let model = topModel.map(Fmt.model) ?? "–"
        Group {
            switch header {
            case .cards:
                HStack(spacing: 6) {
                    stat("Sessions", "\(sessions.count)")
                    stat("Running", "\(live.count)", tint: live.isEmpty ? nil : Theme.live)
                    stat("Avg", avg)
                    stat("Top model", model)
                }
            case .divided:
                // Open numbers, thin rules between them, no boxes.
                HStack(alignment: .top, spacing: 0) {
                    plain("Sessions", "\(sessions.count)")
                    rule
                    plain("Running", "\(live.count)", dot: !live.isEmpty)
                    rule
                    plain("Avg / session", avg)
                    rule
                    plain("Top model", model)
                }
                .padding(.vertical, 2)
            case .sentence:
                // One quiet line of text under the tab bar.
                (Text("\(sessions.count)").fontWeight(.semibold) + Text(" sessions  ·  ")
                 + Text("\(live.count)").fontWeight(.semibold).foregroundColor(live.isEmpty ? nil : Theme.live)
                 + Text(" running  ·  ") + Text(avg).fontWeight(.semibold) + Text(" avg  ·  mostly ")
                 + Text(model).fontWeight(.semibold))
                    .font(.system(size: 11.5)).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                    .minimumScaleFactor(0.8)
            case .share:
                // Where the money went, by tool, with counts as a caption.
                let groups = AgentsToolGroup.build(sessions)
                VStack(alignment: .leading, spacing: 8) {
                    ToolShareBar(groups: groups, height: 10)
                    LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)],
                              alignment: .leading, spacing: 5) {
                        ForEach(groups.prefix(6)) { g in
                            HStack(spacing: 4) {
                                Circle().fill(ProviderPalette.color(for: g.id)).frame(width: 6, height: 6)
                                Text(g.name).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                                Text(Fmt.money(g.total)).font(.system(size: 10.5, weight: .semibold)).monospacedDigit()
                            }
                        }
                    }
                    Text("\(sessions.count) sessions · \(live.count) running · \(avg) avg")
                        .font(.system(size: 10.5)).foregroundStyle(.tertiary).monospacedDigit()
                }
            case .live:
                // What is running now leads; totals shrink to a caption.
                VStack(alignment: .leading, spacing: 7) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("\(sessions.count) sessions").font(.system(size: 12, weight: .semibold))
                        Text("\(avg) avg · mostly \(model)").font(.system(size: 11)).foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    LiveStrip(live: live, onSelect: onSelect)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .headroomCommand)) { note in
            if let c = note.object as? String, c.hasPrefix("agentsheader:"),
               let h = AgentsHeader(rawValue: String(c.dropFirst(13))) { header = h }
        }
    }

    private var rule: some View {
        Rectangle().fill(Color.primary.opacity(0.1)).frame(width: 1, height: 30).padding(.horizontal, 10)
    }

    private func plain(_ label: String, _ value: String, dot: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                if dot { Circle().fill(Theme.live).frame(width: 6, height: 6) }
                Text(value).font(.system(size: 16, weight: .semibold)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.6)
            }
            Text(label).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func stat(_ label: String, _ value: String, tint: Color? = nil) -> some View {
        Card(tint: tint) {
            VStack(alignment: .leading, spacing: 2) {
                Text(label.uppercased()).font(.system(size: 8.5, weight: .semibold)).tracking(0.5)
                    .foregroundStyle(.secondary).lineLimit(1)
                Text(value).font(.system(size: 13, weight: .semibold)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
        }
    }

    private func projectRow(_ p: Project, top: Double) -> some View {
        Button { if let s = p.rows.first { onSelect(s) } } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(p.id).font(.system(size: 12, weight: .medium)).lineLimit(1)
                    HStack(spacing: -3) {
                        ForEach(p.byTool.prefix(4), id: \.tool) { t in
                            ProviderMark(provider: t.tool, size: 10)
                                .padding(2)
                                .background(Circle().fill(.background))
                        }
                    }
                    Spacer(minLength: 4)
                    Text("\(p.rows.count) · \(Fmt.duration(p.time))")
                        .font(.system(size: 10)).foregroundStyle(.secondary).monospacedDigit()
                    Text(Fmt.money(p.total)).font(.system(size: 12, weight: .semibold)).monospacedDigit()
                        .frame(minWidth: 52, alignment: .trailing)
                }
                GeometryReader { geo in
                    HStack(spacing: 1.5) {
                        ForEach(p.byTool, id: \.tool) { t in
                            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                                .fill(ProviderPalette.color(for: t.tool))
                                .frame(width: max(2, (geo.size.width - CGFloat(p.byTool.count - 1) * 1.5) * t.cost / top))
                        }
                    }
                }
                .frame(height: 5)
            }
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverRow()
    }
}

// MARK: - Option C: day timeline

/// One lane per tool across today's hours, each session a bar from its
/// first to last message, then the five costliest sessions.
struct AgentsTimeline: View {
    var sessions: [SessionRow]
    var live: [SessionRow]
    var now: Date
    var onSelect: (SessionRow) -> Void

    var body: some View {
        let groups = AgentsToolGroup.build(sessions)
        let start = Calendar.current.startOfDay(for: now)
        let first = sessions.map(\.firstActive).min() ?? start
        let from = Calendar.current.date(bySettingHour: Calendar.current.component(.hour, from: max(first, start)),
                                         minute: 0, second: 0, of: now) ?? start
        let span = max(now.timeIntervalSince(from), 3600)
        let topCost = max(sessions.map(\.cost).max() ?? 0, 0.0001)
        let liveIDs = Set(live.map(\.id))

        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                SectionHeader(title: "Today", trailing: live.isEmpty ? nil : "\(live.count) running")
                ForEach(groups) { g in
                    HStack(spacing: 8) {
                        HStack(spacing: 5) {
                            ProviderMark(provider: g.id, size: 11)
                            Text(g.name).font(.system(size: 10.5, weight: .medium)).lineLimit(1)
                        }
                        .frame(width: 84, alignment: .leading)
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.primary.opacity(0.05)).frame(height: 14)
                                ForEach(g.rows) { s in
                                    let x = max(0, s.firstActive.timeIntervalSince(from)) / span * geo.size.width
                                    let w = max(3, s.duration / span * geo.size.width)
                                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                        .fill(ProviderPalette.color(for: g.id)
                                            .opacity(liveIDs.contains(s.id) ? 1 : 0.3 + 0.6 * s.cost / topCost))
                                        .frame(width: min(w, geo.size.width - x), height: 14)
                                        .offset(x: x)
                                }
                            }
                        }
                        .frame(height: 14)
                        Text(Fmt.money(g.total)).font(.system(size: 10.5, weight: .semibold)).monospacedDigit()
                            .frame(width: 50, alignment: .trailing)
                    }
                }
                HStack {
                    Spacer().frame(width: 92)
                    HStack {
                        ForEach(0..<4) { i in
                            let t = from.addingTimeInterval(span * Double(i) / 3)
                            Text(t, format: .dateTime.hour())
                                .font(.system(size: 9)).foregroundStyle(.tertiary)
                            if i < 3 { Spacer() }
                        }
                    }
                    Spacer().frame(width: 50)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                SectionHeader(title: "Costliest sessions", trailing: "\(sessions.count) total").padding(.bottom, 3)
                ForEach(Array(sessions.sorted { $0.cost > $1.cost }.prefix(6).enumerated()), id: \.element.id) { i, s in
                    Button { onSelect(s) } label: {
                        HStack(spacing: 8) {
                            Text("\(i + 1)").font(.system(size: 10, weight: .semibold)).monospacedDigit()
                                .foregroundStyle(.tertiary).frame(width: 12)
                            ProviderMark(provider: s.client, size: 12)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 5) {
                                    Text(Redact.project(s.projectName)).font(.system(size: 11.5)).lineLimit(1)
                                    if liveIDs.contains(s.id) { LiveDot() }
                                }
                                GeometryReader { geo in
                                    Capsule().fill(ProviderPalette.color(for: s.client).opacity(0.8))
                                        .frame(width: max(3, geo.size.width * s.cost / topCost))
                                }
                                .frame(height: 3)
                            }
                            Text(Fmt.model(s.primaryModel))
                                .font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                                .fixedSize()
                            Text(Fmt.money(s.cost)).font(.system(size: 11.5, weight: .medium)).monospacedDigit()
                                .frame(width: 50, alignment: .trailing)
                        }
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .hoverRow()
                }
            }
        }
    }
}
