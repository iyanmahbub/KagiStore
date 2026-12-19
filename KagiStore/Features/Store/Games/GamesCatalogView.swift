import SwiftUI

/// Games shelf of the Store tab. Rows arrive with the catalog feed
/// work; the empty state keeps the tab honest until then.
struct GamesCatalogView: View {
    var body: some View {
        ContentUnavailableView("Games", systemImage: "gamecontroller")
    }
}
