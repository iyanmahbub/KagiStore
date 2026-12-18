// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

/// A compact, accessible selection control shared by storefront categories and Signer filters.
struct StorefrontFilterChip: View {
    let title: String
    let isSelected: Bool
    var systemImage: String?
    let action: () -> Void

    @Environment(\.appReduceMotionEnabled) private var appReduceMotion
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    private var reduceMotion: Bool { appReduceMotion || systemReduceMotion }

    init(
        _ title: String,
        isSelected: Bool,
        systemImage: String? = nil,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.isSelected = isSelected
        self.systemImage = systemImage
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            chipLabel
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                .padding(.horizontal, 13)
                .padding(.vertical, 8)
                .background {
                    Capsule()
                        .fill(isSelected ? Color.accentColor.opacity(0.16) : Color.clear)
                }
                .overlay {
                    Capsule()
                        .strokeBorder(
                            isSelected ? Color.accentColor.opacity(0.48) : Color.primary.opacity(0.14),
                            lineWidth: 1
                        )
                }
                .contentShape(Capsule())
        }
        .buttonStyle(StorefrontPressStyle())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: isSelected)
    }

    @ViewBuilder
    private var chipLabel: some View {
        if let systemImage {
            Label(title, systemImage: systemImage)
        } else {
            Text(title)
        }
    }
}
