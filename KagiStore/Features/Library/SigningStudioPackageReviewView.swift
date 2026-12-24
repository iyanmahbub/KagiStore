//
//  SigningStudioPackageReviewView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import CryptoKit
import KagiStoreKit

/// A user-reviewed, package-specific entry point into the existing strict
/// install/signing queue. Nothing is queued until the user explicitly confirms.
struct SigningStudioPackageReviewView: View {
    let context: SigningStudioPackageContext

    @EnvironmentObject private var signingStore: SigningStore
    @EnvironmentObject private var downloadStore: DownloadStore
    @EnvironmentObject private var packageOptionsStore: PackageOptionsStore
    @EnvironmentObject private var settingsStore: SettingsStore
    @State private var identityLabel = ""
    @State private var profileAssignments: [String: String] = [:]
    @State private var channel: InstallRequest.Channel = .export
    @State private var showQueueConfirmation = false
    @State private var packageMatchesInspection = false
    @State private var packageCheckMessage: String?
    @State private var identityPreferenceNotice: String?

    private var selectedIdentity: PKCS12Identity? {
        signingStore.identities.first { $0.stableReference == identityLabel }
    }

    private var deviceUDID: String? {
        UserDefaults.standard.string(forKey: "deviceUDID")
    }

    private var selectedIdentityAssessment: SigningIdentityAssessment? {
        guard let selectedIdentity else { return nil }
        let inputs = SigningPreparationDiagnostics.identityInputs(signingStore.identities)
        return SigningPreparationDiagnostics.assessIdentities(inputs)
            .first { $0.id == selectedIdentity.stableReference }
    }

    private var passportSigningEvidence: AppCompatibilityPassport.SigningEvidence {
        let selectedUUID = profileAssignments[mainBundleIdentifier]
        let profile = selectedUUID.flatMap { uuid in signingStore.profiles.first { $0.uuid == uuid } }
        let codeCMSVerified = !context.report.codeSignatureImages.isEmpty
            && context.report.codeSignatureImages.allSatisfy { $0.cmsSignatureVerified == true }
        return AppCompatibilityPassport.SigningEvidence(
            identityReference: selectedIdentity?.stableReference,
            profileUUID: selectedUUID,
            profileRevision: profile.map {
                SHA256.hash(data: $0.rawData)
                    .map { String(format: "%02x", $0) }.joined()
            },
            profileCMSVerified: profile?.signatureVerified == true,
            codeCMSVerified: codeCMSVerified,
            eligibility: .notChecked)
    }

    private var mainBundleIdentifier: String {
        packageOptionsStore.installEdits?
            .resolvedBundleIdentifier(current: context.report.bundleIdentifier)
            ?? context.report.bundleIdentifier
    }

    private var pinnedIdentityReference: String? {
        settingsStore.pinnedSigningIdentityReference(for: mainBundleIdentifier)
    }

    private struct BundleTarget: Identifiable {
        let label: String
        let bundleIdentifier: String
        var id: String { bundleIdentifier }
    }

    private var targets: [BundleTarget] {
        return [BundleTarget(label: "Main app", bundleIdentifier: mainBundleIdentifier)]
            + context.report.extensionInventory.map {
                BundleTarget(
                    label: "Nested app · \($0.name)",
                    bundleIdentifier: $0.bundleIdentifier)
            }
    }

    private var canQueue: Bool {
        guard packageMatchesInspection,
            let identity = selectedIdentity, identity.isValid(),
            selectedIdentityAssessment?.isUsable == true,
            SigningPreparationDiagnostics.hasExplicitAssignments(
                for: targets.map(\.bundleIdentifier), assignments: profileAssignments)
        else { return false }
        return targets.allSatisfy { target in
            guard let selectedUUID = profileAssignments[target.bundleIdentifier] else {
                return false
            }
            return candidates(for: target.bundleIdentifier).contains {
                $0.uuid == selectedUUID
            }
        }
    }

