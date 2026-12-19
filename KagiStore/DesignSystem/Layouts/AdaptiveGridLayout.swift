import SwiftUI

/// Grid that reflows from two to four columns with the available
/// width — the shelf layout for store rows on iPhone and iPad.
struct AdaptiveGridLayout: View {
    var minimumItemWidth: CGFloat = 150
    let content: () -> AnyView

    var body: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: minimumItemWidth),
                               spacing: 12)],
            spacing: 12
        ) {
            content()
        }
    }
}
