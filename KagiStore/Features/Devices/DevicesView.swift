import SwiftUI

/// Devices destination. Content lands with its subsystem; the screen
/// exists so navigation and deep links have a real target today.
struct DevicesView: View {
    var body: some View {
        ContentUnavailableView("Devices", systemImage: "desktopcomputer")
    }
}
