// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

struct SettingsGroupRow: View {
    let group: SettingsGroup
    var breadcrumb: String?

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: group.symbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(LinearGradient(
                            colors: group.iconColors,
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ))
                }
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(group.title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.9)
                Text(breadcrumb ?? group.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 4)
        }
        .padding(.vertical, 5)
        .contentShape(Rectangle())
    }
}
