// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

struct SettingsDashboardRow<Accessory: View>: View {
    let title: String
    let systemImage: String
    let tint: Color
    let accessory: Accessory

    init(
        _ title: String,
        systemImage: String,
        tint: Color,
        @ViewBuilder accessory: () -> Accessory
    ) {
        self.title = title
        self.systemImage = systemImage
        self.tint = tint
        self.accessory = accessory()
    }

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: systemImage)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 28, height: 28)
                .background(tint.opacity(0.16), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .accessibilityHidden(true)
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.primary)
                .lineLimit(2)
                .minimumScaleFactor(0.85)
            Spacer(minLength: 6)
            accessory
        }
        .frame(minHeight: 46)
        .contentShape(Rectangle())
    }
}

struct SettingsStatusBadge: View {
    let text: String
    var tint: Color = .red

    var body: some View {
        Text(text)
            .font(.caption2.weight(.bold).monospacedDigit())
            .foregroundStyle(.white)
            .frame(minWidth: 18, minHeight: 18)
            .padding(.horizontal, 4)
            .background(tint, in: Capsule())
            .accessibilityLabel(text == "1" ? "One update available" : text)
    }
}