    var body: some View {
        Form {
            Section {
                Label("Review before signing", systemImage: "hand.raised.fill")
                    .font(.headline)
                Text("This route preserves the exact Library package and inspected SHA-256. Diagnostics are advisory; queueing invokes the same strict signing pipeline, including fresh certificate revocation checks, per-bundle profile authorization, entitlement validation, and staged output verification.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            CompatibilityPassportSection(
                report: context.report, packageURL: context.packageURL,
                signing: passportSigningEvidence)

            Section("Retained package") {
                LabeledContent("App", value: context.report.displayName)
                LabeledContent("Bundle identifier", value: context.report.bundleIdentifier)
                LabeledContent("Version / build", value: "\(context.report.version) / \(context.report.build)")
                LabeledContent("Source file", value: context.packageURL.lastPathComponent)
                LabeledContent("Library source", value: sourceLabel(context.sourceOrigin))
                if let provenance = context.sourceProvenance {
                    LabeledContent("Feed ID", value: provenance.feedID.absoluteString)
                    LabeledContent("Feed app / version", value: "\(provenance.appRecordID) · \(provenance.version)")
                    LabeledContent("Selected feed link", value: provenance.linkID)
                }
                LabeledContent("SHA-256", value: context.packageDigest)
                    .textSelection(.enabled)
                if let packageCheckMessage {
                    Label(packageCheckMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(Theme.warning)
                    Text("Close Signing Studio and reopen the Library package to generate fresh diagnostics.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else {
                    Text("The original source is not overwritten. Signing output and delivery follow the selected channel.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Signing identity") {
                if signingStore.identities.isEmpty {
                    Text("Import a signing identity in Profile → Certificates before queueing.")
                        .font(.footnote).foregroundStyle(Theme.warning)
                } else {
                    Picker("Identity", selection: $identityLabel) {
                        Text("Choose identity").tag("")
                        ForEach(signingStore.identities, id: \.stableReference) { identity in
                            VStack(alignment: .leading) {
                                Text(identity.label)
                                Text("\(identity.teamIdentifier ?? "Team ID unavailable") · SHA-256 \(identity.stableReference.prefix(10))…")
                            }
                            .tag(identity.stableReference)
                        }
                    }
                    if let selectedIdentity {
                        LabeledContent("Certificate", value: selectedIdentity.commonName ?? selectedIdentity.label)
                        LabeledContent("Team ID", value: selectedIdentity.teamIdentifier ?? "Unavailable")
                        LabeledContent("Validity", value: selectedIdentity.isValid() ? "Currently valid" : "Expired, not yet valid, or incomplete")
                        LabeledContent("Certificate/key association", value: selectedIdentity.certificateKeyMatchVerified ? "Cryptographically matched" : "Not verified")
                        LabeledContent("Signing key", value: signingKeyDescription(selectedIdentity.signingKeyStatus))
                        if let selectedIdentityAssessment {
                            ForEach(selectedIdentityAssessment.findings) { finding in
                                VStack(alignment: .leading, spacing: 2) {
                                    Label(
                                        finding.message,
                                        systemImage: finding.severity == .blocking
                                            ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                                        .font(.footnote)
                                        .foregroundStyle(finding.severity == .blocking ? Theme.danger : Theme.warning)
                                    Text(finding.recovery)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        Toggle(
                            "Remember this certificate for this app",
                            isOn: Binding(
                                get: { pinnedIdentityReference == selectedIdentity.stableReference },
                                set: { shouldPin in
                                    do {
                                        try settingsStore.setPinnedSigningIdentityReference(
                                            shouldPin ? selectedIdentity.stableReference : nil,
                                            for: mainBundleIdentifier)
                                        identityPreferenceNotice = nil
                                    } catch {
                                        identityPreferenceNotice = error.localizedDescription
                                    }
                                }))
                    } else if let pinnedIdentityReference {
                        Label(
                            "The saved certificate is unavailable. Choose a replacement explicitly; KagiStore will not fall back to another identity.",
                            systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(Theme.warning)
                        Text("Saved reference · \(pinnedIdentityReference.prefix(12))…")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                        Button("Forget saved certificate") {
                            do {
                                try settingsStore.setPinnedSigningIdentityReference(
                                    nil, for: mainBundleIdentifier)
                                identityLabel = signingStore.preferredIdentity?.stableReference ?? ""
                                identityPreferenceNotice = nil
                            } catch {
                                identityPreferenceNotice = error.localizedDescription
                            }
                        }
                        .font(.footnote)
                    }
                    if let identityPreferenceNotice {
                        Text(identityPreferenceNotice)
                            .font(.footnote)
                            .foregroundStyle(Theme.danger)
                    }
                }
            }

            Section("Per-bundle provisioning profiles") {
                ForEach(targets, id: \.bundleIdentifier) { target in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(target.label).font(.subheadline.weight(.semibold))
                        Text(target.bundleIdentifier)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                        let candidates = candidates(for: target.bundleIdentifier)
                        let assessments = profileAssessments(for: target.bundleIdentifier)
                        Picker("Profile", selection: assignmentBinding(for: target.bundleIdentifier)) {
                            Text("Choose profile").tag("")
                            ForEach(candidates, id: \.uuid) { profile in
                                Text("\(profile.name) · expires \(profile.expirationDate.formatted(date: .abbreviated, time: .omitted))")
                                    .tag(profile.uuid)
                            }
                        }
                        if let selectedUUID = profileAssignments[target.bundleIdentifier],
                            let selectedAssessment = assessments.first(where: { $0.uuid == selectedUUID })
                        {
                            ForEach(selectedAssessment.warnings) { finding in
                                diagnosticFindingRow(finding)
                            }
                        }
                        if candidates.isEmpty {
                            Text(selectedIdentity == nil
                                ? "Choose an identity to compare certificate membership, team and signing-key status."
                                : "No profile currently passes all trust, validity, App ID, team, certificate, device and entitlement checks for this exact bundle.")
                                .font(.caption)
                                .foregroundStyle(Theme.warning)
                            if !assessments.isEmpty {
                                DisclosureGroup("Why the local profiles cannot be assigned (\(assessments.filter { !$0.isSelectable }.count))") {
                                    ForEach(assessments.filter { !$0.blockers.isEmpty }) { assessment in
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(assessment.name)
                                                .font(.caption.weight(.semibold))
                                            ForEach(assessment.blockers) { finding in
                                                diagnosticFindingRow(finding)
                                            }
                                        }
                                        .padding(.vertical, 3)
                                    }
                                }
                            }
                        }
                    }
                    .padding(.vertical, 3)
                }
                Text("Each explicit UUID is revalidated against the package, selected identity, bundle identifier, team, entitlements, and device by the strict pipeline. A profile shown here is not a signing authorization.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Delivery and package edits") {
                Picker("After signing", selection: $channel) {
                    Text("Export to Files").tag(InstallRequest.Channel.export)
                    Text("OTA handoff").tag(InstallRequest.Channel.ota)
                    Text("This device via tunnel").tag(InstallRequest.Channel.tunnel)
                }
                Text("Export creates a signed artifact; OTA records only that iOS accepted the handoff URL. Neither is device-installation confirmation. Tunnel delivery uses the existing device-install path.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                NavigationLink("Review package edits and injections") {
                    PackageOptionsSheet()
                }
            }

            Section {
                Button {
                    showQueueConfirmation = true
                } label: {
                    Label("Queue reviewed package for signing", systemImage: "signature")
                        .frame(maxWidth: .infinity)
                }
                .disabled(!canQueue)
                Text("This is an explicit queue action. Nothing is automatically signed when diagnostics are opened or when a profile is selected.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Signing Studio")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if identityLabel.isEmpty {
                if let pinnedIdentityReference {
                    identityLabel = pinnedIdentityReference
                } else if let preferred = signingStore.preferredIdentity {
                    identityLabel = preferred.stableReference
                }
            }
            verifyRetainedPackage()
        }
        .onChange(of: identityLabel) { _, _ in
            profileAssignments.removeAll()
        }
        .confirmationDialog(
            "Queue \(context.report.displayName) for signing?",
            isPresented: $showQueueConfirmation,
            titleVisibility: .visible
        ) {
            Button("Queue for \(deliveryLabel)") { queueReviewedPackage() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The package will remain unchanged. Signing may fail closed if current identity, profile, entitlement, device, certificate, or output-verification checks do not pass.")
        }
    }

    private func signingKeyDescription(_ status: PKCS12Identity.SigningKeyStatus) -> String {
        switch status {
        case .available(let algorithm): "Available (\(algorithm))"
        case .unavailable: "Unavailable"
        case .unsupported: "Unsupported"
        }
    }

    private func sourceLabel(_ origin: LibraryEntry.Origin) -> String {
        switch origin {
        case .source(let url): url.host ?? "Source feed"
        case .file: "Files or share import"
        case .link: "Link / OTA import"
        }
    }

    private var deliveryLabel: String {
        switch channel {
        case .export: "export"
        case .ota: "OTA handoff"
        case .tunnel: "device install"
        }
    }

    private func candidates(for bundleIdentifier: String) -> [ProvisioningProfile] {
        guard let identity = selectedIdentity else { return [] }
        return SigningPreparationDiagnostics.selectableProfiles(
            for: bundleIdentifier,
            profiles: signingStore.profiles,
            identityTeam: identity.teamIdentifier,
            identityCertificateDER: identity.certificateDER,
            identityIsUsable: selectedIdentityAssessment?.isUsable,
            deviceUDID: deviceUDID,
            requestedEntitlements: packageOptionsStore.installEntitlementOverrides,
            selectedAppGroups: packageOptionsStore.installAppGroups,
            excludingProfileUUIDs: profileUUIDsUnavailableToExtension(bundleIdentifier))
    }

    private func profileAssessments(for bundleIdentifier: String) -> [SigningProfileCandidateAssessment] {
        guard let identity = selectedIdentity else { return [] }
        return SigningPreparationDiagnostics.assessProfiles(
            for: bundleIdentifier,
            profiles: signingStore.profiles.filter {
                !profileUUIDsUnavailableToExtension(bundleIdentifier).contains($0.uuid)
            },
            identityTeam: identity.teamIdentifier,
            identityCertificateDER: identity.certificateDER,
            identityIsUsable: selectedIdentityAssessment?.isUsable,
            deviceUDID: deviceUDID,
            requestedEntitlements: packageOptionsStore.installEntitlementOverrides,
            selectedAppGroups: packageOptionsStore.installAppGroups)
    }

    private func profileUUIDsUnavailableToExtension(_ bundleIdentifier: String) -> Set<String> {
        guard bundleIdentifier != mainBundleIdentifier,
            let mainProfileUUID = profileAssignments[mainBundleIdentifier]
        else { return [] }
        return [mainProfileUUID]
    }

    @ViewBuilder
    private func diagnosticFindingRow(_ finding: SigningDiagnosticFinding) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(
                finding.message,
                systemImage: finding.severity == .blocking
                    ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(finding.severity == .blocking ? Theme.danger : Theme.warning)
            Text(finding.recovery)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private func assignmentBinding(for bundleIdentifier: String) -> Binding<String> {
        Binding(
            get: { profileAssignments[bundleIdentifier] ?? "" },
            set: { value in
                if value.isEmpty {
                    profileAssignments.removeValue(forKey: bundleIdentifier)
                } else {
                    profileAssignments[bundleIdentifier] = value
                    if bundleIdentifier == mainBundleIdentifier {
                        for target in targets where target.bundleIdentifier != mainBundleIdentifier
                            && profileAssignments[target.bundleIdentifier] == value
                        {
                            // The main profile is not in the pipeline's extension-profile set.
                            // Clear, never silently replace, any now-invalid extension assignment.
                            profileAssignments.removeValue(forKey: target.bundleIdentifier)
                        }
                    }
                }
            })
    }

    private func verifyRetainedPackage() {
        packageMatchesInspection = false
        packageCheckMessage = "Verifying retained package bytes…"
        let url = context.packageURL
        let expectedDigest = context.packageDigest
        Task {
            let actualDigest = await Task.detached(priority: .userInitiated) {
                try? InstallPipeline.artifactSHA256(at: url)
            }.value
            guard let actualDigest,
                SigningPreparationDiagnostics.matchesInspectedBytes(
                    expectedSHA256: expectedDigest, actualSHA256: actualDigest)
            else {
                packageMatchesInspection = false
                packageCheckMessage = "The retained package is missing or has changed since inspection. Signing is blocked; reopen the package in Library to reinspect it."
                return
            }
            packageMatchesInspection = true
            packageCheckMessage = nil
        }
    }

    private func queueReviewedPackage() {
        guard canQueue, let identity = selectedIdentity,
            let values = try? context.packageURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
            values.isRegularFile == true, values.isSymbolicLink != true
        else { return }
        let workspace = AppEnvironment.workspaceDirectory.standardizedFileURL
            .resolvingSymlinksInPath()
        let packageURL = context.packageURL.standardizedFileURL.resolvingSymlinksInPath()
        guard packageURL.path.hasPrefix(workspace.path + "/") else { return }
        let request = SigningStudioRequestBuilder.makeRequest(
            context: context,
            identityReference: identity.stableReference,
            profileAssignments: profileAssignments,
            channel: channel,
            workspaceDirectory: workspace,
            deviceUDID: UserDefaults.standard.string(forKey: "deviceUDID"),
            edits: packageOptionsStore.installEdits,
            injections: packageOptionsStore.injections,
            injectionOptions: packageOptionsStore.injectionOptions,
            appGroups: packageOptionsStore.installAppGroups,
            entitlementOverrides: packageOptionsStore.installEntitlementOverrides)
        Task {
            let actualDigest = await Task.detached(priority: .userInitiated) {
                try? InstallPipeline.artifactSHA256(at: packageURL)
            }.value
            guard let actualDigest,
                SigningPreparationDiagnostics.matchesInspectedBytes(
                    expectedSHA256: context.packageDigest, actualSHA256: actualDigest)
            else {
                packageMatchesInspection = false
                packageCheckMessage = "The retained package changed before queueing. Signing is blocked; reopen the package in Library to reinspect it."
                return
            }
            await downloadStore.startInstall(
                request,
                title: context.report.displayName,
                idempotencyKey: "library-preparation:\(context.report.bundleIdentifier):\(context.packageDigest):\(channel.rawValue)",
                sourceProvenance: context.sourceProvenance)
        }
    }
}
