// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreMachO
import KagiStoreNetwork
import Storage
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Manages independent container workspaces, guest files, and profile-scoped Keychain services.
struct VirtualContainerListView: View {
    let container: AppContainer
    let searchText: String
    let onlyReady: Bool
    let initialArchiveURL: URL?
    let initialProfileID: UUID?
    let launchAfterInitialImport: Bool

    init(
        container: AppContainer,
        searchText: String = "",
        onlyReady: Bool = false,
        initialArchiveURL: URL? = nil,
        initialProfileID: UUID? = nil,
        launchAfterInitialImport: Bool = false
    ) {
        self.container = container
        self.searchText = searchText
        self.onlyReady = onlyReady
        self.initialArchiveURL = initialArchiveURL
        self.initialProfileID = initialProfileID
        self.launchAfterInitialImport = launchAfterInitialImport
    }

    @AppStorage("activeContainerProfileID") private var activeProfileStorageID = ""
    @State private var profiles: [VirtualContainerProfile] = []
    @State private var selectedProfileID: UUID?
    @State private var guests: [AppContainerRuntime.GuestApp] = []
    @State private var capacity = AppContainerRuntime.Capacity(
        freeAppleIDSideLoadLimit: AppContainerRuntime.freeAppleIDSideLoadLimit,
        activeGuestCount: 0
    )
    @State private var showingImporter = false
    @State private var showingCreateProfile = false
    @State private var showingRenameProfile = false
    @State private var newProfileName = ""
    @State private var renamedProfileName = ""
    @State private var pendingGuestRemoval: AppContainerRuntime.GuestApp?
    @State private var pendingProfileRemoval: VirtualContainerProfile?
    @State private var statusMessage: String?
    @State private var isWorking = false
    @State private var didAttemptInitialArchiveImport = false

    private var selectedProfile: VirtualContainerProfile? {
        profiles.first(where: { $0.id == selectedProfileID })
    }

    private var visibleGuests: [AppContainerRuntime.GuestApp] {
        guests.filter { guest in
            let matchesSearch = searchText.isEmpty
                || guest.name.localizedCaseInsensitiveContains(searchText)
                || guest.bundleIdentifier.localizedCaseInsensitiveContains(searchText)
            return matchesSearch && (!onlyReady || guest.isReady)
        }
    }

