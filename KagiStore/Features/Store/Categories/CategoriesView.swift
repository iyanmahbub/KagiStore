import SwiftUI

/// Categories shelf of the Store tab. Rows arrive with the catalog feed
/// work; the empty state keeps the tab honest until then.
struct CategoriesView: View {
    var body: some View {
        ContentUnavailableView("Categories", systemImage: "rectangle.3.group")
    }
}
