// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreMachO
import KagiStoreNetwork
import Signing
import Storage
import SwiftData
import SwiftUI
import UIKit

/// Pinned Library apps and sandbox guests with profile, launch, and renewal shortcuts.
struct HomePinnedAppsSection: View {
    let container: AppContainer
    let apps: [StoredLibraryApp]

    @AppStorage("homePinnedAppIdentifiers") private var pinnedStorage = ""
    @AppStorage("activeContainerProfileID") private var activeProfileID = ""
    @State private var profiles: [VirtualContainerProfile] = []
    @State private var guests: [PinnedGuest] = []
    @State private var jitApp: StoredLibraryApp?
    @State private var renewalApp: StoredLibraryApp?
    @State private var statusMessage: String?

    private var pinnedIDs: Set<String> {
        Set(pinnedStorage.split(separator: ";").map(String.init))
    }

    private var pinnedLibraryApps: [StoredLibraryApp] {
        apps.filter { pinnedIDs.contains(libraryPinID($0)) }
    }

    private var pinnedGuests: [PinnedGuest] {
        guests.filter { pinnedIDs.contains($0.pinID) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SectionHeader(title: "Pinned Apps", systemImage: "pin.fill")
                Spacer()
                Menu {
                    if apps.isEmpty {
                        Text("Import an app to pin it here")
                    } else {
                        ForEach(apps) { app in
                            Button {
                                togglePin(libraryPinID(app))
                            } label: {
                                Label(
                                    app.name,
                                    systemImage: pinnedIDs.contains(libraryPinID(app)) ? "pin.slash" : "pin"
                                )
                            }
                        }
                    }
                    if !guests.isEmpty {
                        Menu("Sandbox Apps") {
                            ForEach(guests) { item in
                                Button {
                                    togglePin(item.pinID)
                                } label: {
                                    Label(
                                        "\(item.guest.name) · \(item.profile.name)",
                                        systemImage: pinnedIDs.contains(item.pinID) ? "pin.slash" : "pin"
                                    )
                                }
                            }
                        }
                    }
                } label: {
                    Label("Pin", systemImage: "plus")
                        .font(.caption.weight(.semibold))
                }
                .accessibilityLabel("Choose apps to pin")
            }

            if pinnedLibraryApps.isEmpty && pinnedGuests.isEmpty {
                EmptyStateRow(
                    title: "No pinned apps",
                    message: "Use the Pin menu to keep signed and sandboxed apps close at hand."
                )
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(pinnedLibraryApps) { app in
                            Button { jitApp = app } label: {
                                Label(app.name, systemImage: "bolt.fill")
                                    .font(.caption.weight(.semibold))
                                    .lineLimit(1)
                                    .padding(.horizontal, 12).padding(.vertical, 8)
                                    .background(AppTheme.accent.opacity(0.12), in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Launch \\(app.name) with JIT")
                        }
                        ForEach(pinnedGuests) { item in
                            Button { launch(item, requiresJIT: true) } label: {
                                Label(item.guest.name, systemImage: "bolt.fill")
                                    .font(.caption.weight(.semibold))
                                    .lineLimit(1)
                                    .padding(.horizontal, 12).padding(.vertical, 8)
                                    .background(AppTheme.accent.opacity(0.12), in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Launch \\(item.guest.name) with JIT")
                        }
                    }
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(pinnedLibraryApps) { app in libraryCard(app) }
                        ForEach(pinnedGuests) { item in guestCard(item) }
                    }
                    .padding(.vertical, 2)
                }
            }
            if let statusMessage {
                Text(statusMessage).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal)
        .task { reloadGuests() }
        .sheet(item: $jitApp) { app in
            NavigationStack {
                VirtualContainerListView(
                    container: container,
                    initialArchiveURL: app.resolvedOriginalArchiveURL ?? app.resolvedArchiveURL,
                    initialProfileID: UUID(uuidString: activeProfileID),
                    launchAfterInitialImport: true
                )
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { jitApp = nil }
                    }
                }
            }
        }
        .sheet(item: $renewalApp) { app in
            ProfileRenewalSheet(app: app, container: container)
        }
    }

    private func libraryCard(_ app: StoredLibraryApp) -> some View {
        NavigationLink {
            AppDetailView(
                listing: GroupedAppListing(
                    bundleIdentifier: app.bundleIdentifier,
                    apps: [AppPackage(
                        id: app.id,
                        name: app.name,
                        bundleIdentifier: app.bundleIdentifier,
                        version: app.version,
                        downloadURL: app.resolvedArchiveURL,
                        sourceID: app.sourceID
                    )]
                ),
                container: container,
                manager: container.downloads
            )
        } label: {
            pinnedCard(name: app.name, detail: app.version, symbol: "app.fill")
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Launch with JIT", systemImage: "bolt.fill") { jitApp = app }
                .disabled(app.resolvedOriginalArchiveURL == nil && app.resolvedArchiveURL == nil)
            profileMenu
            Button("Fast Renew Profile", systemImage: "arrow.clockwise") { renewalApp = app }
            Button("Unpin", systemImage: "pin.slash", role: .destructive) {
                togglePin(libraryPinID(app))
            }
        }
    }

    private func guestCard(_ item: PinnedGuest) -> some View {
        Button {
            launch(item, requiresJIT: item.profile.launchMode.requiresJIT)
        } label: {
            pinnedCard(name: item.guest.name, detail: item.profile.name, symbol: "shippingbox.fill")
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Launch with JIT", systemImage: "bolt.fill") {
                launch(item, requiresJIT: true)
            }
            profileMenu
            Button("Fast Renew Profile", systemImage: "arrow.clockwise") {
                Task { await renewEligibleApps() }
            }
            Button("Unpin", systemImage: "pin.slash", role: .destructive) {
                togglePin(item.pinID)
            }
        }
    }

    private var profileMenu: some View {
        Menu("Switch Sandbox Profile") {
            ForEach(profiles) { profile in
                Button {
                    activeProfileID = profile.id.uuidString
                    reloadGuests()
                } label: {
                    if activeProfileID == profile.id.uuidString {
                        Label(profile.name, systemImage: "checkmark")
                    } else {
                        Text(profile.name)
                    }
                }
            }
        }
    }

    private func pinnedCard(name: String, detail: String, symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(AppTheme.accent)
            Text(name)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
            Text(detail)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(width: 132, height: 94, alignment: .leading)
        .padding(10)
        .crystalSurface(cornerRadius: 16, tint: AppTheme.accent)
    }

    @MainActor
    private func reloadGuests() {
        do {
            profiles = try container.virtualContainerProfileStore.load()
            let activeID = UUID(uuidString: activeProfileID)
                ?? profiles.first(where: \.isDefault)?.id
                ?? profiles.first?.id
            if let activeID { activeProfileID = activeID.uuidString }
            guests = profiles.flatMap { profile in
                container.makeAppContainerRuntime(for: profile).guests().map {
                    PinnedGuest(guest: $0, profile: profile)
                }
            }
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    @MainActor
    private func launch(_ item: PinnedGuest, requiresJIT: Bool) {
        let runtime = container.makeAppContainerRuntime(for: item.profile)
        let descriptor = runtime.launchDescriptor(for: item.guest)
        guard let url = try? AppContainerBridge.launchURL(for: descriptor, requiresJIT: requiresJIT) else {
            statusMessage = "The app-container host is unavailable or the guest needs to be imported again."
            return
        }
        UIApplication.shared.open(url)
    }

    @MainActor
    private func renewEligibleApps() async {
        do {
            _ = try await container.performAutomaticRefresh()
            statusMessage = "Eligible signed apps were checked for renewal."
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func togglePin(_ identifier: String) {
        var identifiers = pinnedIDs
        if !identifiers.insert(identifier).inserted { identifiers.remove(identifier) }
        pinnedStorage = identifiers.sorted().joined(separator: ";")
    }

    private func libraryPinID(_ app: StoredLibraryApp) -> String {
        "library|\(app.id.uuidString)"
    }
}

private struct PinnedGuest: Identifiable, Sendable {
    let guest: AppContainerRuntime.GuestApp
    let profile: VirtualContainerProfile

    var id: String { pinID }
    var pinID: String { "sandbox|\(profile.id.uuidString)|\(guest.id.uuidString)" }
}
