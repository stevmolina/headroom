import ServiceManagement
import SwiftUI

struct PanelView: View {
    @Environment(UsageStore.self) private var store
    /// The open session, by id, so the detail always shows the latest reading.
    @State private var selectedID: String?
    @State private var showingWaste = false
    @State private var page = ProcessInfo.processInfo.environment["HEADROOM_DASHTAB"]
        .flatMap(ProvidersPage.init(command:)) ?? .providers
    @State private var insightsMode = InsightsMode.pace
    @State private var selectedPlanID: String?

    private var selected: SessionRow? {
        selectedID.flatMap { store.session(by: $0) }
    }
    @State private var appeared = false

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                if let selected {
                    SessionDetailView(session: selected, now: store.now) {
                        withAnimation(.smooth(duration: 0.32)) { self.selectedID = nil }
                    }
                    .transition(detailTransition)
                    .zIndex(2)
                } else if showingWaste {
                    WasteDetailView(onBack: closeWaste, onSelect: open)
                        .transition(detailTransition)
                        .zIndex(1)
                } else {
                    overview
                        .transition(.asymmetric(insertion: .move(edge: .leading).combined(with: .opacity),
                                                removal: .move(edge: .leading).combined(with: .opacity)))
                }
            }
            .frame(maxWidth: .infinity, alignment: .top)
            .clipped()
        }
        .frame(width: PanelSize.width)
        .background(Color(nsColor: PanelBackdrop.tintColor).opacity(PanelBackdrop.tint))
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
            NotificationCenter.default.post(name: .headroomPanelHeight, object: h)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .onAppear { playEntrance() }
        .onReceive(NotificationCenter.default.publisher(for: .headroomPanelOpened)) { _ in playEntrance() }
        .onReceive(NotificationCenter.default.publisher(for: .headroomCommand)) { note in
            command(note.object as? String ?? "")
        }
        .onReceive(NotificationCenter.default.publisher(for: .headroomPanelClosed)) { _ in
            selectedID = nil
            showingWaste = false
            appeared = false
        }
    }

    private var detailTransition: AnyTransition {
        .move(edge: .trailing).combined(with: .opacity)
    }

    private func command(_ command: String) {
        switch command {
        case "back":
            if selectedID != nil {
                withAnimation(.smooth(duration: 0.32)) { selectedID = nil }
            } else if showingWaste {
                closeWaste()
            }
        case "waste:open": openWaste()
        case "waste:close": if showingWaste { closeWaste() }
        case "insights:pace": withAnimation(.smooth(duration: 0.22)) { insightsMode = .pace }
        case "insights:forecast": withAnimation(.smooth(duration: 0.22)) { insightsMode = .forecast }
        default:
            if command.hasPrefix("page:"), let target = ProvidersPage(command: String(command.dropFirst(5))) {
                withAnimation(.smooth(duration: 0.25)) {
                    page = target
                    showingWaste = false
                    selectedID = nil
                }
            } else if command.hasPrefix("insights:select:") {
                let plans = InsightsEngine.plans(groups: store.limitGroups, weekSessions: [],
                                                peaks: [:], now: store.now)
                withAnimation(.smooth(duration: 0.22)) {
                    selectedPlanID = Int(command.dropFirst("insights:select:".count)).flatMap {
                        plans.indices.contains($0) ? plans[$0].id : nil
                    }
                }
            } else if command.hasPrefix("session:"), let index = Int(command.dropFirst(8)) {
                let rows = showingWaste ? InsightsEngine.waste(sessions: store.weekSessions).topTinySessions : store.sessions
                if rows.indices.contains(index) { open(rows[index]) }
            }
        }
    }

    private func openWaste() {
        withAnimation(.smooth(duration: 0.32)) {
            page = .insights
            selectedID = nil
            showingWaste = true
        }
    }

    private func closeWaste() {
        withAnimation(.smooth(duration: 0.32)) {
            selectedID = nil
            showingWaste = false
        }
    }

    // MARK: Overview

    private var overview: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(Theme.hairline).frame(height: 1)
            PanelBody(appeared: appeared, onSelect: open, page: $page, insightsMode: $insightsMode,
                      selectedPlanID: $selectedPlanID, onOpenWaste: openWaste)
            if let error = store.lastError {
                Rectangle().fill(Theme.hairline).frame(height: 1)
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.circle")
                    Text(error).lineLimit(2)
                    Spacer(minLength: 0)
                }
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
        }
    }

    /// Bars grow from zero each time the panel opens.
    private func playEntrance() {
        appeared = false
        withAnimation(.spring(response: 0.7, dampingFraction: 0.86).delay(0.08)) { appeared = true }
    }

    private func open(_ session: SessionRow) {
        withAnimation(.smooth(duration: 0.32)) { selectedID = session.id }
    }

    private var header: some View {
        let refreshing = store.isRefreshingUsage || store.isRefreshingSessions || store.isRefreshingWeekSessions
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Headroom")
                    .font(.system(size: 13, weight: .semibold))
                Text(updatedLabel)
                    .font(.system(size: 10.5))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
            }
            Spacer()
            Button {
                store.refreshAll()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .rotationEffect(.degrees(refreshing ? 360 : 0))
                    .animation(refreshing ? .linear(duration: 0.9).repeatForever(autoreverses: false) : .default,
                               value: refreshing)
            }
            .buttonStyle(IconButtonStyle())
            .help("Refresh now")
            SettingsMenu()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
    }

    private var updatedLabel: String {
        if store.usageFetchedAt == nil && store.isRefreshingUsage { return "Reading tokscale…" }
        let age = Fmt.age(store.usageFetchedAt, now: store.now)
        return "Updated \(age)" + (store.isRefreshingUsage ? " · refreshing" : "")
    }
}

