// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreMachO
import Signing
import Storage
import SwiftData
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ExpiryStatusPill: View {
    let expirationDate: Date

    private var days: Int {
        Calendar.current.dateComponents([.day], from: .now, to: expirationDate).day ?? 0
    }

    private var color: Color {
        if expirationDate <= .now { return .red }
        if days <= 3 { return .orange }
        return .green
    }

    var body: some View {
        Text(expirationDate <= .now ? "Expired" : "Expires in \(max(1, days))d")
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }
}
