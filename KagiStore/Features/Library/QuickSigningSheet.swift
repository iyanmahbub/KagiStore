//
//  QuickSigningSheet.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// Compact signing route for a retained and fully inspected Library package.
/// It uses the same strict request builder and install/signing queue as the
/// Full Signing Workspace; no signing or installation policy is bypassed.
struct QuickSigningSheet: View {
    let context: SigningStudioPackageContext

    @EnvironmentObject private var signingStore: SigningStore
    @EnvironmentObject private var downloadStore: DownloadStore
    @EnvironmentObject private var packageOptionsStore: PackageOptionsStore
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var environment: AppEnvironment
    @Environment(\.dismiss) private var dismiss

    @State private var engineSelection: SigningBackendSelection = .auto
    @State private var channel: InstallRequest.Channel?
    @State private var packageVerified = false
    @State private var isVerifyingPackage = false
    @State private var isQueueing = false
    @State private var statusMessage: String?

    private var mainBundleIdentifier: String {
        packageOptionsStore.installEdits?
            .resolvedBundleIdentifier(current: context.report.bundleIdentifier)
            ?? context.report.bundleIdentifier
    }

    private var targetIdentifiers: [String] {
        let edits = packageOptionsStore.installEdits ?? PackageEditOptions()
        return edits.signingTargetIdentifiers(
            mainBundleIdentifier: context.report.bundleIdentifier,
            nestedBundleIdentifiers: context.report.extensionInventory.map(\.bundleIdentifier),
            nestedBundlePaths: Dictionary(
                context.report.extensionInventory.compactMap { item in
                    item.relativePath.map { (item.bundleIdentifier, $0) }
                },
                uniquingKeysWith: { first, _ in first }))
    }

    private var targetPlan: InstallTargetPlan {
        InstallTargetResolver.plan(environment: environment)
    }

    private var engineSummary: String {
        guard engineSelection == .auto else { return engineSelection.summary }
        let payloads = packageOptionsStore.injections(
            forBundleIdentifier: context.report.bundleIdentifier)
        return AutoSigningPlan.plan(
            for: .init(
                hasPayloads: !payloads.isEmpty,
                hasNestedTargets: targetIdentifiers.count > 1)
        ).summary
    }

    private var selectedIdentity: PKCS12Identity? {
        let assessments = SigningPreparationDiagnostics.assessIdentities(
            SigningPreparationDiagnostics.identityInputs(signingStore.identities))
        let pinned = settingsStore.pinnedSigningIdentityReference(for: mainBundleIdentifier)
        if let pinned {
            guard
                let identity = signingStore.identities.first(where: {
                    $0.stableReference == pinned
                }), assessments.first(where: { $0.id == pinned })?.isUsable == true
            else { return nil }
            return identity
        }
        if let preferred = signingStore.preferredIdentity,
            assessments.first(where: { $0.id == preferred.stableReference })?.isUsable == true
        {
            return preferred
        }
        return signingStore.identities.first { identity in
            assessments.first(where: { $0.id == identity.stableReference })?.isUsable == true
        }
    }

    private var selectedIdentityAssessment: SigningIdentityAssessment? {
        guard let selectedIdentity else { return nil }
        return SigningPreparationDiagnostics.assessIdentities(
            SigningPreparationDiagnostics.identityInputs(signingStore.identities)
        )
        .first { $0.id == selectedIdentity.stableReference }
    }

    /// Auto-selects only profiles already assessed as eligible for the exact
    /// selected certificate, requested entitlements, app groups and device.
    /// The main profile is never reused as a nested bundle profile.
    private var automaticProfileAssignments: [String: String]? {
        guard let identity = selectedIdentity,
            selectedIdentityAssessment?.isUsable == true,
            Set(targetIdentifiers).count == targetIdentifiers.count
        else { return nil }

        let orderedTargets =
            [mainBundleIdentifier]
            + targetIdentifiers.filter { $0 != mainBundleIdentifier }
        var assignments: [String: String] = [:]
        var mainProfileUUID: String?

        for bundleIdentifier in orderedTargets {
            let excluded =
                bundleIdentifier == mainBundleIdentifier
                ? Set<String>()
                : Set(mainProfileUUID.map { [$0] } ?? [])
            let candidates = SigningPreparationDiagnostics.selectableProfiles(
                for: bundleIdentifier,
                profiles: signingStore.profiles,
                identityTeam: identity.teamIdentifier,
                identityCertificateDER: identity.certificateDER,
                identityIsUsable: selectedIdentityAssessment?.isUsable,
                deviceUDID: InstallTargetResolver.storedDeviceUDID(),
                requestedEntitlements: packageOptionsStore.installEntitlementOverrides,
                selectedAppGroups: packageOptionsStore.installAppGroups,
                excludingProfileUUIDs: excluded)
            guard let selected = candidates.first else { return nil }
            assignments[bundleIdentifier] = selected.uuid
            if bundleIdentifier == mainBundleIdentifier {
                mainProfileUUID = selected.uuid
            }
        }
        return assignments.count == orderedTargets.count ? assignments : nil
    }

