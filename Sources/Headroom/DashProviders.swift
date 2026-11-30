import SwiftUI

/// Rings · Providers dashboard. Prototype: owns the whole page under the header.
struct DashProviders: View {
    @Environment(UsageStore.self) private var store
    var appeared: Bool
    var onSelect: (SessionRow) -> Void

    var body: some View {
        Text("Providers")
    }
}
