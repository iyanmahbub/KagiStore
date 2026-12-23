//
//  AdaptiveGridLayout.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI

/// Grid that reflows from two to four columns with the available
/// width — the shelf layout for store rows on iPhone and iPad.
struct AdaptiveGridLayout<Content: View>: View {
    var minimumItemWidth: CGFloat = 150
    @ViewBuilder var content: Content

    var body: some View {
        LazyVGrid(
            columns: [
                GridItem(
                    .adaptive(minimum: minimumItemWidth),
                    spacing: 12)
            ],
            spacing: 12
        ) {
            content
        }
    }
}
