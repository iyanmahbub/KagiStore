import SwiftUI

/// Files destination. Content lands with its subsystem; the screen
/// exists so navigation and deep links have a real target today.
struct FilesView: View {
    var body: some View {
        ContentUnavailableView("Files", systemImage: "folder")
    }
}
