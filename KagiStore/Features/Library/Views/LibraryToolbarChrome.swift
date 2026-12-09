// Copyright (c) KagiStore. All rights reserved.

import SwiftUI
import UIKit

struct LibraryToolbarIconButton: View {
    let symbol: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .frame(width: 32, height: 32)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

struct LibraryToolbarCapsuleSurface: View {
    var body: some View {
        Group {
            if #available(iOS 26.0, *) {
                Capsule().fill(.clear).glassEffect(.regular, in: Capsule())
            } else {
                Capsule().fill(.regularMaterial)
            }
        }
    }
}

struct LibraryCategoryFilterBar: View {
    @Binding var selection: LibraryView.LibraryBucket

    var body: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(LibraryView.LibraryBucket.allCases) { bucket in
                        Button {
                            selection = bucket
                        } label: {
                            Text(bucket.rawValue)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .foregroundStyle(selection == bucket ? Color.accentColor : Color.primary)
                                .background(
                                    selection == bucket
                                        ? Color.accentColor.opacity(0.14)
                                        : Color(uiColor: .secondarySystemGroupedBackground),
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selection == bucket ? .isSelected : [])
                    }
                }
            }
            .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
            .listRowBackground(Color.clear)
        }
    }
}
