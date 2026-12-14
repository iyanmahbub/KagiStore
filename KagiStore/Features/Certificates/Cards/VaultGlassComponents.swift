// Copyright (c) KagiStore. All rights reserved.

import Storage
import SwiftUI

struct FlowPills: View {
    let items: [String]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(items.prefix(12), id: \.self) { item in
                    Text(item)
                        .font(.caption2)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(.white.opacity(0.08), in: Capsule())
                }
            }
            .padding(.trailing, 16)
        }
    }
}

struct AppIconStack: View {
    let apps: [StoredLibraryApp]

    var body: some View {
        HStack(spacing: -8) {
            ForEach(Array(apps.prefix(3).enumerated()), id: \.offset) { item in
                Image(systemName: "app.fill")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 26, height: 26)
                    .background([Color.blue, .purple, .orange][item.offset], in: Circle())
                    .overlay(Circle().strokeBorder(Color.black.opacity(0.65), lineWidth: 2))
            }
        }
    }
}

extension View {
    @ViewBuilder
    func vaultGlassSurface(cornerRadius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(iOS 26.0, *) {
            background(.ultraThinMaterial, in: shape)
                .crystalGlass(in: shape)
                .overlay { shape.strokeBorder(.white.opacity(0.12), lineWidth: 1) }
        } else {
            background(.ultraThinMaterial, in: shape)
                .overlay { shape.strokeBorder(.white.opacity(0.12), lineWidth: 1) }
        }
    }
}
