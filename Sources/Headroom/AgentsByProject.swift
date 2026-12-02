import SwiftUI

/// Today's sessions grouped by tool, costliest first.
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

/// Today's sessions grouped by project, costliest first, each with its spend per tool.
struct AgentsProject: Identifiable {
    var id: String
    var total: Double
    var rows: [SessionRow]
    var byTool: [(tool: String, cost: Double)]
    var time: TimeInterval

    static func build(_ sessions: [SessionRow]) -> [AgentsProject] {
        Dictionary(grouping: sessions, by: { Redact.project($0.projectName) })
            .map { k, v in
                let tools = Dictionary(grouping: v, by: \.client)
                    .map { (tool: $0.key, cost: $0.value.reduce(0) { $0 + $1.cost }) }
                    .sorted { $0.cost > $1.cost }
                return AgentsProject(id: k, total: v.reduce(0) { $0 + $1.cost }, rows: v.sorted { $0.cost > $1.cost },
                                     byTool: tools, time: v.reduce(0) { $0 + $1.duration })
            }
            .sorted { $0.total > $1.total }
    }
}

/// One bar split by each tool's share of today's spend.
private struct ToolShareBar: View {
    var groups: [AgentsToolGroup]
    var height: CGFloat = 10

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

/// The Agents tab: a share bar with each tool's spend, a caption with the
/// counts, then one row per project with a bar split by tool.
struct AgentsByProject: View {
    var sessions: [SessionRow]
    var live: [SessionRow]
    var onSelect: (SessionRow) -> Void

    static let defaultShown = 10
    @State private var showAll = false

    var body: some View {
        let groups = AgentsToolGroup.build(sessions)
        let projects = AgentsProject.build(sessions)
        let visible = showAll ? projects : Array(projects.prefix(Self.defaultShown))
        let top = max(projects.first?.total ?? 0, 0.0001)
        let total = sessions.reduce(0) { $0 + $1.cost }
        let avg = Fmt.money(sessions.isEmpty ? 0 : total / Double(sessions.count))

        VStack(alignment: .leading, spacing: 14) {
            if sessions.isEmpty {
                Text("No agent sessions yet today")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ToolShareBar(groups: groups)
                    LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading),
                                        GridItem(.flexible(), alignment: .leading)],
                              alignment: .leading, spacing: 5) {
                        ForEach(groups.prefix(6)) { g in
                            HStack(spacing: 4) {
                                Circle().fill(ProviderPalette.color(for: g.id)).frame(width: 6, height: 6)
                                Text(g.name).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                                Text(Fmt.money(g.total)).font(.system(size: 10.5, weight: .semibold)).monospacedDigit()
                            }
                        }
                    }
                    caption(avg: avg)
                }
                VStack(alignment: .leading, spacing: 2) {
                    SectionHeader(title: "Projects", trailing: "\(projects.count)").padding(.bottom, 4)
                    ForEach(visible) { p in projectRow(p, top: top) }
                    if projects.count > Self.defaultShown {
                        Button { showAll.toggle() } label: {
                            Text(showAll ? "Show less" : "+\(projects.count - Self.defaultShown) more")
                                .font(.system(size: 10.5)).foregroundStyle(.secondary)
                                .padding(.top, 2)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func caption(avg: String) -> some View {
        HStack(spacing: 4) {
            Text("\(sessions.count) sessions ·")
            if !live.isEmpty {
                Circle().fill(Theme.live).frame(width: 5, height: 5)
            }
            Text("\(live.count) running · \(avg) avg")
        }
        .font(.system(size: 10.5)).foregroundStyle(.tertiary).monospacedDigit()
    }

    private func projectRow(_ p: AgentsProject, top: Double) -> some View {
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
                    if p.rows.contains(where: { s in live.contains { $0.id == s.id } }) { LiveDot() }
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
