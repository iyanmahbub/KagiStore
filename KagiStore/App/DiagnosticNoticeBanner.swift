// Copyright (c) KagiStore. All rights reserved.

import Storage
import SwiftUI

/// Compact, dismissible presentation for the latest diagnostic failure.
struct DiagnosticNoticeBanner: View {
    let event: DiagnosticEvent?
    @Binding var dismissedEventID: UUID?
    let isActive: Bool
    let appLockEnabled: Bool
    let isAppUnlocked: Bool
    let reduceMotion: Bool
    let onViewDiagnosticLog: () -> Void

    var body: some View {
        if let event,
           event.id != dismissedEventID,
           isActive,
           !appLockEnabled || isAppUnlocked {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text("A diagnostic error was recorded.")
                    .font(.caption.weight(.medium))
                Spacer(minLength: 0)
                Button("View Diagnostic Log", action: onViewDiagnosticLog)
                    .font(.caption.weight(.semibold))
                Button {
                    dismissedEventID = event.id
                } label: {
                    Image(systemName: "xmark")
                }
                .accessibilityLabel("Dismiss diagnostic notice")
            }
            .padding(12)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .transition(reduceMotion ? .identity : .move(edge: .top).combined(with: .opacity))
        }
    }
}
