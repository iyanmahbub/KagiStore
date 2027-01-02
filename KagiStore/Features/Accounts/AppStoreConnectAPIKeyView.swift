//
//  AppStoreConnectAPIKeyView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import UniformTypeIdentifiers
import KagiStoreKit

/// Configures the user's own App Store Connect Team API key. The private key
/// is accepted from Apple's one-time .p8 download and persisted only in the
/// device Keychain after a real, authorized API request succeeds.
struct AppStoreConnectAPIKeyView: View {
    let vault: CredentialVault
    @EnvironmentObject private var signingStore: SigningStore

    @State private var issuerID = ""
    @State private var keyID = ""
    @State private var privateKeyPEM = ""
    @State private var hasSavedKey = false
    @State private var savedIssuerID: String?
    @State private var savedKeyID: String?
    @State private var isImporting = false
    @State private var isChecking = false
    @State private var bundleIdentifier = ""
    @State private var bundleDisplayName = ""
    @State private var registeredBundleResourceID: String?
    @State private var registeredBundleIdentifier: String?
    @State private var remoteBundleIDs: [AppStoreConnectBundleID] = []
    @State private var isRegisteringBundleID = false
    @State private var isEnablingAppGroups = false
    @State private var appGroupsEnabled = false
    @State private var identifierStatus: String?
    @State private var distributionStatus: String?
    @State private var remoteCertificates: [AppStoreConnectCertificate] = []
    @State private var remoteDevices: [AppStoreConnectDevice] = []
    @State private var remoteProfiles: [AppStoreConnectProfile] = []
    @State private var selectedProfileType: AppStoreConnectProfileType = .iOSDevelopment
    @State private var selectedProfileCertificateIDs: Set<String> = []
    @State private var selectedProfileDeviceIDs: Set<String> = []
    @State private var profileName = ""
    @State private var isLoadingProfileResources = false
    @State private var isCreatingProfile = false
    @State private var profileStatus: String?
    @State private var pendingRemoteProfileDeletion: AppStoreConnectProfile?
    @State private var importingRemoteProfileIDs: Set<String> = []
    @State private var pendingRemoteCertificateRevocation: AppStoreConnectCertificate?
    @State private var status: String?
    @State private var showingRemoveConfirmation = false
    @State private var showingDiscardDistributionRequest = false

