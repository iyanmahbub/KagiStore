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
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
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
                    Image(systemName: "line.3.horizontal.decrease")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(sourceID == nil ? Color.secondary : Color.accentColor)
                        .frame(width: 32, height: 32)
                        .background(Color.primary.opacity(0.07), in: Circle())
                }
                .accessibilityLabel("Filter by source: \(selectedSourceTitle)")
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
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 15)
                .padding(.vertical, 8)
                .foregroundStyle(category == item ? Color.white : Color.primary)
                .background(
                    category == item ? Color.blue : Color.primary.opacity(0.08),
                    in: Capsule()
                )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(category == item ? .isSelected : [])
    }
}
