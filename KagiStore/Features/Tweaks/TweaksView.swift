import SwiftUI

/// Tweaks destination. Content lands with its subsystem; the screen
/// exists so navigation and deep links have a real target today.
struct TweaksView: View {
    var body: some View {
        ContentUnavailableView("Tweaks", systemImage: "wrench.and.screwdriver")
    }
}
