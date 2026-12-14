// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

/// Compact, horizontally scrollable filters for the Library's app and container sections.
struct LibraryOverviewCard: View {
    let appCount: Int
    let installedCount: Int
    let archivedCount: Int
    let containerCount: Int
    let importedCount: Int
    let updateCount: Int
    @Binding var selection: LibraryView.LibraryBucket

    var body: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(LibraryView.LibraryBucket.allCases) { bucket in
                        filterChip(bucket)
                    }
                }
                .padding(.horizontal, 2)
                .padding(.vertical, 3)
            }
            .contentMargins(.horizontal, 8, for: .scrollContent)
            .listRowBackground(Color.clear)
        }
    }

    private func filterChip(_ bucket: LibraryView.LibraryBucket) -> some View {
        Button {
            selection = bucket
        } label: {
            HStack(spacing: 5) {
                Image(systemName: symbol(for: bucket))
                    .font(.caption2.weight(.semibold))
                Text(bucket.rawValue)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Text("\(count(for: bucket))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(selection == bucket ? Color.white.opacity(0.82) : Color.secondary)
            }
            .foregroundStyle(selection == bucket ? Color.white : Color.primary)
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .background {
                Capsule().fill(selection == bucket ? AppTheme.accent : Color(uiColor: .tertiarySystemGroupedBackground))
            }
            .overlay(Capsule().strokeBorder(Color.primary.opacity(selection == bucket ? 0 : 0.08), lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selection == bucket ? .isSelected : [])
    }

    private func count(for bucket: LibraryView.LibraryBucket) -> Int {
        switch bucket {
        case .all: appCount
        case .installed, .signed: installedCount
        case .archived: archivedCount
        case .containers: containerCount
        case .imported: importedCount
        case .updates: updateCount
        }
    }

    private func symbol(for bucket: LibraryView.LibraryBucket) -> String {
        switch bucket {
        case .all: "square.stack"
        case .installed, .signed: "checkmark.seal"
        case .archived: "archivebox"
        case .containers: "shippingbox"
        case .imported: "square.and.arrow.down"
        case .updates: "arrow.down.circle"
        }
    }
}