    var body: some View {
        Form {
            Section {
                TextField("Issuer ID", text: $issuerID)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("Key ID", text: $keyID)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                Button("Choose App Store Connect .p8 key") { isImporting = true }
                if !privateKeyPEM.isEmpty {
                    Label("A new .p8 key is loaded in memory", systemImage: "key.fill")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else if hasSavedKey {
                    Label("A key is stored in this device's Keychain", systemImage: "checkmark.shield.fill")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Team API key")
            } footer: {
                Text(
                    "Create a Team API key in App Store Connect → Users and Access → Integrations with Certificates, Identifiers & Profiles access. The .p8 file is private and will be stored in this device's Keychain only after verification. It is separate from Apple ID sign-in."
                )
            }

            Section {
                Button {
                    Task { await verifyAndSave() }
                } label: {
                    if isChecking {
                        ProgressView("Verifying…")
                    } else {
                        Text(hasSavedKey && privateKeyPEM.isEmpty ? "Verify saved API key" : "Verify and save key")
                    }
                }
                .disabled(
                    isChecking || issuerID.isEmpty || keyID.isEmpty
                        || (!hasSavedKey && privateKeyPEM.isEmpty))

                if let status {
                    Text(status)
                        .font(.footnote)
                        .foregroundStyle(status.hasPrefix("Connected") ? Theme.success : Theme.warning)
                }
                if hasSavedKey {
                    Button("Remove saved API key", role: .destructive) {
                        showingRemoveConfirmation = true
                    }
                }
            } header: {
                Text("Connection")
            } footer: {
                Text(
                    "Verification performs GET /v1/devices?limit=1 over HTTPS using a short-lived ES256 JWT. Apple ID GrandSlam credentials are not used."
                )
            }

            Section {
                TextField("Bundle identifier (com.example.app)", text: $bundleIdentifier)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                TextField("App ID display name", text: $bundleDisplayName)
                Button {
                    Task { await registerBundleID() }
                } label: {
                    if isRegisteringBundleID { ProgressView("Registering App ID…") } else { Text("Register or find App ID") }
                }
                .disabled(!canUseSavedAPIKey || isRegisteringBundleID || bundleIdentifier.isEmpty || bundleDisplayName.isEmpty)

                if !remoteBundleIDs.isEmpty {
                    Picker("Registered App ID", selection: $registeredBundleResourceID) {
                        Text("Choose an App ID").tag(String?.none)
                        ForEach(remoteBundleIDs) { bundle in
                            Text(bundle.identifier).tag(Optional(bundle.resourceID))
                        }
                    }
                    .onChange(of: registeredBundleResourceID) { _, resourceID in
                        registeredBundleIdentifier =
                            remoteBundleIDs.first {
                                $0.resourceID == resourceID
                            }?.identifier
                    }
                }
                if let registeredBundleResourceID {
                    Label("App ID resource: \(registeredBundleResourceID)", systemImage: "checkmark.seal")
                        .font(.footnote)
                        .textSelection(.enabled)
                    Button {
                        Task { await enableAppGroups() }
                    } label: {
                        if isEnablingAppGroups {
                            ProgressView("Enabling…")
                        } else {
                            Text(appGroupsEnabled ? "App Groups capability enabled" : "Enable App Groups capability")
                        }
                    }
                    .disabled(!canUseSavedAPIKey || isEnablingAppGroups || appGroupsEnabled)
                }
                if let identifierStatus {
                    Text(identifierStatus)
                        .font(.footnote)
                        .foregroundStyle(identifierStatus.hasPrefix("Ready") ? Theme.success : Theme.warning)
                }
            } header: {
                Text("App ID and capability")
            } footer: {
                Text(
                    "App ID registration and enabling the App Groups capability use Apple's documented API. Individual App Group identifiers and assignments are managed separately through the native Developer Portal session in Certificates. Enabling the capability alone does not authorize an entitlement."
                )
            }
            Section {
                Button {
                    Task { await loadProfileResources() }
                } label: {
                    if isLoadingProfileResources {
                        ProgressView("Loading Apple resources…")
                    } else {
                        Text("Load certificates, devices and profiles")
                    }
                }
                .disabled(!canUseSavedAPIKey || isLoadingProfileResources || isCreatingProfile)

                Picker("Profile type", selection: $selectedProfileType) {
                    ForEach(AppStoreConnectProfileType.allCases, id: \.self) { type in
                        Text(
                            type.rawValue.replacingOccurrences(of: "IOS_", with: "")
                                .replacingOccurrences(of: "_", with: " ").capitalized
                        )
                        .tag(type)
                    }
                }
                .disabled(isCreatingProfile)
                .onChange(of: selectedProfileType) { _, _ in
                    selectedProfileCertificateIDs.removeAll()
                    selectedProfileDeviceIDs.removeAll()
                    if canUseSavedAPIKey {
                        Task { await loadProfileResources() }
                    }
                }

                TextField("Profile name", text: $profileName)
                    .disabled(isCreatingProfile)

                if !remoteCertificates.isEmpty {
                    Section("Apple certificate inventory") {
                        ForEach(remoteCertificates) { certificate in
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(certificate.displayName)
                                        .font(.subheadline)
                                    Text("\(certificate.certificateType.rawValue) · \(certificate.serialNumber ?? certificate.resourceID)")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                    if let expiry = certificate.expirationDate {
                                        Text("Expires \(Theme.shortDate(expiry))")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                Button(role: .destructive) {
                                    pendingRemoteCertificateRevocation = certificate
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Revoke certificate \(certificate.displayName)")
                            }
                        }
                    }
                    Section("Certificates") {
                        ForEach(
                            remoteCertificates.filter { certificate in
                                selectedProfileType == .iOSDevelopment
                                    ? [.development, .iOSDevelopment].contains(certificate.certificateType)
                                    : [.distribution, .iOSDistribution].contains(certificate.certificateType)
                            }
                        ) { certificate in
                            Toggle(
                                isOn: Binding(
                                    get: { selectedProfileCertificateIDs.contains(certificate.resourceID) },
                                    set: { selected in
                                        if selected {
                                            selectedProfileCertificateIDs.insert(certificate.resourceID)
                                        } else {
                                            selectedProfileCertificateIDs.remove(certificate.resourceID)
                                        }
                                    }
                                )
                            ) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(certificate.displayName)
                                    Text(certificate.serialNumber ?? certificate.resourceID)
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }

                if selectedProfileType.requiresDevices {
                    if remoteDevices.isEmpty {
                        Text("Load the team's registered devices before creating a Development or Ad Hoc profile.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Section("Devices included in this profile") {
                            ForEach(remoteDevices) { device in
                                Toggle(
                                    isOn: Binding(
                                        get: { selectedProfileDeviceIDs.contains(device.id) },
                                        set: { selected in
                                            if selected {
                                                selectedProfileDeviceIDs.insert(device.id)
                                            } else {
                                                selectedProfileDeviceIDs.remove(device.id)
                                            }
                                        }
                                    )
                                ) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(device.name)
                                        Text(device.udid)
                                            .font(.caption2.monospaced())
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }

                Button {
                    Task { await createRemoteProfile() }
                } label: {
                    if isCreatingProfile { ProgressView("Creating profile…") } else { Text("Create and import provisioning profile") }
                }
                .disabled(
                    !canUseSavedAPIKey || registeredBundleResourceID == nil
                        || isCreatingProfile || isLoadingProfileResources
                        || selectedProfileCertificateIDs.isEmpty
                        || (selectedProfileType.requiresDevices && selectedProfileDeviceIDs.isEmpty)
                        || profileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                if let profileStatus {
                    Text(profileStatus)
                        .font(.footnote)
                        .foregroundStyle(profileStatus.hasPrefix("Ready") ? Theme.success : Theme.warning)
                }

                if !remoteProfiles.isEmpty {
                    Section("Apple profiles") {
                        ForEach(remoteProfiles) { profile in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(profile.name)
                                        .font(.subheadline)
                                    Text("\(profile.profileType.rawValue) · \(profile.profileState)")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    if let expiry = profile.expirationDate {
                                        Text("Expires \(Theme.shortDate(expiry))")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                Button {
                                    Task { await importRemoteProfile(profile) }
                                } label: {
                                    if importingRemoteProfileIDs.contains(profile.resourceID) {
                                        ProgressView()
                                    } else {
                                        Image(systemName: "square.and.arrow.down")
                                    }
                                }
                                .buttonStyle(.borderless)
                                .disabled(!canUseSavedAPIKey || importingRemoteProfileIDs.contains(profile.resourceID))
                                .accessibilityLabel("Import profile \(profile.name)")
                                Button(role: .destructive) {
                                    pendingRemoteProfileDeletion = profile
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Delete profile \(profile.name)")
                            }
                        }
                    }
                }
            } header: {
                Text("Provisioning profiles")
            } footer: {
                Text(
                    "Development and Ad Hoc profiles require an explicit certificate and device set. App Store and In-House profiles do not include devices. Created CMS profiles are verified before being imported into KagiStore."
                )
            }

            Section {
                if let session = signingStore.nativeAppleSession,
                    let team = signingStore.nativeAppleTeamIdentifier(for: session)
                {
                    Text("Selected Developer Program team: \(team)")
                        .font(.footnote.monospaced())
                        .textSelection(.enabled)
                    Button {
                        Task {
                            let issued = await signingStore.issueDistributionCertificateWithAppStoreConnect()
                            distributionStatus =
                                issued
                                ? "Ready: Apple issued and KagiStore imported the distribution certificate."
                                : (signingStore.lastError ?? "The distribution certificate could not be issued.")
                        }
                    } label: {
                        if signingStore.isIssuingDistributionCertificate {
                            ProgressView("Issuing distribution certificate…")
                        } else {
                            Text(
                                signingStore.pendingDistributionCertificateRequest?.submissionAttempted == true
                                    ? "Check distribution certificate status"
                                    : "Issue Apple Distribution certificate")
                        }
                    }
                    .disabled(!canUseSavedAPIKey || signingStore.isIssuingDistributionCertificate)
                    if let pending = signingStore.pendingDistributionCertificateRequest {
                        Text(
                            pending.submissionAttempted
                                ? "The CSR may already have reached Apple. Retry checks certificate inventory only; it will not submit a duplicate request."
                                : "A distribution CSR is saved locally."
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        Button("Discard pending distribution request", role: .destructive) {
                            showingDiscardDistributionRequest = true
                        }
                    }
                } else {
                    Text("Sign in with an Apple Account and verify a Developer Program team before creating a distribution certificate.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if let distributionStatus {
                    Text(distributionStatus)
                        .font(.footnote)
                        .foregroundStyle(distributionStatus.hasPrefix("Ready") ? Theme.success : Theme.warning)
                }
            } header: {
                Text("Distribution certificate")
            } footer: {
                Text(
                    "Uses a device-only RSA private key and Apple's App Store Connect certificate endpoint. A free Personal Team cannot issue an Apple Distribution certificate. Ambiguous submissions are reconciled from Apple's certificate inventory without duplicate CSR submission."
                )
            }
        }
        .navigationTitle("App Store Connect API")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: loadSavedKey)
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.data]) { result in
            switch result {
            case .success(let url): importKey(from: url)
            case .failure(let error): status = "The .p8 file could not be imported: \(error.localizedDescription)"
            }
        }
        .confirmationDialog(
            "Revoke this certificate from Apple?",
            isPresented: Binding(
                get: { pendingRemoteCertificateRevocation != nil },
                set: { if !$0 { pendingRemoteCertificateRevocation = nil } }),
            titleVisibility: .visible
        ) {
            Button("Revoke certificate", role: .destructive) {
                guard let certificate = pendingRemoteCertificateRevocation else { return }
                Task { await revokeRemoteCertificate(certificate) }
                pendingRemoteCertificateRevocation = nil
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "Apps and provisioning profiles that depend on this certificate may no longer be refreshable. This action cannot be undone."
            )
        }
        .confirmationDialog(
            "Delete this provisioning profile from Apple?",
            isPresented: Binding(
                get: { pendingRemoteProfileDeletion != nil },
                set: { if !$0 { pendingRemoteProfileDeletion = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete profile", role: .destructive) {
                guard let profile = pendingRemoteProfileDeletion else { return }
                Task { await deleteRemoteProfile(profile) }
                pendingRemoteProfileDeletion = nil
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "Apps using this profile may no longer be refreshable. The local imported profile is retained until you remove it separately."
            )
        }
        .confirmationDialog(
            "Discard the pending distribution certificate request?",
            isPresented: $showingDiscardDistributionRequest,
            titleVisibility: .visible
        ) {
            Button("Discard request and private key", role: .destructive) {
                signingStore.discardPendingDistributionCertificateRequest()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "The pending CSR metadata and its device-only Keychain private key will be deleted. Do this only after confirming Apple did not issue a certificate for it."
            )
        }
        .confirmationDialog(
            "Remove the App Store Connect API key from this device?",
            isPresented: $showingRemoveConfirmation,
            titleVisibility: .visible
        ) {
            Button("Remove API key", role: .destructive) { removeSavedKey() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the local Keychain credential. It does not revoke the key at Apple.")
        }
    }

    private var canUseSavedAPIKey: Bool {
        hasSavedKey && privateKeyPEM.isEmpty
            && savedIssuerID == issuerID.trimmingCharacters(in: .whitespacesAndNewlines)
            && savedKeyID == keyID.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func loadSavedKey() {
        guard let saved = try? AppStoreConnectAPIKeyVault(vault: vault).load() else { return }
        issuerID = saved.issuerID
        keyID = saved.keyID
        savedIssuerID = saved.issuerID
        savedKeyID = saved.keyID
        hasSavedKey = true
    }

    private func importKey(from url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        do {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                url.pathExtension.lowercased() == "p8",
                let size = values.fileSize, size <= 32 * 1_024
            else { throw AppStoreConnectAPIError.invalidCredentials }
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            guard data.count <= 32 * 1_024,
                let pem = String(data: data, encoding: .utf8)
            else { throw AppStoreConnectAPIError.invalidCredentials }
            privateKeyPEM = pem
            status = nil
        } catch {
            privateKeyPEM = ""
            status = "The selected file is not a readable App Store Connect .p8 key: \(error.localizedDescription)"
        }
    }

    @MainActor
    private func verifyAndSave() async {
        isChecking = true
        defer { isChecking = false }
        do {
            let store = AppStoreConnectAPIKeyVault(vault: vault)
            let key: AppStoreConnectAPIKey
            if privateKeyPEM.isEmpty {
                let saved = try store.load()
                guard saved.issuerID == issuerID, saved.keyID == keyID else {
                    throw AppStoreConnectAPIError.invalidCredentials
                }
                key = saved
            } else {
                key = try AppStoreConnectAPIKey(
                    issuerID: issuerID, keyID: keyID, privateKeyPEM: privateKeyPEM)
            }
            try await AppStoreConnectAPI(apiKey: key).validateCredentials()
            if !privateKeyPEM.isEmpty { try store.save(key) }
            hasSavedKey = true
            savedIssuerID = key.issuerID
            savedKeyID = key.keyID
            privateKeyPEM = ""
            status = "Connected to Apple's App Store Connect API."
        } catch {
            status = error.localizedDescription
        }
    }

    @MainActor
    private func registerBundleID() async {
        isRegisteringBundleID = true
        defer { isRegisteringBundleID = false }
        do {
            let apiKey = try configuredSavedAPIKey()
            let bundle = try await AppStoreConnectAPI(apiKey: apiKey).registerBundleIdentifier(
                identifier: bundleIdentifier, name: bundleDisplayName)
            bundleIdentifier = bundle.identifier
            bundleDisplayName = bundle.name
            registeredBundleResourceID = bundle.resourceID
            registeredBundleIdentifier = bundle.identifier
            appGroupsEnabled = false
            identifierStatus = "Ready: \(bundle.identifier) is registered with Apple."
        } catch {
            identifierStatus = error.localizedDescription
        }
    }

    @MainActor
    private func enableAppGroups() async {
        guard let registeredBundleResourceID else { return }
        isEnablingAppGroups = true
        defer { isEnablingAppGroups = false }
        do {
            let apiKey = try configuredSavedAPIKey()
            _ = try await AppStoreConnectAPI(apiKey: apiKey).enableAppGroupsCapability(
                bundleIDResourceID: registeredBundleResourceID)
            appGroupsEnabled = true
            identifierStatus = "Ready: Apple's App Groups capability is enabled for this App ID."
        } catch {
            identifierStatus = error.localizedDescription
        }
    }

    @MainActor
    private func loadProfileResources() async {
        isLoadingProfileResources = true
        defer { isLoadingProfileResources = false }
        do {
            let api = AppStoreConnectAPI(apiKey: try configuredSavedAPIKey())
            async let appleDevelopment = api.certificates(certificateType: .development)
            async let iOSDevelopment = api.certificates(certificateType: .iOSDevelopment)
            async let appleDistribution = api.certificates(certificateType: .distribution)
            async let iOSDistribution = api.certificates(certificateType: .iOSDistribution)
            async let devices = api.devices(limit: 200)
            async let profiles = api.profiles(profileType: selectedProfileType, limit: 200)
            async let bundleIDs = api.bundleIdentifiers(limit: 200)
            let (appleDev, iosDev, appleDist, iosDist, loadedDevices, loadedProfiles, loadedBundleIDs) =
                try await (
                    appleDevelopment, iOSDevelopment, appleDistribution, iOSDistribution,
                    devices, profiles, bundleIDs
                )
            remoteCertificates = appleDev + iosDev + appleDist + iosDist
            remoteDevices = loadedDevices
            remoteProfiles = loadedProfiles
            remoteBundleIDs = loadedBundleIDs
            if let selected = registeredBundleResourceID,
                let matching = loadedBundleIDs.first(where: { $0.resourceID == selected })
            {
                registeredBundleIdentifier = matching.identifier
            }
            selectedProfileCertificateIDs = Set(
                selectedProfileCertificateIDs.filter { id in
                    remoteCertificates.contains(where: { $0.resourceID == id })
                })
            selectedProfileDeviceIDs = Set(
                selectedProfileDeviceIDs.filter { id in
                    remoteDevices.contains(where: { $0.id == id })
                })
            profileStatus = "Ready: Apple's profile resources were loaded."
        } catch {
            profileStatus = error.localizedDescription
        }
    }

    @MainActor
    private func createRemoteProfile() async {
        guard let registeredBundleResourceID,
            let registeredBundleIdentifier,
            let session = signingStore.nativeAppleSession,
            let team = signingStore.nativeAppleTeamIdentifier(for: session)
        else {
            profileStatus = "Register an App ID and select a verified Developer Program team first."
            return
        }
        isCreatingProfile = true
        defer { isCreatingProfile = false }
        do {
            let api = AppStoreConnectAPI(apiKey: try configuredSavedAPIKey())
            let developmentTypes: Set<AppStoreConnectCertificateType> = [.development, .iOSDevelopment]
            let distributionTypes: Set<AppStoreConnectCertificateType> = [.distribution, .iOSDistribution]
            let allowedCertificateTypes =
                selectedProfileType == .iOSDevelopment
                ? developmentTypes : distributionTypes
            let selectedCertificates = remoteCertificates.filter {
                selectedProfileCertificateIDs.contains($0.resourceID)
                    && allowedCertificateTypes.contains($0.certificateType)
            }
            guard !selectedCertificates.isEmpty else {
                throw AppStoreConnectAPIError.invalidCertificate
            }
            let selectedDevices = remoteDevices.filter {
                selectedProfileDeviceIDs.contains($0.id)
            }
            let isWildcard = registeredBundleIdentifier.hasSuffix(".*")
            guard isWildcard || registeredBundleIdentifier.caseInsensitiveCompare(bundleIdentifier) == .orderedSame else {
                throw AppStoreConnectAPIError.invalidBundleIdentifier
            }
            let request = ProfileProvisioner.ProfileRequest(
                bundleIdentifier: bundleIdentifier,
                displayName: profileName,
                deviceUDIDs: selectedDevices.map(\.udid),
                wildcard: isWildcard)
            let profile = try await ProfileProvisioner.request(
                request,
                api: api,
                bundleIDResourceID: registeredBundleResourceID,
                certificateResourceIDs: selectedCertificates.map(\.resourceID),
                deviceResourceIDs: selectedDevices.map(\.id),
                profileType: selectedProfileType,
                teamIdentifier: team)
            signingStore.importProfile(data: profile.rawData)
            guard signingStore.profiles.contains(where: { $0.uuid == profile.uuid }) else {
                throw StoreError.preconditionFailed(
                    "Apple issued a verified profile, but KagiStore could not persist it.")
            }
            profileStatus = "Ready: the verified Apple profile was imported into KagiStore."
            await loadProfileResources()
        } catch {
            profileStatus = error.localizedDescription
        }
    }

    @MainActor
    private func importRemoteProfile(_ profile: AppStoreConnectProfile) async {
        guard let session = signingStore.nativeAppleSession,
            let team = signingStore.nativeAppleTeamIdentifier(for: session)
        else {
            profileStatus = "Select a verified Developer Program team before importing a profile."
            return
        }
        importingRemoteProfileIDs.insert(profile.resourceID)
        defer { importingRemoteProfileIDs.remove(profile.resourceID) }
        do {
            let api = AppStoreConnectAPI(apiKey: try configuredSavedAPIKey())
            let downloaded = try await api.profile(resourceID: profile.resourceID)
            guard let content = downloaded.profileContent else {
                throw AppStoreConnectAPIError.malformedResponse
            }
            let parsed = try ProvisioningProfile.parse(content)
            guard parsed.signatureVerified, parsed.isValid(),
                parsed.matches(teamIdentifier: team)
            else {
                throw ProfileProvisioner.ProvisionError.badResponse
            }
            signingStore.importProfile(data: parsed.rawData)
            guard signingStore.profiles.contains(where: { $0.uuid == parsed.uuid }) else {
                throw StoreError.preconditionFailed("The verified profile could not be persisted in KagiStore.")
            }
            profileStatus = "Ready: the Apple profile was verified and imported."
        } catch {
            profileStatus = error.localizedDescription
        }
    }

    @MainActor
    private func revokeRemoteCertificate(_ certificate: AppStoreConnectCertificate) async {
        do {
            let api = AppStoreConnectAPI(apiKey: try configuredSavedAPIKey())
            try await api.revokeCertificate(resourceID: certificate.resourceID)
            remoteCertificates.removeAll { $0.resourceID == certificate.resourceID }
            selectedProfileCertificateIDs.remove(certificate.resourceID)
            profileStatus = "Ready: the certificate was revoked at Apple."
        } catch {
            profileStatus = error.localizedDescription
        }
    }

    @MainActor
    private func deleteRemoteProfile(_ profile: AppStoreConnectProfile) async {
        do {
            let api = AppStoreConnectAPI(apiKey: try configuredSavedAPIKey())
            try await api.deleteProfile(resourceID: profile.resourceID)
            remoteProfiles.removeAll { $0.resourceID == profile.resourceID }
            profileStatus = "Ready: the profile was deleted from Apple. The local copy was retained."
        } catch {
            profileStatus = error.localizedDescription
        }
    }

    private func configuredSavedAPIKey() throws -> AppStoreConnectAPIKey {
        guard privateKeyPEM.isEmpty else { throw AppStoreConnectAPIError.invalidCredentials }
        let key = try AppStoreConnectAPIKeyVault(vault: vault).load()
        guard key.issuerID == issuerID.trimmingCharacters(in: .whitespacesAndNewlines),
            key.keyID == keyID.trimmingCharacters(in: .whitespacesAndNewlines)
        else { throw AppStoreConnectAPIError.invalidCredentials }
        return key
    }

    private func removeSavedKey() {
        do {
            try AppStoreConnectAPIKeyVault(vault: vault).remove()
            hasSavedKey = false
            savedIssuerID = nil
            savedKeyID = nil
            privateKeyPEM = ""
            registeredBundleResourceID = nil
            registeredBundleIdentifier = nil
            remoteBundleIDs = []
            appGroupsEnabled = false
            identifierStatus = nil
            status = "The API key was removed from this device."
        } catch {
            status = "The saved API key could not be removed: \(error.localizedDescription)"
        }
    }
}
