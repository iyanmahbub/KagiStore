// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

struct HomeUpdateBanner: View {
    let count: Int

    var body: some View {
        HStack(spacing: 11) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.accent)
                .frame(width: 34, height: 34)
                .background(AppTheme.accent.opacity(0.12), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Group {
                    if count == 1 {
                        Text("1 update available")
                    } else {
                        Text("\(count) updates available")
                    }
                }
                .font(.subheadline.weight(.semibold))
                .lineLimit(2)
                .minimumScaleFactor(0.85)
                Text("Review release notes and download policy.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .crystalSurface(cornerRadius: 15, tint: AppTheme.accent)
        .padding(.horizontal)
        .accessibilityElement(children: .combine)
    }
}

struct HomeStatusBanner: View {
    let title: String
    let detail: String
    let symbol: String
    let tint: Color

    var body: some View {
        HStack(spacing: 11) {
            Image(systemName: symbol)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(tint)
                .frame(width: 34, height: 34)
                .background(tint.opacity(0.12), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .crystalSurface(cornerRadius: 15, tint: tint)
        .padding(.horizontal)
        .accessibilityElement(children: .combine)
    }
}
