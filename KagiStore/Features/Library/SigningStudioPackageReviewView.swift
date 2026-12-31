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
    @EnvironmentObject private var environment: AppEnvironment
    @State private var identityLabel = ""
    @State private var profileAssignments: [String: String] = [:]
    @State private var channel: InstallRequest.Channel?
    @State private var showQueueConfirmation = false
    @State private var packageMatchesInspection = false
    @State private var packageCheckMessage: String?
    @State private var isQueueing = false
    @State private var hasQueued = false
    @State private var identityPreferenceNotice: String?

    private var selectedIdentity: PKCS12Identity? {
        signingStore.identities.first { $0.stableReference == identityLabel }
    }

    private var deviceUDID: String? {
        InstallTargetResolver.storedDeviceUDID()
    }

    /// What can actually be delivered after signing, recomputed from current
    /// capability facts rather than assumed.
    private var targetPlan: InstallTargetPlan {
        InstallTargetResolver.plan(environment: environment)
    }

    /// Keeps the picker on a channel that can run. Only an unusable stored value
    /// is corrected, and the unavailable rows stay listed with their reason, so
    /// nothing is hidden or switched without explanation.
    private var resolvedChannel: InstallRequest.Channel {
        channel ?? targetPlan.availableChannels.first?.channel ?? .export
    }

    private func correctUnavailableChannel() {
        guard let channel,
            targetPlan.channels.first(where: { $0.channel == resolvedChannel })?.isAvailable != true
        else { return }
        // An unavailable explicit choice returns to Auto; it never silently
        // switches to a different delivery method.
        self.channel = nil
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
        let codeCMSVerified =
            !context.report.codeSignatureImages.isEmpty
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

    private struct EntitlementReviewRow: Identifiable {
        let key: String
        let requested: String
        let profileGrant: String
        let policyResult: String
        var id: String { key }
    }

    private var plannedTargetIdentifiers: [String] {
        (packageOptionsStore.installEdits ?? PackageEditOptions()).signingTargetIdentifiers(
            mainBundleIdentifier: context.report.bundleIdentifier,
            nestedBundleIdentifiers: context.report.extensionInventory.map(\.bundleIdentifier),
            nestedBundlePaths: Dictionary(
                context.report.extensionInventory.compactMap { item in
                    item.relativePath.map { (item.bundleIdentifier, $0) }
                }, uniquingKeysWith: { first, _ in first }))
    }

    private var targets: [BundleTarget] {
        let edits = packageOptionsStore.installEdits ?? PackageEditOptions()
        var seen = Set<String>()
        return plannedTargetIdentifiers.compactMap { identifier in
            guard seen.insert(identifier).inserted else { return nil }
            if identifier == mainBundleIdentifier {
                return BundleTarget(label: "Main app", bundleIdentifier: identifier)
            }
            let name =
                context.report.extensionInventory.first {
                    edits.resolvedNestedBundleIdentifier(
                        current: $0.bundleIdentifier, mainBundleIdentifier: context.report.bundleIdentifier) == identifier
                }?.name ?? identifier
            return BundleTarget(label: "Nested app · \(name)", bundleIdentifier: identifier)
        }
    }

    private var canQueue: Bool {
        guard !isQueueing, !hasQueued, packageMatchesInspection,
            let identity = selectedIdentity, identity.isValid(),
            selectedIdentityAssessment?.isUsable == true,
            SigningPreparationDiagnostics.hasExplicitAssignments(
                for: targets.map(\.bundleIdentifier), assignments: profileAssignments),
            Set(profileAssignments.keys) == Set(targets.map(\.bundleIdentifier)),
            Set(plannedTargetIdentifiers).count == plannedTargetIdentifiers.count,
            targetPlan.channels.first(where: { $0.channel == resolvedChannel })?.isAvailable == true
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
                Text(
                    "This route preserves the exact Library package and inspected SHA-256. Diagnostics are advisory; queueing invokes the same strict signing pipeline, including fresh certificate revocation checks, per-bundle profile authorization, entitlement validation, and staged output verification."
                )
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

            Section("Signing readiness") {
                Label(
                    readinessHeadline,
                    systemImage: readinessFindings.contains(where: { $0.severity == .blocking })
                        ? "xmark.octagon.fill" : "checkmark.shield"
                )
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(
                    readinessFindings.contains(where: { $0.severity == .blocking })
                        ? Theme.danger : Theme.success)
                Text(
                    "Readiness is a local preparation summary, not authorization. The signing pipeline rechecks the identity, every profile, entitlements, and final signatures before it can report success."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                if readinessFindings.isEmpty {
                    Label("No local readiness blockers found.", systemImage: "checkmark.circle")
                        .font(.footnote)
                        .foregroundStyle(Theme.success)
                } else {
                    ForEach(readinessFindings) { finding in
                        readinessRow(finding)
                    }
                }
                Text("Signing engine")
                    .font(.subheadline.weight(.semibold))
                LazyVGrid(
                    columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
                    spacing: 10
                ) {
                    ForEach(SigningBackendSelection.allCases, id: \.self) { selection in
                        let selected = settingsStore.configuration.signingMode == selection
                        Button {
                            settingsStore.setSigningMode(selection)
                        } label: {
                            VStack(alignment: .leading, spacing: 7) {
                                HStack(spacing: 5) {
                                    Text(selection.displayName)
                                        .font(.subheadline.weight(.semibold))
                                    Spacer(minLength: 2)
                                    if selected {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(Color.accentColor)
                                    }
                                }
                                Text(selection.summary)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.leading)
                                    .fixedSize(horizontal: false, vertical: true)
                                if selection == .auto {
                                    Text("RECOMMENDED · DEFAULT")
                                        .font(.system(size: 9, weight: .bold, design: .rounded))
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: 88, alignment: .leading)
                            .padding(10)
                            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 13))
                            .overlay {
                                RoundedRectangle(cornerRadius: 13)
                                    .strokeBorder(
                                        selected ? Color.accentColor : Color.secondary.opacity(0.2),
                                        lineWidth: selected ? 1.5 : 0.75)
                            }
                            .contentShape(RoundedRectangle(cornerRadius: 13))
                        }
                        .buttonStyle(.plain)
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier("signing.workspace.engine.\(selection.rawValue)")
                        .frame(minHeight: 44)
                    }
                }
                Toggle(
                    "Allow capability fallback before signing",
                    isOn: Binding(
                        get: { settingsStore.configuration.allowSigningFallback },
                        set: { settingsStore.setSigningFallbackAllowed($0) }))
                Text(
                    "Fallback is a pre-execution capability decision only. A signer that has started is never replaced after authorization, signing, or verification failure."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                LabeledContent("Pre-execution resolution", value: resolvedBackendSummary)
                NavigationLink("Open advanced signing controls") {
                    SigningModeView()
                }
                .font(.footnote)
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
                                Text(
                                    "\(identity.teamIdentifier ?? "Team ID unavailable") · SHA-256 \(identity.stableReference.prefix(10))…")
                            }
                            .tag(identity.stableReference)
                        }
                    }
                    if let selectedIdentity {
                        LabeledContent("Certificate", value: selectedIdentity.commonName ?? selectedIdentity.label)
                        LabeledContent("Team ID", value: selectedIdentity.teamIdentifier ?? "Unavailable")
                        LabeledContent(
                            "Validity", value: selectedIdentity.isValid() ? "Currently valid" : "Expired, not yet valid, or incomplete")
                        LabeledContent(
                            "Certificate/key association",
                            value: selectedIdentity.certificateKeyMatchVerified ? "Cryptographically matched" : "Not verified")
                        LabeledContent("Signing key", value: signingKeyDescription(selectedIdentity.signingKeyStatus))
                        if let selectedIdentityAssessment {
                            ForEach(selectedIdentityAssessment.findings) { finding in
                                VStack(alignment: .leading, spacing: 2) {
                                    Label(
                                        finding.message,
                                        systemImage: finding.severity == .blocking
                                            ? "xmark.octagon.fill" : "exclamationmark.triangle.fill"
                                    )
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
                            systemImage: "exclamationmark.triangle.fill"
                        )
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
                            let selectedProfile = signingStore.profiles.first(where: { $0.uuid == selectedUUID })
                        {
                            LabeledContent("Profile", value: selectedProfile.name)
                            LabeledContent("Profile UUID", value: selectedProfile.uuid)
                            LabeledContent(
                                "Profile signature",
                                value: selectedProfile.signatureVerified
                                    ? "CMS verified locally" : "Unverified")
                            LabeledContent(
                                "Authorized team(s)",
                                value: selectedProfile.teamIdentifiers.joined(separator: ", ").isEmpty
                                    ? "Unavailable" : selectedProfile.teamIdentifiers.joined(separator: ", "))
                            LabeledContent(
                                "Selected identity certificate listed",
                                value: selectedIdentity.map {
                                    selectedProfile.developerCertificates.contains($0.certificateDER) ? "Yes" : "No"
                                } ?? "Choose identity")
                            LabeledContent("App ID claim", value: selectedProfile.applicationIdentifier ?? "Missing")
                            LabeledContent("Expires", value: selectedProfile.expirationDate.formatted(date: .abbreviated, time: .omitted))
                            if let selectedAssessment = assessments.first(where: { $0.uuid == selectedUUID }) {
                                ForEach(selectedAssessment.blockers + selectedAssessment.warnings) { finding in
                                    diagnosticFindingRow(finding)
                                }
                            } else {
                                Label(
                                    "The selected profile is no longer available; choose a current profile.",
                                    systemImage: "xmark.octagon.fill"
                                )
                                .font(.caption)
                                .foregroundStyle(Theme.danger)
                            }
                            let entitlementRows = entitlementReviewRows(
                                for: target.bundleIdentifier, profile: selectedProfile,
                                assessment: assessments.first(where: { $0.uuid == selectedUUID }))
                            if !entitlementRows.isEmpty {
                                DisclosureGroup("Requested versus profile-granted entitlements (\(entitlementRows.count))") {
                                    ForEach(entitlementRows) { row in
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(
                                                isSensitiveEntitlementKey(row.key)
                                                    ? "[redacted sensitive entitlement key]" : row.key
                                            )
                                            .font(.caption.monospaced())
                                            LabeledContent("Requested", value: row.requested)
                                            LabeledContent("Profile claim", value: row.profileGrant)
                                            LabeledContent("Local policy comparison", value: row.policyResult)
                                                .foregroundStyle(
                                                    row.policyResult.hasPrefix("Denied")
                                                        || row.policyResult.hasPrefix("Not granted")
                                                        ? Theme.warning : .secondary)
                                        }
                                        .padding(.vertical, 3)
                                    }
                                    Text(
                                        "Profile claims are diagnostic inputs, not an authorization grant. Strict signing repeats value-level authorization and verifies the final signed entitlements."
                                    )
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                }
                            }
                        }
                        if candidates.isEmpty {
                            Text(
                                selectedIdentity == nil
                                    ? "Choose an identity to compare certificate membership, team and signing-key status."
                                    : "No profile currently passes all trust, validity, App ID, team, certificate, device and entitlement checks for this exact bundle."
                            )
                            .font(.caption)
                            .foregroundStyle(Theme.warning)
                            if !assessments.isEmpty {
                                DisclosureGroup(
                                    "Why the local profiles cannot be assigned (\(assessments.filter { !$0.isSelectable }.count))"
                                ) {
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
                ForEach(targets, id: \.bundleIdentifier) { target in
                    let sourceIdentifier =
                        target.bundleIdentifier == mainBundleIdentifier
                        ? context.report.bundleIdentifier
                        : context.report.extensionInventory.first {
                            (packageOptionsStore.installEdits ?? PackageEditOptions())
                                .resolvedNestedBundleIdentifier(
                                    current: $0.bundleIdentifier,
                                    mainBundleIdentifier: context.report.bundleIdentifier) == target.bundleIdentifier
                        }?.bundleIdentifier ?? target.bundleIdentifier
                    let observedKeys = Set(
                        context.report.codeSignatureImages
                            .filter { $0.codeDirectoryIdentifier == sourceIdentifier }
                            .flatMap(\.embeddedEntitlementKeys))
                    if !observedKeys.isEmpty {
                        DisclosureGroup("Observed source entitlement keys · \(target.label) (\(observedKeys.count))") {
                            let assigned = profileAssignments[target.bundleIdentifier]
                                .flatMap { uuid in signingStore.profiles.first { $0.uuid == uuid } }
                            ForEach(observedKeys.sorted(), id: \.self) { key in
                                let safeKey =
                                    isSensitiveEntitlementKey(key)
                                    ? "[redacted sensitive entitlement key]" : key
                                let hasClaim = assigned?.entitlements[key] != nil
                                LabeledContent {
                                    Text(
                                        assigned?.signatureVerified == true
                                            ? (hasClaim
                                                ? "Profile claim exists; value-level comparison still required"
                                                : "No matching profile claim")
                                            : "Profile authorization not established")
                                } label: {
                                    Text(safeKey)
                                }
                                .font(.caption)
                            }
                            Text(
                                "Only entitlement names are available from package diagnostics. This comparison does not establish that an existing embedded value is authorized."
                            )
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        }
                    }
                }
                Text(
                    "Each explicit UUID is revalidated against the package, selected identity, bundle identifier, team, entitlements, and device by the strict pipeline. A profile shown here is not a signing authorization."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Section("Delivery and package edits") {
                Picker("After signing", selection: $channel) {
                    Text("Automatic (recommended)")
                        .tag(Optional<InstallRequest.Channel>.none)
                    ForEach(targetPlan.channels) { option in
                        Text(
                            option.isAvailable
                                ? InstallTargetSelector.name(for: option.channel)
                                : "\(InstallTargetSelector.name(for: option.channel)) — unavailable"
                        )
                        .tag(Optional(option.channel))
                        .disabled(!option.isAvailable)
                    }
                }
                .onAppear(perform: correctUnavailableChannel)
                Text(
                    "Automatic selects the first currently available route. Export creates a signed artifact; OTA records only that iOS accepted the handoff URL. Neither is device-installation confirmation. Tunnel delivery needs an authenticated device session, which this build does not ship."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                if let option = targetPlan.channels.first(where: { $0.channel == resolvedChannel }),
                    let unavailability = option.unavailability
                {
                    Text(unavailability)
                        .font(.caption)
                        .foregroundStyle(Theme.warning)
                }
                ForEach(targetPlan.channels.filter { !$0.isAvailable }) { option in
                    Label(
                        "\(InstallTargetSelector.name(for: option.channel)): \(option.unavailability ?? "")",
                        systemImage: "xmark.circle"
                    )
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
                NavigationLink("Review package edits and injections") {
                    PackageOptionsSheet()
                        .kagiEnvironment()
                }
            }

            Section {
                Button {
                    showQueueConfirmation = true
                } label: {
                    Label(
                        hasQueued ? "Queued for signing" : isQueueing ? "Verifying and queueing…" : "Queue reviewed package for signing",
                        systemImage: hasQueued ? "checkmark.circle.fill" : "signature"
                    )
                    .frame(maxWidth: .infinity)
                }
                .disabled(!canQueue)
                Text(
                    "This is an explicit queue action. Nothing is automatically signed when diagnostics are opened or when a profile is selected."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Signing Studio")
        .navigationBarTitleDisplayMode(.inline)
        .disabled(isQueueing || hasQueued)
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
        .onChange(of: targets.map(\.bundleIdentifier)) { _, current in
            profileAssignments = profileAssignments.filter { current.contains($0.key) }
        }
        .confirmationDialog(
            "Queue \(context.report.displayName) for signing?",
            isPresented: $showQueueConfirmation,
            titleVisibility: .visible
        ) {
            Button("Queue for \(deliveryLabel)") { queueReviewedPackage() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "The package will remain unchanged. Signing may fail closed if current identity, profile, entitlement, device, certificate, or output-verification checks do not pass."
            )
        }
    }

    private var readinessHeadline: String {
        let blockers = readinessFindings.filter { $0.severity == .blocking }.count
        if blockers > 0 { return "Blocked · \(blockers) item(s) need attention" }
        if !readinessFindings.isEmpty { return "Review · \(readinessFindings.count) advisory item(s)" }
        return "Ready for explicit queue review"
    }

    private var resolvedBackendSummary: String {
        var required = SigningCapabilities.baseline
        if packageOptionsStore.installEdits?.isEmpty == false { required.insert(.metadataEdits) }
        if !packageOptionsStore.injections.isEmpty { required.insert(.tweakInjection) }
        let configuration = SigningConfiguration(
            selection: settingsStore.configuration.signingMode,
            allowFallback: settingsStore.configuration.allowSigningFallback,
            verifyAfterSigning: true)
        if configuration.selection == .auto {
            let plan = AutoSigningPlan.plan(
                for: .init(
                    hasPayloads: !packageOptionsStore.injections.isEmpty,
                    hasNestedTargets: plannedTargetIdentifiers.count > 1),
                required: required)
            return "Auto → \(plan.backend.displayName) · \(plan.reasons.joined(separator: " "))"
        }
        do {
            let signer = try SignerSelector().select(required: required, configuration: configuration)
            let engine =
                signer.id == .core
                ? "Core advanced plan → Core staged signing executor"
                : signer.displayName
            return "\(signer.displayName) selected before execution · \(engine)"
        } catch {
            return "No compatible signer · \(error.localizedDescription)"
        }
    }

    private var readinessFindings: [SigningReadinessFinding] {
        var findings: [SigningReadinessFinding] = []
        if !packageMatchesInspection {
            findings.append(
                SigningReadinessFinding(
                    code: .packageIntegrityFailure,
                    severity: .blocking,
                    context: "\(context.packageURL.lastPathComponent)",
                    message: packageCheckMessage ?? "The package bytes have not passed the retained-digest check.",
                    recovery: "Wait for the package check or reopen the retained Library package to inspect it again.",
                    destination: nil))
        }
        if !context.integrity.archiveMembersVerified
            || context.integrity.status == .blocked || context.integrity.status == .unavailable
        {
            for finding in context.integrity.findings {
                findings.append(
                    SigningReadinessFinding(
                        code: .packageIntegrityFailure,
                        severity: .blocking,
                        context: context.packageURL.lastPathComponent,
                        message: finding.message,
                        recovery: finding.remediation,
                        destination: nil))
            }
            if context.integrity.findings.isEmpty {
                findings.append(
                    SigningReadinessFinding(
                        code: .packageIntegrityFailure, severity: .blocking,
                        context: context.packageURL.lastPathComponent,
                        message: "Full archive-member integrity was not established.",
                        recovery: "Return to package diagnostics and complete archive verification.",
                        destination: nil))
            }
        } else if context.integrity.status == .warnings {
            for finding in context.integrity.warnings {
                findings.append(
                    SigningReadinessFinding(
                        code: .packageIntegrityFailure, severity: .warning,
                        context: context.packageURL.lastPathComponent,
                        message: finding.message, recovery: finding.remediation, destination: nil))
            }
        }

        if let selectedIdentity {
            if let assessment = selectedIdentityAssessment {
                for item in assessment.findings {
                    findings.append(
                        SigningReadinessFinding(
                            code: .invalidIdentity,
                            severity: item.severity,
                            context: selectedIdentity.label,
                            message: item.message,
                            recovery: item.recovery,
                            destination: .certificates))
                }
            }
        } else {
            findings.append(
                SigningReadinessFinding(
                    code: signingStore.identities.isEmpty ? .missingIdentity : .invalidIdentity,
                    severity: .blocking,
                    context: "Signing identity",
                    message: signingStore.identities.isEmpty
                        ? "No signing identity is available."
                        : "Choose a signing identity explicitly.",
                    recovery: "Import or review identities in Profile → Certificates, then select one here.",
                    destination: .certificates))
        }

        let invalidTargets = plannedTargetIdentifiers.filter { !BundleIdentifierPolicy.isValid($0) }
        if !invalidTargets.isEmpty {
            findings.append(
                SigningReadinessFinding(
                    code: .bundleIdentifierMismatch, severity: .blocking,
                    context: context.report.bundleIdentifier,
                    message: "The edited app or nested bundle identifier is invalid.",
                    recovery: "Use a valid reverse-DNS identifier without empty labels or wildcards.",
                    destination: .packageOptions))
        }
        if Set(plannedTargetIdentifiers).count != plannedTargetIdentifiers.count {
            findings.append(
                SigningReadinessFinding(
                    code: .bundleIdentifierMismatch, severity: .blocking,
                    context: context.report.bundleIdentifier,
                    message: "The edited main and nested bundle identifiers are not unique.",
                    recovery: "Choose a unique main bundle identifier or remove the conflicting nested target.",
                    destination: .packageOptions))
        }
        for target in targets {
            guard let selectedUUID = profileAssignments[target.bundleIdentifier] else {
                findings.append(
                    SigningReadinessDiagnostics.missingAssignment(
                        context: "\(target.label) · \(target.bundleIdentifier)",
                        nested: target.bundleIdentifier != mainBundleIdentifier))
                continue
            }
            guard let selectedProfile = signingStore.profiles.first(where: { $0.uuid == selectedUUID }) else {
                findings.append(
                    SigningReadinessFinding(
                        code: target.bundleIdentifier == mainBundleIdentifier
                            ? .invalidOrUnverifiedProfile : .nestedProfileAssignmentFailure,
                        severity: .blocking,
                        context: "\(target.label) · \(target.bundleIdentifier)",
                        message: "The assigned profile is no longer available.",
                        recovery: "Select a currently imported profile for this exact bundle.",
                        destination: .certificates))
                continue
            }
            guard
                let assessment = profileAssessments(for: target.bundleIdentifier)
                    .first(where: { $0.uuid == selectedUUID })
            else {
                findings.append(
                    SigningReadinessFinding(
                        code: .nestedProfileAssignmentFailure,
                        severity: .blocking,
                        context: "\(target.label) · \(target.bundleIdentifier)",
                        message: "The assigned profile cannot be used for this target (it may already be assigned to the main app).",
                        recovery: "Assign a distinct, verified profile that covers this exact nested bundle.",
                        destination: .certificates))
                continue
            }
            for issue in assessment.blockers {
                findings.append(
                    SigningReadinessDiagnostics.profileFailure(
                        context: "\(target.label) · \(target.bundleIdentifier)",
                        message: issue.message, recovery: issue.recovery,
                        nested: target.bundleIdentifier != mainBundleIdentifier))
            }
            for issue in assessment.warnings {
                findings.append(
                    SigningReadinessFinding(
                        code: .invalidOrUnverifiedProfile,
                        severity: .warning,
                        context: "\(target.label) · \(target.bundleIdentifier)",
                        message: issue.message, recovery: issue.recovery, destination: .certificates))
            }
        }

        for issue in context.report.structuralFindings {
            findings.append(
                SigningReadinessFinding(
                    code: .unsupportedBundleLayout,
                    severity: .blocking,
                    context: context.report.bundleIdentifier,
                    message: issue.message,
                    recovery: "Repair or recreate the IPA package, then run package diagnostics again.",
                    destination: nil))
        }
        if let signatureError = context.report.signatureInspectionError {
            findings.append(
                SigningReadinessFinding(
                    code: .invalidMachOStructure, severity: .warning,
                    context: context.report.bundleIdentifier,
                    message: signatureError,
                    recovery: "The signing pipeline will parse and validate each supported Mach-O image before accepting output.",
                    destination: nil))
        }
        for issue in context.report.compatibilityFindings {
            let id = issue.id.lowercased()
            let code: SigningReadinessCode
            if id.contains("architecture") || id.contains("fat-slice") {
                code = .unsupportedArchitecture
            } else if id.contains("bundle") || id.contains("layout") || id.contains("nested") {
                code = .unsupportedBundleLayout
            } else if id.contains("signature") || id.contains("macho") || id.contains("image") {
                code = .invalidMachOStructure
            } else {
                continue
            }
            findings.append(
                SigningReadinessFinding(
                    code: code,
                    severity: issue.severity == .actionRequired ? .blocking : .warning,
                    context: issue.component,
                    message: issue.message,
                    recovery: issue.recommendation,
                    destination: nil))
        }

        var required = SigningCapabilities.baseline
        if packageOptionsStore.installEdits?.isEmpty == false { required.insert(.metadataEdits) }
        if !packageOptionsStore.injections.isEmpty { required.insert(.tweakInjection) }
        do {
            _ = try SignerSelector().select(
                required: required,
                configuration: SigningConfiguration(
                    selection: settingsStore.configuration.signingMode,
                    allowFallback: settingsStore.configuration.allowSigningFallback,
                    verifyAfterSigning: true))
        } catch {
            findings.append(
                SigningReadinessFinding(
                    code: .insufficientSigningCapability,
                    severity: .blocking,
                    context: context.report.bundleIdentifier,
                    message: error.localizedDescription,
                    recovery: "Choose a compatible backend or remove unsupported package edits/injections.",
                    destination: .signingSettings))
        }
        return findings
    }

    @ViewBuilder
    private func readinessRow(_ finding: SigningReadinessFinding) -> some View {
        let content = VStack(alignment: .leading, spacing: 3) {
            Label(
                "\(readinessTitle(finding.code)) · \(finding.context)",
                systemImage: finding.severity == .blocking ? "xmark.octagon.fill" : "exclamationmark.triangle.fill"
            )
            .font(.footnote.weight(.medium))
            .foregroundStyle(finding.severity == .blocking ? Theme.danger : Theme.warning)
            Text(finding.message).font(.caption)
            Text(finding.recovery).font(.caption2).foregroundStyle(.secondary)
        }
        switch finding.destination {
        case .some(.certificates):
            NavigationLink {
                CertificatesView().kagiEnvironment()
            } label: {
                content
            }
        case .some(.signingSettings):
            NavigationLink {
                SigningModeView().kagiEnvironment()
            } label: {
                content
            }
        case .some(.packageOptions):
            NavigationLink {
                PackageOptionsSheet().kagiEnvironment()
            } label: {
                content
            }
        case nil:
            content
        }
    }

    private func readinessTitle(_ code: SigningReadinessCode) -> String {
        switch code {
        case .missingIdentity: "Missing signing identity"
        case .invalidIdentity: "Invalid signing identity"
        case .missingProfile: "Missing provisioning profile"
        case .invalidOrUnverifiedProfile: "Invalid or unverified profile"
        case .teamIdentifierMismatch: "Team identifier mismatch"
        case .bundleIdentifierMismatch: "Bundle identifier mismatch"
        case .nestedProfileAssignmentFailure: "Nested profile assignment failure"
        case .unauthorizedEntitlement: "Unauthorized entitlement request"
        case .unsupportedArchitecture: "Unsupported executable architecture"
        case .unsupportedBundleLayout: "Unsupported bundle layout"
        case .invalidMachOStructure: "Invalid or unverified Mach-O structure"
        case .insufficientSigningCapability: "Insufficient signing capability"
        case .packageIntegrityFailure: "Package integrity failure"
        case .signingCancelled: "Signing cancelled"
        case .finalVerificationFailure: "Final verification failure"
        case .ready: "Ready"
        }
    }

    private func entitlementReviewRows(
        for bundleIdentifier: String,
        profile: ProvisioningProfile,
        assessment: SigningProfileCandidateAssessment?
    ) -> [EntitlementReviewRow] {
        var requests = packageOptionsStore.installEntitlementOverrides
        let appGroups = packageOptionsStore.installAppGroups ?? []
        if !appGroups.isEmpty {
            requests["com.apple.security.application-groups"] = appGroups.sorted()
        }
        return requests.keys.sorted().compactMap { key in
            guard let requestedValue = requests[key] else { return nil }
            let profileValue = profile.entitlements[key]
            let sensitive = isSensitiveEntitlementKey(key)
            let requestedText = sensitive ? "[redacted]" : entitlementValueDescription(requestedValue, key: key)
            let grantText =
                sensitive
                ? (profileValue == nil ? "Not granted" : "[redacted]")
                : profileValue.map { entitlementValueDescription($0, key: key) } ?? "Not granted"
            let policyResult: String
            guard profile.signatureVerified, profile.isValid(),
                profile.covers(bundleIdentifier: bundleIdentifier), assessment != nil
            else {
                policyResult = "Not evaluated — profile authorization is not established locally"
                return EntitlementReviewRow(
                    key: key, requested: requestedText,
                    profileGrant: grantText, policyResult: policyResult)
            }
            do {
                let resolved = try EntitlementsPolicy.resolve(
                    profile: profile,
                    bundleIdentifier: bundleIdentifier,
                    requested: [key: requestedValue],
                    appGroups: key == "com.apple.security.application-groups"
                        ? packageOptionsStore.installAppGroups : nil)
                if let effective = resolved[key] {
                    let rendered = sensitive ? "[redacted]" : entitlementValueDescription(effective, key: key)
                    policyResult = "Locally permitted · effective value \(rendered); strict signing still rechecks"
                } else {
                    policyResult = "Denied · request did not produce an authorized value"
                }
            } catch {
                policyResult = "Denied · requested value exceeds or cannot be compared to the profile grant"
            }
            return EntitlementReviewRow(
                key: key, requested: requestedText,
                profileGrant: grantText, policyResult: policyResult)
        }
    }

    private func isSensitiveEntitlementKey(_ key: String) -> Bool {
        ["password", "token", "secret", "private", "credential", "cookie"].contains {
            key.lowercased().contains($0)
        }
    }

    private func entitlementValueDescription(_ value: Any, key: String) -> String {
        if isSensitiveEntitlementKey(key) { return "[redacted]" }
        if let string = value as? String {
            if string.lowercased().hasPrefix("http://") || string.lowercased().hasPrefix("https://") {
                return "[URL value redacted]"
            }
            if looksLikeCredential(string) { return "[redacted credential-like value]" }
            return "“\(string.prefix(120))”"
        }
        if let strings = value as? [String] {
            let visible = strings.prefix(8).map { item in
                looksLikeCredential(item) ? "[redacted]" : item
            }
            return "[" + visible.joined(separator: ", ") + (strings.count > 8 ? ", …]" : "]")
        }
        if let number = value as? NSNumber { return number.stringValue }
        if let dictionary = value as? [String: Any] {
            return "Dictionary · \(dictionary.keys.sorted().prefix(8).joined(separator: ", "))"
        }
        return String(describing: type(of: value))
    }

    private func looksLikeCredential(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowercased = trimmed.lowercased()
        if ["bearer ", "token=", "password=", "secret=", "authorization="].contains(where: { lowercased.contains($0) }) {
            return true
        }
        guard trimmed.count >= 32 else { return false }
        return trimmed.range(
            of: "^[A-Za-z0-9_+./=-]{32,}$",
            options: .regularExpression) != nil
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
        switch resolvedChannel {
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
                    ? "xmark.octagon.fill" : "exclamationmark.triangle.fill"
            )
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
                        for target in targets
                        where target.bundleIdentifier != mainBundleIdentifier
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
                packageCheckMessage =
                    "The retained package is missing or has changed since inspection. Signing is blocked; reopen the package in Library to reinspect it."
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
        let selectedChannel = resolvedChannel
        let expectedDigest = context.packageDigest
        let selectedAssignments = profileAssignments
        let request = SigningStudioRequestBuilder.makeRequest(
            context: context,
            identityReference: identity.stableReference,
            profileAssignments: selectedAssignments,
            channel: selectedChannel,
            workspaceDirectory: workspace,
            deviceUDID: InstallTargetResolver.storedDeviceUDID(),
            edits: packageOptionsStore.installEdits,
            injections: packageOptionsStore.injections(forBundleIdentifier: context.report.bundleIdentifier),
            injectionOptions: packageOptionsStore.injectionOptions,
            appGroups: packageOptionsStore.installAppGroups,
            entitlementOverrides: packageOptionsStore.installEntitlementOverrides)
        isQueueing = true
        Task {
            let actualDigest = await Task.detached(priority: .userInitiated) {
                try? InstallPipeline.artifactSHA256(at: packageURL)
            }.value
            guard let actualDigest,
                SigningPreparationDiagnostics.matchesInspectedBytes(
                    expectedSHA256: expectedDigest, actualSHA256: actualDigest)
            else {
                isQueueing = false
                packageMatchesInspection = false
                packageCheckMessage =
                    "The retained package changed before queueing. Signing is blocked; reopen the package in Library to reinspect it."
                return
            }
            await downloadStore.startInstall(
                request,
                title: context.report.displayName,
                idempotencyKey: "library-preparation:\(context.report.bundleIdentifier):\(expectedDigest):\(selectedChannel.rawValue)",
                sourceProvenance: context.sourceProvenance)
            isQueueing = false
            hasQueued = true
        }
    }
}
