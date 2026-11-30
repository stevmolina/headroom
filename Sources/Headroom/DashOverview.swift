import SwiftUI

/// Rings · Overview dashboard. Prototype: owns the whole page under the header.
struct DashOverview: View {
    @Environment(UsageStore.self) private var store
    var appeared: Bool
    var onSelect: (SessionRow) -> Void

    var body: some View {
        Text("Overview")
    }
}
