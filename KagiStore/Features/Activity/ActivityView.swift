import SwiftUI

/// Activity destination. Content lands with its subsystem; the screen
/// exists so navigation and deep links have a real target today.
struct ActivityView: View {
    var body: some View {
        ContentUnavailableView("Activity", systemImage: "list.bullet.rectangle")
    }
}