// MARK: - Session detail

struct SessionDetailView: View {
    var session: SessionRow
    var now: Date
    var onBack: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Button(action: onBack) {
                    HStack(spacing: 3) {
                        Image(systemName: "chevron.left").font(.system(size: 11, weight: .semibold))
                        Text("Back")
                    }
                }
                .buttonStyle(IconButtonStyle())
                .keyboardShortcut(.cancelAction)
                Spacer()
                if now.timeIntervalSince(session.lastActive) < 300 {
                    HStack(spacing: 5) { LiveDot(); Text("Running").foregroundStyle(.secondary) }
                        .font(.system(size: 11))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            Rectangle().fill(Theme.hairline).frame(height: 1)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 10) {
                        MonogramView(name: session.client, size: 30)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(Redact.project(session.projectName))
                                .font(.system(size: 15, weight: .semibold))
                                .lineLimit(1)
                            Text(Fmt.client(session.client))
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                    }
                    if let title = session.title, !Redact.enabled {
                        Text(title).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(3)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(Fmt.money(session.cost))
                            .font(.system(size: 30, weight: .semibold))
                            .monospacedDigit()
                        Text(verbatim: "\(Fmt.tokens(session.totalTokens)) tokens across \(Fmt.count(session.messageCount)) messages")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }

                    TokenSplit(session: session)

                    VStack(spacing: 0) {
                        DetailLine(label: "Model", value: session.models.map(Fmt.model).joined(separator: ", "))
                        DetailLine(label: "Duration", value: Fmt.duration(session.duration))
                        DetailLine(label: "Started", value: Fmt.clock(session.firstActive))
                        DetailLine(label: "Last activity", value: Fmt.age(session.lastActive, now: now))
                        DetailLine(label: "Turns", value: "\(session.turnCount)")
                        if session.subagentCount > 0 {
                            DetailLine(label: "Subagents", value: "\(session.subagentCount)")
                        }
                        DetailLine(label: "Project", value: Redact.project(session.projectName), last: true)
                    }
                }
                .padding(16)
            }
        }
    }
}

/// Input, output and cache tokens as one stacked bar with a legend.
private struct TokenSplit: View {
    var session: SessionRow
    @State private var shown = false

