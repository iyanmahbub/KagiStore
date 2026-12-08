// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Storage
import SwiftUI
import UIKit

/// Search-adjacent category and repository filters for the Discover catalog.
struct DiscoverFiltersBar: View {
    let sources: [StoredRepoSource]
    let updateCount: Int
    @Binding var category: DiscoverCategory
    @Binding var sourceID: UUID?

    private var selectedSourceTitle: String {
        guard let sourceID, let source = sources.first(where: { $0.id == sourceID }) else {
            return "All Sources"
        }
        return source.name
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Browse by category")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Menu {
                    Button("All Sources") { sourceID = nil }
                    ForEach(sources) { source in
                        Button {
                            sourceID = source.id
                        } label: {
                            Label(source.name, systemImage: source.isFavorite ? "pin.fill" : "shippingbox")
                        }
                    }
                } label: {
                    Label(selectedSourceTitle, systemImage: "line.3.horizontal.decrease.circle")
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                }
                .accessibilityLabel("Filter by source")
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(DiscoverCategory.allCases) { item in
                        categoryChip(item)
                    }
                }
            }
        }
        .padding(.horizontal)
    }

    private func categoryChip(_ item: DiscoverCategory) -> some View {
        let title = item == .updates ? "Updates · \(updateCount)" : item.title
        return Button {
            category = item
        } label: {
            Text(title)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 13)
                .padding(.vertical, 9)
                .foregroundStyle(category == item ? Color.accentColor : Color.primary)
                .background(
                    category == item
                        ? Color.accentColor.opacity(0.14)
                        : Color(uiColor: .secondarySystemGroupedBackground),
                    in: Capsule()
                )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(category == item ? .isSelected : [])
    }
}
