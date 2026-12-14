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
                Capsule().fill(.clear).crystalGlass(in: Capsule())
            } else {
                Capsule().fill(.regularMaterial)
            }
        }
    }
}
