import SwiftUI

/// Backup destination. Content lands with its subsystem; the screen
/// exists so navigation and deep links have a real target today.
struct BackupView: View {
    var body: some View {
        ContentUnavailableView("Backup", systemImage: "archivebox")
    }
}