    private struct ProfileSummary: Identifiable {
        let bundleIdentifier: String
        let profileName: String
        var id: String { bundleIdentifier }
    }

    private var selectedProfileSummary: [ProfileSummary] {
        guard let assignments = automaticProfileAssignments else { return [] }
        return assignments.keys.sorted().compactMap { bundleIdentifier in
            guard let uuid = assignments[bundleIdentifier],
                let profile = signingStore.profiles.first(where: { $0.uuid == uuid })
            else { return nil }
            return ProfileSummary(bundleIdentifier: bundleIdentifier, profileName: profile.name)
        }
    }

    private var resolvedChannel: InstallRequest.Channel {
        channel ?? targetPlan.availableChannels.first?.channel ?? .export
    }

    private var selectedChannelIsAvailable: Bool {
        targetPlan.channels.first(where: { $0.channel == resolvedChannel })?.isAvailable == true
    }

    private var canQuickSign: Bool {
        packageVerified
            && selectedIdentity != nil
            && automaticProfileAssignments != nil
            && selectedChannelIsAvailable
            && !isQueueing
            && !isVerifyingPackage
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        packageHeader

                        VStack(alignment: .leading, spacing: 8) {
                            Text("Signing engine")
                                .font(.subheadline.weight(.semibold))
                            Picker(
                                "Signing engine",
                                selection: $engineSelection
                            ) {
                                ForEach(SigningBackendSelection.allCases, id: \.self) { mode in
                                    Text(mode.displayName).tag(mode)
                                }
                            }
                            .pickerStyle(.menu)
                            .disabled(isQueueing || isVerifyingPackage)
                            Text(engineSummary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        identitySection
                        profileSection
                        deliverySection

                        if let statusMessage {
                            Label(statusMessage, systemImage: "exclamationmark.triangle.fill")
                                .font(.footnote)
                                .foregroundStyle(Theme.warning)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 12)
                }

                VStack(spacing: 10) {
                    Button(action: queueQuickSigning) {
                        HStack(spacing: 8) {
                            if isQueueing || isVerifyingPackage {
                                ProgressView().tint(.white)
                            } else {
                                Image(systemName: "signature")
                            }
                            Text(isVerifyingPackage ? "Verifying package…" : isQueueing ? "Queueing signing…" : "Quick Sign")
                                .font(.headline)
                        }
                        .frame(maxWidth: .infinity, minHeight: 50)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canQuickSign)
                    .accessibilityIdentifier("signing.quick.start")

                    NavigationLink {
                        SigningStudioPackageReviewView(context: context)
                            .kagiEnvironment()
                    } label: {
                        Text("Advanced Settings · Full Signing Workspace")
                            .font(.footnote.weight(.medium))
                            .frame(maxWidth: .infinity, minHeight: 40)
                    }
                    .disabled(isQueueing || isVerifyingPackage)
                    .accessibilityIdentifier("signing.quick.advanced")
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
            }
            .navigationTitle("Quick Signing")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Close") { dismiss() }
                        .disabled(isQueueing)
                }
            }
            .task {
                channel = nil
                await verifyRetainedPackage()
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var packageHeader: some View {
        HStack(spacing: 12) {
            Image(systemName: "app.dashed")
                .font(.title2)
                .frame(width: 48, height: 48)
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 13))
            VStack(alignment: .leading, spacing: 3) {
                Text(context.report.displayName)
                    .font(.headline)
                    .lineLimit(2)
                Text(context.report.bundleIdentifier)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Label(
                    packageVerified
                        ? "Package integrity verified" : isVerifyingPackage ? "Verifying retained package" : "Package not verified",
                    systemImage: packageVerified ? "checkmark.shield.fill" : "clock"
                )
                .font(.caption2)
                .foregroundStyle(packageVerified ? Theme.success : Theme.warning)
            }
        }
    }

    private var identitySection: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Signing identity")
                .font(.subheadline.weight(.semibold))
            if let identity = selectedIdentity {
                Label(identity.label, systemImage: "person.crop.circle.badge.checkmark")
                    .font(.subheadline)
                Text("\(identity.teamIdentifier ?? "Team unavailable") · certificate and private key verified")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Label("No valid signing identity is available", systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline)
                    .foregroundStyle(Theme.warning)
                Text("Open Full Signing Workspace to review certificates, or import a valid identity in Profile → Certificates.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var profileSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Provisioning profiles")
                .font(.subheadline.weight(.semibold))
            if selectedProfileSummary.isEmpty {
                Label("No complete compatible profile set found", systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline)
                    .foregroundStyle(Theme.warning)
                Text("Quick Signing will not guess a profile. Review each app and extension profile in the Full Signing Workspace.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(selectedProfileSummary) { item in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(Theme.success)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.bundleIdentifier).font(.caption.monospaced())
                            Text(item.profileName).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private var deliverySection: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Installation method")
                .font(.subheadline.weight(.semibold))
            Button {
                channel = nil
            } label: {
                HStack(spacing: 8) {
                    Image(
                        systemName: channel == nil
                            ? "largecircle.fill.circle" : "circle"
                    )
                    .foregroundStyle(channel == nil ? Color.accentColor : .secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Automatic (recommended)")
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                        Text("Uses \(InstallTargetSelector.name(for: resolvedChannel))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
                .frame(minHeight: 40)
            }
            .buttonStyle(.plain)
            .disabled(isQueueing || isVerifyingPackage)

            ForEach(targetPlan.channels) { option in
                Button {
                    guard option.isAvailable else { return }
                    channel = option.channel
                } label: {
                    HStack(spacing: 8) {
                        Image(
                            systemName: channel == option.channel
                                ? "largecircle.fill.circle" : "circle"
                        )
                        .foregroundStyle(channel == option.channel ? Color.accentColor : .secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(InstallTargetSelector.name(for: option.channel))
                                .font(.subheadline)
                                .foregroundStyle(.primary)
                            if let reason = option.unavailability {
                                Text(reason)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        if !option.isAvailable {
                            Text("Unavailable")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(Theme.warning)
                        }
                    }
                    .contentShape(Rectangle())
                    .frame(minHeight: 40)
                }
                .buttonStyle(.plain)
                .disabled(isQueueing || isVerifyingPackage || !option.isAvailable)
            }
            Text(
                "Automatic chooses the first currently available route. Direct install and OTA are shown only when their prerequisites are met."
            )
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
    }

    @MainActor
    private func verifyRetainedPackage() async {
        isVerifyingPackage = true
        defer { isVerifyingPackage = false }
        let url = context.packageURL
        let expectedDigest = context.packageDigest
        let actualDigest = await Task.detached(priority: .userInitiated) {
            try? InstallPipeline.artifactSHA256(at: url)
        }.value
        packageVerified =
            actualDigest.map {
                SigningPreparationDiagnostics.matchesInspectedBytes(
                    expectedSHA256: expectedDigest, actualSHA256: $0)
            } ?? false
        if !packageVerified {
            statusMessage = "The retained package changed or could not be verified. Reopen package diagnostics before signing."
        }
    }

    @MainActor
    private func queueQuickSigning() {
        guard canQuickSign,
            let identity = selectedIdentity,
            let assignments = automaticProfileAssignments,
            let values = try? context.packageURL.resourceValues(
                forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
            values.isRegularFile == true, values.isSymbolicLink != true
        else { return }

        let workspace = AppEnvironment.workspaceDirectory.standardizedFileURL
            .resolvingSymlinksInPath()
        let packageURL = context.packageURL.standardizedFileURL.resolvingSymlinksInPath()
        guard packageURL.path.hasPrefix(workspace.path + "/") else {
            statusMessage = "Quick Signing only accepts the retained package in the KagiStore workspace."
            return
        }

        let selectedEngine = engineSelection
        let selectedChannel = resolvedChannel
        let expectedDigest = context.packageDigest
        let request = SigningStudioRequestBuilder.makeRequest(
            context: context,
            identityReference: identity.stableReference,
            profileAssignments: assignments,
            channel: selectedChannel,
            workspaceDirectory: workspace,
            deviceUDID: InstallTargetResolver.storedDeviceUDID(),
            edits: packageOptionsStore.installEdits,
            injections: packageOptionsStore.injections(
                forBundleIdentifier: context.report.bundleIdentifier),
            injectionOptions: packageOptionsStore.injectionOptions,
            appGroups: packageOptionsStore.installAppGroups,
            entitlementOverrides: packageOptionsStore.installEntitlementOverrides)

        isQueueing = true
        statusMessage = nil
        Task {
            let actualDigest = await Task.detached(priority: .userInitiated) {
                try? InstallPipeline.artifactSHA256(at: packageURL)
            }.value
            guard let actualDigest,
                SigningPreparationDiagnostics.matchesInspectedBytes(
                    expectedSHA256: expectedDigest, actualSHA256: actualDigest)
            else {
                packageVerified = false
                isQueueing = false
                statusMessage = "The package changed before queueing. Signing was blocked; reinspect the package."
                return
            }
            settingsStore.setSigningMode(selectedEngine)
            await downloadStore.startInstall(
                request,
                title: context.report.displayName,
                idempotencyKey: "quick-signing:\(context.report.bundleIdentifier):\(expectedDigest):\(selectedChannel.rawValue)",
                sourceProvenance: context.sourceProvenance)
            dismiss()
        }
    }
}
