// Copyright (c) KagiStore. All rights reserved.

import KagiFoundation
import SwiftUI

/// Compact pill displaying live Apple OCSP revocation status.
struct OCSPBadgePill: View {
    let status: RevocationStatus

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var color: Color {
        switch status {
        case .valid: .green
        case .revoked: .red
        case .unknown: .secondary
        case .checkFailed: .orange
        }
    }

    var body: some View {
        if status == .valid && !reduceMotion {
            badge
                .phaseAnimator([false, true]) { content, isGlowing in
                    content.shadow(
                        color: color.opacity(isGlowing ? 0.22 : 0.06),
                        radius: isGlowing ? 7 : 2
                    )
                } animation: { _ in
                    .easeInOut(duration: 1.2)
                }
        } else {
            badge
        }
    }

    private var badge: some View {
        Text(status.displayTitle)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }
}
