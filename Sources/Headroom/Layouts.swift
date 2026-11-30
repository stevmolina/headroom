import SwiftUI

/// The panel's size: narrow, one short page at a time.
enum PanelSize {
    static let width: CGFloat = 380
    /// The tallest the panel grows before its page scrolls.
    static let height: CGFloat = 730
    /// The tallest a tab's page grows before it scrolls.
    static let pageMax: CGFloat = 640
}

// MARK: - Tabs

/// The panel body: one short page at a time. Limits, Today (with what is
/// running now), and Sessions.
struct TabsLayout: View {
    enum Tab: String, CaseIterable { case limits = "Limits", today = "Today", sessions = "Sessions" }

    @Environment(UsageStore.self) private var store
    var appeared: Bool
    var onSelect: (SessionRow) -> Void
    /// Owned by PanelView so the tab survives a trip into session detail.
    @Binding var tab: Tab
    /// The page's own height, so the panel fits it instead of leaving a gap.
    @State private var pageHeight: CGFloat = 200

    var body: some View {
        if store.style.isDashboard {
            ScrollView(.vertical, showsIndicators: false) {
                Group {
                    switch store.style {
                    case .overview: DashOverview(appeared: appeared, onSelect: onSelect)
                    case .providers: DashProviders(appeared: appeared, onSelect: onSelect)
                    case .pulse: DashPulse(appeared: appeared, onSelect: onSelect)
                    default: DashTabs(appeared: appeared, onSelect: onSelect)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 16)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { pageHeight = $0 }
            }
            .frame(height: min(pageHeight, PanelSize.pageMax))
        } else {
            tabbed
        }
    }

    private var tabbed: some View {
        VStack(spacing: 0) {
            if store.style == .classic {
                Picker("", selection: $tab.animation(.smooth(duration: 0.25))) {
                    ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            } else {
                PillTabs(tab: $tab)
                    .padding(.horizontal, 12)
                    .padding(.top, 10)
                    .padding(.bottom, 8)
            }

            ScrollView(.vertical, showsIndicators: false) {
                Group {
                    switch tab {
                    case .limits:
                        switch store.style {
                        case .classic: LimitsSection(showsTitle: false, appeared: appeared)
                        case .card: CardLimits(appeared: appeared)
                        case .focus: FocusLimits(appeared: appeared)
                        default: RingsLimits(appeared: appeared)
                        }
                    case .today:
                        VStack(alignment: .leading, spacing: 22) {
                            TodaySection(showsTitle: false, appeared: appeared)
                            NowSection(onSelect: onSelect)
                        }
                    case .sessions:
                        SessionsSection(showsTitle: false, onSelect: onSelect)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 16)
                .transition(.opacity)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { pageHeight = $0 }
            }
            .frame(height: min(pageHeight, PanelSize.pageMax))
        }
    }
}
