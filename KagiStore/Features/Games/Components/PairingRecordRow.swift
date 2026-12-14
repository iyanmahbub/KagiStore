// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import SwiftUI

struct PairingRecordRow: View {
    let fileURL: URL

    var body: some View {
        HStack {
            Text(fileURL.lastPathComponent)
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
            Spacer(minLength: 8)
            ShareLink(item: fileURL) {
                Label("Export", systemImage: "square.and.arrow.up")
            }
            .font(.caption)
        }
        .padding(.vertical, 4)
    }
}

struct ActiveJITSessionCard: View {
    let session: JITDebuggerClient.Session

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            LabeledContent("Bundle", value: session.bundleIdentifier)
            LabeledContent("debugserver", value: session.debugServerHost)
            Text(
                "Attached \(session.attachedAt.formatted(date: .omitted, time: .standard)). "
                    + "The session ends when the app is terminated."
            )
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}

struct PairingTunnelNotice: View {
    var body: some View {
        Text("Pairing records contain private device credentials. Share only with a trusted recipient.")
            .font(.footnote)
            .foregroundStyle(.secondary)
    }
}
