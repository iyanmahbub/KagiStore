import SwiftUI

/// Updates destination. Content lands with its subsystem; the screen
/// exists so navigation and deep links have a real target today.
struct UpdatesView: View {
    var body: some View {
        ContentUnavailableView("Updates", systemImage: "arrow.triangle.2.circlepath")
    }
}