    var body: some View {
        let parts: [(String, Int, Double)] = [
            ("Input", session.input, 0.85),
            ("Output", session.output, 0.6),
            ("Cache read", session.cacheRead, 0.32),
            ("Cache write", session.cacheWrite, 0.18),
        ]
        let total = max(1, parts.map(\.1).reduce(0, +))
        VStack(alignment: .leading, spacing: 10) {
            GeometryReader { geo in
                HStack(spacing: 2) {
                    ForEach(parts, id: \.0) { part in
                        if part.1 > 0 {
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .fill(Color.primary.opacity(part.2))
                                .frame(width: max(3, (geo.size.width - 6) * CGFloat(part.1) / CGFloat(total)))
                        }
                    }
                }
                .frame(width: shown ? geo.size.width : 0, alignment: .leading)
                .clipped()
            }
            .frame(height: 6)
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 5) {
                GridRow {
                    legend(parts[0]); legend(parts[1])
                }
                GridRow {
                    legend(parts[2]); legend(parts[3])
                }
            }
        }
        .onAppear { withAnimation(.spring(response: 0.7, dampingFraction: 0.9).delay(0.1)) { shown = true } }
    }

    private func legend(_ part: (String, Int, Double)) -> some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 1.5).fill(Color.primary.opacity(part.2)).frame(width: 8, height: 8)
            Text(part.0).foregroundStyle(.secondary)
            Text(Fmt.tokens(part.1)).monospacedDigit().fontWeight(.medium)
        }
        .font(.system(size: 11))
    }
}

struct DetailLine: View {
    var label: String
    var value: String
    var last = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(label).foregroundStyle(.secondary)
                Spacer()
                Text(value).monospacedDigit().multilineTextAlignment(.trailing).lineLimit(2)
            }
            .font(.system(size: 12))
            .padding(.vertical, 8)
            if !last { Rectangle().fill(Theme.hairline).frame(height: 1) }
        }
    }
}

// MARK: - Small pieces

struct Placeholder: View {
    var text: String
    var body: some View {
        Text(text)
            .font(.system(size: 11.5))
            .foregroundStyle(.tertiary)
            .padding(.vertical, 2)
    }
}

struct IconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        IconButtonBody(configuration: configuration)
    }

    private struct IconButtonBody: View {
        var configuration: Configuration
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .frame(minWidth: 26, minHeight: 24)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.primary.opacity(configuration.isPressed ? 0.12 : hovering ? 0.07 : 0))
                )
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }
    }
}

private struct SettingsMenu: View {
    @Environment(UsageStore.self) private var store
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        Menu {
            Section("Count in the menu bar") {
                ForEach(store.providerNames, id: \.self) { name in
                    Toggle(name, isOn: Binding(
                        get: { !store.hiddenProviders.contains(name) },
                        set: { on in
                            if on { store.hiddenProviders.remove(name) } else { store.hiddenProviders.insert(name) }
                        }
                    ))
                }
            }
            Toggle("Launch at login", isOn: Binding(
                get: { launchAtLogin },
                set: { on in
                    do {
                        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                    } catch {}
                    launchAtLogin = SMAppService.mainApp.status == .enabled
                }
            ))
            Toggle("Recover Muse quota after reset (uses one prompt)", isOn: Binding(
                get: { store.automaticallyRecoverMuse },
                set: { store.automaticallyRecoverMuse = $0 }
            ))
            Divider()
            Text(store.tokscalePath.map { "tokscale: \($0)" } ?? "tokscale not found")
            Divider()
            Button("Quit Headroom") { NSApp.terminate(nil) }
                .keyboardShortcut("q")
        } label: {
            Image(systemName: "ellipsis")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .buttonStyle(IconButtonStyle())
    }
}

// MARK: - Project names

extension SessionRow {
    /// Short project name: the GitHub repo when the folder is a git repo,
    /// else a readable name for the folder. See ProjectNamer.
    var projectName: String { ProjectNamer.name(workspace: workspace, path: workspacePath) }
}

/// Hides project names for public screenshots (`HEADROOM_REDACT=1`).
enum Redact {
    static let enabled = ProcessInfo.processInfo.environment["HEADROOM_REDACT"] == "1"
    private static var names: [String: String] = [:]

    static func project(_ name: String) -> String {
        guard enabled else { return name }
        if let n = names[name] { return n }
        let letter = String(UnicodeScalar(UInt8(65 + names.count % 26)))
        let label = "Project \(letter)"
        names[name] = label
        return label
    }
}
