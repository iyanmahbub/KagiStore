import SwiftUI

/// Signing Mode destination. Content lands with its subsystem; the screen
/// exists so navigation and deep links have a real target today.
struct SigningModeView: View {
    var body: some View {
        ContentUnavailableView("Signing Mode", systemImage: "signature")
            .navigationTitle("Signing Mode")
    }
}