    var body: some View {
        List {
            profileSummary
            profileSettings
            guestSection
            GuestApplicationsSnapshotSection()
            importSection
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .navigationTitle("App Containers")
        .task {
            loadProfiles()
            guard !didAttemptInitialArchiveImport, let initialArchiveURL else { return }
            didAttemptInitialArchiveImport = true
            await importGuest(.success([initialArchiveURL]))
        }
        .onChange(of: selectedProfileID) { _, _ in
            guard let selectedProfile else { return }
            activeProfileStorageID = selectedProfile.id.uuidString
            reloadGuests()
        }
        .fileImporter(
            isPresented: $showingImporter,
            allowedContentTypes: [
                .archive,
                UTType(filenameExtension: "ipa") ?? .data,
                UTType(filenameExtension: "tipa") ?? .data
            ],
            allowsMultipleSelection: false
        ) { result in
            Task { await importGuest(result) }
        }
        .alert("Add container profile", isPresented: $showingCreateProfile) {
            TextField("Profile name", text: $newProfileName)
            Button("Cancel", role: .cancel) {}
            Button("Create", action: createProfile)
        } message: {
            Text("Each profile has its own guest index, files, launch preference, and Keychain service.")
        }
        .alert("Rename container profile", isPresented: $showingRenameProfile) {
            TextField("Profile name", text: $renamedProfileName)
            Button("Cancel", role: .cancel) {}
            Button("Save", action: renameSelectedProfile)
        } message: {
            Text("Choose a unique name with 1–32 characters.")
        }
        .confirmationDialog(
            "Remove \(pendingGuestRemoval?.name ?? "guest")?",
            isPresented: Binding(get: { pendingGuestRemoval != nil }, set: { if !$0 { pendingGuestRemoval = nil } }),
            titleVisibility: .visible
        ) {
            Button("Remove guest", role: .destructive) {
                if let pendingGuestRemoval { removeGuest(pendingGuestRemoval) }
            }
            Button("Cancel", role: .cancel) { pendingGuestRemoval = nil }
        }
        .confirmationDialog(
            "Remove \(pendingProfileRemoval?.name ?? "profile") and its guest files?",
            isPresented: Binding(
                get: { pendingProfileRemoval != nil },
                set: { if !$0 { pendingProfileRemoval = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Remove profile", role: .destructive) {
                if let pendingProfileRemoval { removeProfile(pendingProfileRemoval) }
            }
            Button("Cancel", role: .cancel) { pendingProfileRemoval = nil }
        }
        .alert("App Containers", isPresented: Binding(
            get: { statusMessage != nil },
            set: { if !$0 { statusMessage = nil } }
        )) {
            Button("OK", role: .cancel) { statusMessage = nil }
        } message: {
            Text(statusMessage ?? "")
        }
    }

}

private extension VirtualContainerListView {
    var profileSummary: some View {
        Section {
            HStack(spacing: 12) {
                Image(systemName: "shippingbox.and.arrow.backward.fill")
                    .font(.title2)
                    .foregroundStyle(.tint)
                    .frame(width: 42, height: 42)
                    .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 13))
                VStack(alignment: .leading, spacing: 3) {
                    Text(selectedProfile?.name ?? "Container profile")
                        .font(.headline)
                    Text(
                        "\(guests.count) guest\(guests.count == 1 ? "" : "s") · "
                            + "up to \(capacity.freeAppleIDSideLoadLimit) per profile"
                    )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Menu {
                    Button("Add profile", systemImage: "person.badge.plus") {
                        newProfileName = ""
                        showingCreateProfile = true
                    }
                    if let selectedProfile {
                        Button("Rename profile…", systemImage: "pencil") {
                            renamedProfileName = selectedProfile.name
                            showingRenameProfile = true
                        }
                        if !selectedProfile.isDefault {
                            Button("Remove profile…", systemImage: "trash", role: .destructive) {
                                pendingProfileRemoval = selectedProfile
                            }
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(width: 34, height: 34)
                        .contentShape(Circle())
                }
                .accessibilityLabel("Manage container profiles")
            }
            .padding(12)
            .crystalSurface(cornerRadius: 16, tint: AppTheme.accent)
            .listRowBackground(Color.clear)
        }
    }

    var profileSettings: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                Picker("Active profile", selection: $selectedProfileID) {
                    ForEach(profiles) { profile in
                        Text(profile.name).tag(Optional(profile.id))
                    }
                }
                .disabled(isWorking || profiles.isEmpty)

                if let selectedProfile {
                    Picker("Launch mode", selection: launchModeBinding(for: selectedProfile)) {
                        ForEach(VirtualContainerLaunchMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .disabled(isWorking)

                    LabeledContent("Keychain scope", value: String(selectedProfile.id.uuidString.prefix(8)))
                    Text("This profile uses a dedicated Keychain service and guest directory. "
                         + "The main app vault stays separate.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if selectedProfile.launchMode == .jitless {
                        Text("JIT-less omits the JIT request. Apps that require JIT may not run, and host support varies.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(14)
            .crystalSurface(cornerRadius: 16, tint: AppTheme.accent)
            .listRowBackground(Color.clear)
        } header: { Text("Profile Isolation") }
    }

    var guestSection: some View {
        Section {
            if visibleGuests.isEmpty, !searchText.isEmpty {
                ContentUnavailableView.search(text: searchText)
            } else if onlyReady, !guests.isEmpty, visibleGuests.isEmpty {
                ContentUnavailableView(
                    "No ready guests",
                    systemImage: "checkmark.seal",
                    description: Text("No guests in this profile are currently ready to launch.")
                )
            } else if guests.isEmpty {
                ContentUnavailableView(
                    "No apps in this profile",
                    systemImage: "shippingbox",
                    description: Text("Import an unencrypted .ipa to keep it in this isolated workspace.")
                )
            } else {
                ForEach(visibleGuests) { guest in
                    guestRow(guest)
                }
            }
        } header: { Text("Guests") }
    }

    var importSection: some View {
        Section {
            Button {
                showingImporter = true
            } label: {
                if isWorking {
                    Label("Importing app…", systemImage: "hourglass")
                } else {
                    Label("Import guest .ipa", systemImage: "plus")
                }
            }
            .disabled(isWorking || !capacity.canAcceptAnotherGuest || selectedProfile == nil)
            if !capacity.canAcceptAnotherGuest {
                Text("This profile is at capacity. Remove a guest or create another profile.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    func guestRow(_ guest: AppContainerRuntime.GuestApp) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(guest.name).font(.subheadline.weight(.medium))
                    Text(guest.bundleIdentifier)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                Spacer(minLength: 0)
                Image(systemName: guest.isReady ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(guest.isReady ? .green : .orange)
            }
            Text("Version \(guest.version)\(guest.minimumOSVersion.map { " · iOS \($0)+" } ?? "")")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Button {
                    launch(guest)
                } label: {
                    Label(selectedProfile?.launchMode == .jitless ? "Launch JIT-less" : "Launch with JIT",
                          systemImage: "play.fill")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!guest.isReady || isWorking)

                Button(role: .destructive) {
                    pendingGuestRemoval = guest
                } label: {
                    Label("Remove", systemImage: "trash")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isWorking)
            }
        }
        .padding(12)
        .crystalSurface(cornerRadius: 16, tint: AppTheme.accent)
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    func launchModeBinding(for profile: VirtualContainerProfile) -> Binding<VirtualContainerLaunchMode> {
        Binding(
            get: { selectedProfile?.launchMode ?? profile.launchMode },
            set: { updateLaunchMode($0, for: profile) }
        )
    }

}

private extension VirtualContainerListView {
    func loadProfiles() {
        do {
            profiles = try container.virtualContainerProfileStore.load()
            let storedID = initialProfileID ?? UUID(uuidString: activeProfileStorageID)
            let selected = profiles.first(where: { $0.id == storedID })
                ?? profiles.first(where: \.isDefault)
                ?? profiles.first
            selectedProfileID = selected?.id
            if let selected { activeProfileStorageID = selected.id.uuidString }
            reloadGuests()
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func reloadGuests() {
        guard let selectedProfile else {
            guests = []
            capacity = AppContainerRuntime.Capacity(
                freeAppleIDSideLoadLimit: AppContainerRuntime.freeAppleIDSideLoadLimit,
                activeGuestCount: 0
            )
            return
        }
        let sandbox = container.makeAppContainerRuntime(for: selectedProfile)
        guests = sandbox.guests()
        capacity = sandbox.capacity()
    }

    func createProfile() {
        do {
            let profile = try container.virtualContainerProfileStore.createProfile(name: newProfileName)
            profiles = try container.virtualContainerProfileStore.load()
            selectedProfileID = profile.id
            statusMessage = "Created the \(profile.name) profile with a separate guest directory and Keychain service."
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func updateLaunchMode(_ mode: VirtualContainerLaunchMode, for profile: VirtualContainerProfile) {
        do {
            profiles = try container.virtualContainerProfileStore.setLaunchMode(mode, for: profile.id)
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func renameSelectedProfile() {
        guard let selectedProfile else { return }
        do {
            profiles = try container.virtualContainerProfileStore.renameProfile(
                id: selectedProfile.id,
                to: renamedProfileName
            )
            statusMessage = "Renamed the container profile to \(selectedProfile.name)."
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func removeProfile(_ profile: VirtualContainerProfile) {
        guard !profile.isDefault else { return }
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                try await container.keychainVault(for: profile).deleteAll()
                profiles = try container.virtualContainerProfileStore.removeProfile(id: profile.id)
                pendingProfileRemoval = nil
                if selectedProfileID == profile.id {
                    selectedProfileID = profiles.first(where: \.isDefault)?.id ?? profiles.first?.id
                }
                reloadGuests()
                statusMessage = "Removed the \(profile.name) profile, its guest files, and its "
                    + "profile-scoped Keychain entries."
            } catch {
                statusMessage = error.localizedDescription
            }
        }
    }

    func importGuest(_ result: Result<[URL], any Error>) async {
        guard case .success(let urls) = result, let url = urls.first else {
            if case .failure(let error) = result { statusMessage = error.localizedDescription }
            return
        }
        guard let selectedProfile else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            let sandbox = container.makeAppContainerRuntime(for: selectedProfile)
            let guest = try await Task.detached(priority: .userInitiated) {
                let staged = try SecurityScopedFileCopier.copy(
                    from: url,
                    to: try SecurityScopedFileCopier.applicationSupportDirectory()
                )
                defer { try? FileManager.default.removeItem(at: staged) }
                return try sandbox.install(archiveURL: staged)
            }.value
            reloadGuests()
            statusMessage = "Installed \(guest.name) into the \(selectedProfile.name) profile."
            if launchAfterInitialImport { launch(guest, requiresJIT: true) }
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func removeGuest(_ guest: AppContainerRuntime.GuestApp) {
        guard let selectedProfile else { return }
        do {
            try container.makeAppContainerRuntime(for: selectedProfile).removeGuest(id: guest.id)
            pendingGuestRemoval = nil
            reloadGuests()
            statusMessage = "Removed \(guest.name) from the \(selectedProfile.name) profile."
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func launch(_ guest: AppContainerRuntime.GuestApp, requiresJIT: Bool? = nil) {
        guard let selectedProfile else { return }
        let runtime = container.makeAppContainerRuntime(for: selectedProfile)
        let descriptor = runtime.launchDescriptor(for: guest)
        guard let url = try? AppContainerBridge.launchURL(
            for: descriptor,
            requiresJIT: requiresJIT ?? selectedProfile.launchMode.requiresJIT
        ) else {
            statusMessage = descriptor.isReady
                ? "An app-container host is not installed or did not accept this bundle identifier."
                : "The guest executable is missing. Re-import the .ipa."
            return
        }
        UIApplication.shared.open(url)
    }
}
