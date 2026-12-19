import SwiftUI

/// Apps shelf of the Store tab. Rows arrive with the catalog feed
/// work; the empty state keeps the tab honest until then.
struct AppsCatalogView: View {
    var body: some View {
        ContentUnavailableView("Apps", systemImage: "square.grid.2x2")
    }
}
