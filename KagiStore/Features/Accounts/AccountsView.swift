import SwiftUI

/// Accounts destination. Content lands with its subsystem; the screen
/// exists so navigation and deep links have a real target today.
struct AccountsView: View {
    var body: some View {
        ContentUnavailableView("Accounts", systemImage: "person.crop.circle")
    }
}
