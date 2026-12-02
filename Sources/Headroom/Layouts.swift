import SwiftUI

/// The panel's size: narrow, one short page at a time.
enum PanelSize {
    static let width: CGFloat = 380
    /// The tallest the panel grows before its page scrolls.
    static let height: CGFloat = 730
    /// The tallest a page grows before it scrolls.
    static let pageMax: CGFloat = 640
}

/// The panel body: the providers dashboard, scrolling when it outgrows the panel.
struct PanelBody: View {
    var appeared: Bool
    var onSelect: (SessionRow) -> Void
    @Binding var page: ProvidersPage
    @Binding var insightsMode: InsightsMode
    @Binding var selectedPlanID: String?
    var onOpenWaste: () -> Void
    /// The page's own height, so the panel fits it instead of leaving a gap.
    @State private var pageHeight: CGFloat = 200

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            DashProviders(appeared: appeared, onSelect: onSelect, page: $page, insightsMode: $insightsMode,
                          selectedPlanID: $selectedPlanID, onOpenWaste: onOpenWaste)
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 16)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { pageHeight = $0 }
        }
        .frame(height: min(pageHeight, PanelSize.pageMax))
    }
}
