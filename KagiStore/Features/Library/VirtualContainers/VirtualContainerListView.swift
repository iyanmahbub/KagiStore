// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreDomain
import MachO
import Network
import Storage
import SwiftUI

/// Manages guests installed inside KagiStore's sandbox via ``VirtualSandboxLoader``.
///
/// Free Apple ID profiles only allow three device-side app slots. Guest bundles hosted
/// here share KagiStore's slot instead, so a fourth game or emulator can still launch.
struct VirtualContainerListView: View {
    let container: AppContainer

    @State private var guests: [VirtualSandboxLoader.GuestApp] = []
    @State private var capacity = VirtualSandboxLoader.Capacity(
        freeAppleIDSideLoadLimit: VirtualSandboxLoader.freeAppleIDSideLoadLimit,
        activeGuestCount: 0
    )
    @State private var showingImporter = false
    @State private var statusMessage: String?
    @State private var isWorking = false
    @State private var pendingRemoval: VirtualSandboxLoader.GuestApp?

    private var sandbox: VirtualSandboxLoader {
        VirtualSandboxLoader(rootDirectory: container.virtualSandboxDirectory)
    }

    var body: some View {
        List {
            Section {
                HStack(spacing: 12) {
                    Image(systemName: "shippingbox.and.arrow.backward.fill")
                        .font(.title2)
                        .foregroundStyle(.tint)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(guests.count) guest\(guests.count == 1 ? "" : "s") in sandbox")
                            .font(.subheadline.weight(.semibold))
                        Text("Hosts up to \(capacity.freeAppleIDSideLoadLimit) guests alongside KagiStore instead of using device app slots.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
            }

            Section("Guests") {
                if guests.isEmpty {
                    ContentUnavailableView(
                        "No sandbox guests",
                        systemImage: "shippingbox",
                        description: Text("Import an unencrypted .ipa to host it inside KagiStore.")
                    )
                } else {
                    ForEach(guests) { guest in
                        guestRow(guest)
                    }
                }
            }

            Section {
                Button {
                    showingImporter = true
                } label: {
                    Label("Import guest .ipa", systemImage: "plus")
                }
                .disabled(isWorking || !capacity.canAcceptAnotherGuest)
                if !capacity.canAcceptAnotherGuest {
                    Text("The sandbox is at capacity. Remove a guest before importing another.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Virtual Containers")
        .task { reload() }
        .fileImporter(
            isPresented: $showingImporter,
            allowedContentTypes: [.archive, UTType(filenameExtension: "ipa") ?? .data],
            allowsMultipleSelection: false
        ) { result in
            Task { await importGuest(result) }
        }
        .confirmationDialog(
            "Remove \(pendingRemoval?.name ?? "guest")?",
            isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }),
            titleVisibility: .visible
        ) {
            Button("Remove guest", role: .destructive) {
                if let pendingRemoval {
                    remove(pendingRemoval)
                }
            }
            Button("Cancel", role: .cancel) { pendingRemoval = nil }
        }
        .alert("Virtual Containers", isPresented: Binding(
            get: { statusMessage != nil },
            set: { if !$0 { statusMessage = nil } }
        )) {
            Button("OK", role: .cancel) { statusMessage = nil }
        } message: {
            Text(statusMessage ?? "")
        }
    }

    private func guestRow(_ guest: VirtualSandboxLoader.GuestApp) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(guest.name).font(.subheadline.weight(.medium))
                    Text(guest.bundleIdentifier)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if guest.isReady {
                    Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
                } else {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
            }
            Text("Version \(guest.version)\(guest.minimumOSVersion.map { " · iOS \($0)+" } ?? "")")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Button {
                    launch(guest)
                } label: {
                    Label("Launch in App Container", systemImage: "play.fill")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!guest.isReady)

                Button(role: .destructive) {
                    pendingRemoval = guest
                } label: {
                    Label("Remove", systemImage: "trash")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.vertical, 2)
    }

    private func reload() {
        let sandbox = self.sandbox
        guests = sandbox.guests()
        capacity = sandbox.capacity()
    }

    private func importGuest(_ result: Result<[URL], any Error>) async {
        guard case .success(let urls) = result, let url = urls.first else {
            if case .failure(let error) = result { statusMessage = error.localizedDescription }
            return
        }
        isWorking = true
        defer { isWorking = false }
        let didStartAccess = url.startAccessingSecurityScopedResource()
        defer { if didStartAccess { url.stopAccessingSecurityScopedResource() } }
        do {
            let sandbox = self.sandbox
            let guest = try sandbox.install(archiveURL: url)
            reload()
            statusMessage = "Installed \(guest.name) into the virtual sandbox."
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func remove(_ guest: VirtualSandboxLoader.GuestApp) {
        do {
            try sandbox.removeGuest(id: guest.id)
            pendingRemoval = nil
            reload()
            statusMessage = "Removed \(guest.name)."
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func launch(_ guest: VirtualSandboxLoader.GuestApp) {
        let descriptor = sandbox.launchDescriptor(for: guest)
        guard descriptor.isReady else {
            statusMessage = "The guest executable is missing. Re-import the .ipa."
            return
        }
        guard let url = try? AppContainerBridge.jitLaunchURL(bundleIdentifier: descriptor.bundleIdentifier) else {
            statusMessage = "An app container host is not installed or does not accept this bundle identifier."
            return
        }
        UIApplication.shared.open(url)
    }
}
