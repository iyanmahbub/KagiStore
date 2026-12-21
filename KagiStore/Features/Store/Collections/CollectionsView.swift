import SwiftUI

/// Collections shelf of the Store tab. Rows arrive with the catalog feed
/// work; the empty state keeps the tab honest until then.
struct CollectionsView: View {
    var body: some View {
        ContentUnavailableView("Collections", systemImage: "square.stack")
    }
}
