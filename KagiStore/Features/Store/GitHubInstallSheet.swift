//
//  GitHubInstallSheet.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// Install a package straight from a repository link without adding the
/// repository as a Store source.
///
/// The list comes from the repository's releases; picking one feeds the
/// same install pipeline the detail sheet uses, package options included.
struct GitHubInstallSheet: View {
    @EnvironmentObject private var downloadStore: DownloadStore
    @EnvironmentObject private var packageOptionsStore: PackageOptionsStore
    @EnvironmentObject private var signingStore: SigningStore
    @Environment(\.dismiss) private var dismiss

    @State private var linkText = ""
    @State private var repository: GitHubRepository?
    @State private var versions: [AppVersion] = []
    @State private var selectedVersion: AppVersion?
    @State private var isLoading = false
    @State private var errorMessage: String?

    private var selectedDeviceLink: AppDownloadLink? {
        guard let link = selectedVersion?.preferredLink, link.platform == .device else { return nil }
        return link
    }

    /// Fills the repository field from an explicitly pasted link. A package URL
    /// is accepted too: the sheet's whole job is installing from a URL, so it
    /// goes straight into the same release lookup.
    private func pasteLink(_ link: ClipboardLink) {
        errorMessage = nil
        linkText = link.url.absoluteString
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Repository") {
                    TextField("https://github.com/owner/name", text: $linkText)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    ClipboardPasteButton(
                        onPaste: pasteLink,
                        accessibilityIdentifier: "install.url.paste"
                    ) { message in
                        errorMessage = message
                    }
                    Button(isLoading ? "Loading…" : "Load releases") {
                        Task { await load() }
                    }
                    .disabled(
                        linkText.trimmingCharacters(in: .whitespaces).isEmpty
                            || isLoading)
                }

                if let repository {
                    Section {
                        Text(repository.slug)
                            .font(.subheadline.weight(.medium))
                    } header: {
                        Text("Releases")
                    } footer: {
                        Text("The selected release is downloaded, signed, and exported to Files. It is not installed on a device.")
                    }

                    if versions.isEmpty && !isLoading {
                        Text("No releases with packages found.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }

                    ForEach(versions, id: \.self) { version in
                        Button {
                            selectedVersion = version
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(version.versionString)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    if let date = version.date {
                                        Text(Theme.shortDate(date))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                if version == selectedVersion {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(Theme.accent)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }

                    if selectedVersion != nil {
                        Button {
                            startInstall()
                        } label: {
                            Label("Sign & Export IPA", systemImage: "square.and.arrow.down")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Theme.accent)
                        .disabled(
                            !signingStore.hasUsableIdentity
                                || !signingStore.hasEligibleProfileForSigning()
                                || selectedDeviceLink == nil)
                        if selectedDeviceLink == nil {
                            Text("This release has no device IPA. Simulator and tweak packages are not installable here.")
                                .font(.footnote)
                                .foregroundStyle(Theme.warning)
                        }
                        if !signingStore.hasUsableIdentity {
                            Text("Import a usable signing identity in Profile → Certificates before exporting a signed package.")
                                .font(.footnote)
                                .foregroundStyle(Theme.warning)
                        } else if !signingStore.hasEligibleProfileForSigning() {
                            Text("Import a valid provisioning profile authorized for this signing identity in Profile → Certificates.")
                                .font(.footnote)
                                .foregroundStyle(Theme.warning)
                        }
                    }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(Theme.danger)
                    }
                }
            }
            .navigationTitle("Sign from GitHub")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        selectedVersion = nil
        versions = []
        repository = nil
        defer { isLoading = false }

        let trimmed = linkText.trimmingCharacters(in: .whitespaces)
        guard let repo = try? GitHubRepository(trimmed) else {
            errorMessage = "Enter a GitHub repository link or owner/name."
            return
        }
        do {
            let feed = try await ReleaseFeedResolver()
                .versions(from: repo.releasesAPIURL, track: .all)
            repository = repo
            versions = feed
            selectedVersion = feed.first
            if feed.isEmpty {
                errorMessage = "This repository has no releases with packages."
            }
        } catch {
            errorMessage = "Could not read releases: \(error.localizedDescription)"
        }
    }

    private func startInstall() {
        guard selectedVersion != nil,
            let link = selectedDeviceLink,
            signingStore.hasUsableIdentity,
            signingStore.hasEligibleProfileForSigning()
        else { return }
        let custom = packageOptionsStore
        let request = InstallRequest(
            source: .remote(link.url),
            channel: .export,
            entitlementOverrides: custom.installEntitlementOverrides,
            workspaceDirectory: AppEnvironment.workspaceDirectory,
            deviceUDID: InstallTargetResolver.storedDeviceUDID(),
            edits: custom.installEdits,
            injections: [],
            injectionOptions: custom.injectionOptions,
            appGroups: custom.installAppGroups,
            expectedChecksum: link.checksum,
            expectedSize: link.size)
        Task {
            await downloadStore.startInstall(request, title: repository?.name ?? "Package")
            dismiss()
        }
    }
}
