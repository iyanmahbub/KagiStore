// Copyright (c) KagiStore. All rights reserved.

import KagiStoreMachO
import SwiftUI

struct LibraryContainerGuest: Identifiable, Sendable {
    let profile: VirtualContainerProfile
    let guest: AppContainerRuntime.GuestApp

    var id: String { "\(profile.id.uuidString)-\(guest.id.uuidString)" }
}

struct LiveContainerGuestRow: View {
    let entry: LibraryContainerGuest
    let container: AppContainer

    private var guest: AppContainerRuntime.GuestApp { entry.guest }

    var body: some View {
        NavigationLink {
            VirtualContainerListView(container: container, initialProfileID: entry.profile.id)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: guest.isReady ? "shippingbox.fill" : "shippingbox")
                    .foregroundStyle(guest.isReady ? .green : .orange)
                VStack(alignment: .leading, spacing: 3) {
                    Text(guest.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text("\(guest.bundleIdentifier) · \(guest.version) · \(entry.profile.name)")
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Text(guest.isReady ? "Ready" : "Needs Repair")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(guest.isReady ? .green : .orange)
            }
            .padding(.vertical, 3)
        }
        .accessibilityHint("Opens the container manager for this guest app.")
    }
}
