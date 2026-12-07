// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreDomain
import LocalAuthentication
import Signing
import Storage
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// Compact pill displaying live Apple OCSP revocation status.
struct OCSPBadgePill: View {
    let status: RevocationStatus

    private var color: Color {
        switch status {
        case .valid: .green
        case .revoked: .red
        case .unknown: .secondary
        case .checkFailed: .orange
        }
    }

    var body: some View {
        Text(status.displayTitle)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }
}
