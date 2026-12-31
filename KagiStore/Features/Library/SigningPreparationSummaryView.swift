//
//  SigningPreparationSummaryView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import CryptoKit
import KagiStoreKit

/// Read-only package diagnostics plus a contextual route into the existing
/// Signing Studio. Findings are advisory and never enable signing by themselves.
struct SigningPreparationSummaryView: View {
    let packageURL: URL
    let expectedBundleIdentifier: String
    let sourceOrigin: LibraryEntry.Origin
    var sourceProvenance: LibraryEntry.SourceProvenance? = nil

    @EnvironmentObject private var signingStore: SigningStore
    @State private var report: IPAInspectionReport?
    @State private var integrity: IPAPackageIntegrityValidator.Result?
    @State private var isInspecting = false
    @State private var showingQuickSigning = false
    @State private var errorMessage: String?

    private var context: SigningStudioPackageContext? {
        guard let report, let integrity,
            report.bundleIdentifier == expectedBundleIdentifier,
            integrity.archiveMembersVerified,
            integrity.status != .blocked, integrity.status != .unavailable
        else { return nil }
        return SigningStudioPackageContext(
            packageURL: packageURL, report: report, integrity: integrity,
            sourceOrigin: sourceOrigin, sourceProvenance: sourceProvenance)
    }

    var body: some View {
        List {
            Section {
                Label("Advisory only", systemImage: "info.shield")
                    .font(.subheadline.weight(.semibold))
                Text(
                    "These inspection and local-profile comparisons do not authorize signing. Signing Studio and the strict signing pipeline revalidate the selected identity, every bundle profile, entitlements, and output signatures."
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
                LabeledContent("Final signing verification", value: SigningDiagnosticState.notChecked.title)
            }

            if let integrity {
                Section("Package Integrity") {
                    Label(
                        "\(integrity.status.rawValue.capitalized) · full archive members \(integrity.archiveMembersVerified ? "verified" : "not verified")",
                        systemImage: integrity.status == .valid ? "checkmark.shield" : "exclamationmark.shield"
                    )
                    .foregroundStyle(integrity.status == .valid ? Theme.success : Theme.warning)
                    ForEach(integrity.findings) { finding in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(finding.message).font(.footnote)
                            Text(finding.remediation).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Text(
                        "This integrity result is diagnostic; it does not authorize signing. Strict eligibility and CMS/trust checks still run at signing time."
                    )
                    .font(.caption).foregroundStyle(.secondary)
                }
            }

            if isInspecting {
                Section {
                    HStack {
                        ProgressView(); Text("Inspecting retained package…")
                    }
                }
            } else if let errorMessage {
                Section("Inspection unavailable") {
                    Text(errorMessage).font(.footnote).foregroundStyle(Theme.warning)
                    Button("Retry inspection") { Task { await loadReport() } }
                }
            } else if let report {
                // The pre-install guard sits first: a package that cannot be
                // installed here should say so before its details are read.
                InstallReadinessSection(report: report)
                mainAppSection(report)
                ForEach(report.extensionInventory, id: \.bundleIdentifier) { appExtension in
                    extensionSection(appExtension, report: report)
                }
                Section("Package identity") {
                    LabeledContent("Filename", value: report.fileName)
                    LabeledContent("Library source", value: sourceLabel(sourceOrigin))
                    if let sourceProvenance {
                        LabeledContent("Feed ID", value: sourceProvenance.feedID.absoluteString)
                        LabeledContent("Feed app", value: sourceProvenance.appRecordID)
                        LabeledContent("Feed version", value: sourceProvenance.version)
                        LabeledContent("Selected feed link", value: sourceProvenance.linkID)
                    }
                    LabeledContent("SHA-256", value: report.packageSHA256)
                        .textSelection(.enabled)
                    Text(
                        "Signing Studio passes this digest with the original Library URL. If the bytes change before signing, the pipeline rejects the stale inspection context."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Section {
                    if let context {
                        Button {
                            showingQuickSigning = true
                        } label: {
                            Label("Quick Signing", systemImage: "bolt.horizontal.circle")
                        }
                        .accessibilityIdentifier("signing.quick.open")
                        NavigationLink {
                            SigningStudioPackageReviewView(context: context)
                                .kagiEnvironment()
                        } label: {
                            Label("Open Full Signing Workspace", systemImage: "signature")
                        }
                    } else {
                        Label("Package identity must be verified before opening Signing Studio", systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .foregroundStyle(Theme.warning)
                    }
                    Text(
                        "Review the identity, per-bundle profile assignments, delivery, and package edits before you explicitly queue signing."
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
            }
        }
        .sheet(isPresented: $showingQuickSigning) {
            if let context {
                QuickSigningSheet(context: context)
                    .kagiEnvironment()
            }
        }
        .navigationTitle("Signing Preparation")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: packageURL) { await loadReport() }
    }

    private func mainAppSection(_ report: IPAInspectionReport) -> some View {
        Section("Main app · \(report.displayName)") {
            LabeledContent("Bundle identifier", value: report.bundleIdentifier)
            LabeledContent("Version / build", value: "\(report.version) / \(report.build)")
            LabeledContent("Minimum iOS", value: report.minimumOSVersion ?? "Unknown")
            LabeledContent(
                "Architecture",
                value: report.architectures.joined(separator: ", ").isEmpty
                    ? "Unknown" : report.architectures.joined(separator: ", "))
            if let profile = report.embeddedProfile {
                LabeledContent("Embedded profile", value: profile.name)
                LabeledContent("Embedded profile CMS", value: profile.signatureVerified ? "Verified" : "Unverified")
                LabeledContent("Embedded profile coverage", value: profile.coversMainBundle ? "Covers main app" : "Does not cover main app")
                LabeledContent(
                    "Profile Team IDs",
                    value: profile.teamIdentifiers.joined(separator: ", ").isEmpty
                        ? "Missing" : profile.teamIdentifiers.joined(separator: ", "))
                LabeledContent("Profile expires", value: profile.expirationDate.formatted(date: .abbreviated, time: .omitted))
                LabeledContent("Local certificate candidates", value: "\(authorizedIdentityCount(in: profile))")
            } else {
                Label("No unique parseable embedded app profile", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(Theme.warning)
            }
            if !report.entitlementDifferenceKeys.isEmpty {
                findingList("Entitlement differences", keys: report.entitlementDifferenceKeys)
            }
            if !report.unsupportedEntitlementKeys.isEmpty {
                findingList("Entitlement comparisons needing review", keys: report.unsupportedEntitlementKeys)
            }
            let mainImages = report.codeSignatureImages.filter {
                $0.codeDirectoryIdentifier == report.bundleIdentifier
            }
            if mainImages.isEmpty {
                signatureSummary(nil, title: "Main-app signature")
            } else {
                ForEach(mainImages) { image in
                    signatureSummary(image, title: signatureTitle(image, prefix: "Main-app signature"))
                }
            }
            let mainFindings = report.compatibilityFindings.filter {
                $0.id.hasPrefix("main-") || $0.id.hasPrefix("signature-")
                    || $0.id.hasPrefix("fat-slice-")
            }
            compatibilityFindings(mainFindings)
            localProfileCandidates(for: report.bundleIdentifier)
        }
    }

    private func extensionSection(
        _ appExtension: AppBundleInfo.Extension,
        report: IPAInspectionReport
    ) -> some View {
        Section("Nested app · \(appExtension.name)") {
            LabeledContent("Bundle identifier", value: appExtension.bundleIdentifier)
            LabeledContent("Version", value: appExtension.versionString ?? "Unknown")
            LabeledContent("Minimum iOS", value: appExtension.minimumOSVersion ?? "Unknown")
            LabeledContent("Architecture", value: appExtension.architectures?.joined(separator: ", ") ?? "Unknown")
            let extensionImages = report.codeSignatureImages.filter {
                $0.codeDirectoryIdentifier == appExtension.bundleIdentifier
            }
            if extensionImages.isEmpty {
                signatureSummary(nil, title: "Nested app signature")
            } else {
                ForEach(extensionImages) { image in
                    signatureSummary(image, title: signatureTitle(image, prefix: "Nested app signature"))
                    if !image.missingProfileGrantKeys.isEmpty {
                        findingList("Missing entitlement grants", keys: image.missingProfileGrantKeys)
                    }
                    if !image.mismatchedProfileGrantKeys.isEmpty {
                        findingList("Mismatched entitlement grants", keys: image.mismatchedProfileGrantKeys)
                    }
                    if !image.unsupportedProfileGrantKeys.isEmpty {
                        findingList("Unsupported entitlement comparisons", keys: image.unsupportedProfileGrantKeys)
                    }
                    if let signerHash = image.actualSignerSHA256 {
                        LabeledContent("Actual signer SHA-256", value: signerHash)
                            .textSelection(.enabled)
                    }
                    LabeledContent("Signer listed in profile", value: evidenceText(image.signerCertificateListedInProfile))
                    LabeledContent("CodeDirectory Team ID match", value: evidenceText(image.profileTeamMatchesCodeDirectoryTeam))
                    LabeledContent("Profile coverage of signed identifier", value: evidenceText(image.profileCoversCodeDirectoryIdentifier))
                }
            }
            let findings = report.compatibilityFindings.filter {
                $0.id.contains(appExtension.bundleIdentifier)
            }
            compatibilityFindings(findings)
            localProfileCandidates(for: appExtension.bundleIdentifier)
        }
    }

    @ViewBuilder
    private func localProfileCandidates(for bundleIdentifier: String) -> some View {
        let identity = signingStore.preferredIdentity
        let identityAssessment = identity.flatMap { selected in
            SigningPreparationDiagnostics.assessIdentities(
                SigningPreparationDiagnostics.identityInputs(signingStore.identities)
            )
            .first { $0.id == selected.stableReference }
        }
        let assessments = SigningPreparationDiagnostics.assessProfiles(
            for: bundleIdentifier,
            profiles: signingStore.profiles,
            identityTeam: identity?.teamIdentifier,
            identityCertificateDER: identity?.certificateDER,
            identityIsUsable: identityAssessment?.isUsable,
            deviceUDID: InstallTargetResolver.storedDeviceUDID())
        if assessments.isEmpty {
            Label("No imported profiles to compare with this bundle", systemImage: "minus.circle")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } else {
            DisclosureGroup("Local profile comparison · \(assessments.filter(\.isSelectable).count) eligible candidate(s)") {
                ForEach(assessments) { assessment in
                    VStack(alignment: .leading, spacing: 5) {
                        Text("\(assessment.name) · \(assessment.bundleIdentifier)")
                            .font(.subheadline.weight(.medium))
                        Label(
                            assessment.state.title,
                            systemImage: assessment.state == .blocked
                                ? "xmark.octagon.fill" : "exclamationmark.triangle.fill"
                        )
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(assessment.state == .blocked ? Theme.danger : Theme.warning)
                        ForEach(assessment.blockers + assessment.warnings) { finding in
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
                        if assessment.isSelectable {
                            Label("No local compatibility blocker found; OCSP is still checked by signing.", systemImage: "checkmark.seal")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 3)
                }
                Text(
                    "All profile claims are advisory here. Signing still authenticates and revalidates the selected profile, device, certificate, every extension assignment and final signed entitlements."
                )
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func signatureSummary(
        _ image: CodeSignatureImageReport?,
        title: String
    ) -> some View {
        if let image {
            LabeledContent(title, value: signatureState(image))
            LabeledContent("Page hashes", value: evidenceText(image.pageHashesVerified))
            LabeledContent("CMS signature", value: evidenceText(image.cmsSignatureVerified))
            LabeledContent("CMS-to-CodeDirectory binding", value: evidenceText(image.cmsToCodeDirectoryBindingVerified))
            LabeledContent("Certificate chain trust", value: evidenceText(image.certificateChainTrusted))
            LabeledContent("Provisioning-profile authentication", value: evidenceText(image.provisioningProfileAuthenticated))
            LabeledContent("Signer identity match", value: evidenceText(image.signerIdentityMatched))
            LabeledContent("Revocation established", value: evidenceText(image.revocationStatusEstablished))
            if let signer = image.actualSignerCommonName {
                LabeledContent("Actual signer", value: signer)
            }
        } else {
            LabeledContent(title, value: "Unverified / no image result")
        }
    }

    private func signatureTitle(_ image: CodeSignatureImageReport, prefix: String) -> String {
        let slice = image.sliceIndex.map { " · slice \($0)" } ?? ""
        return "\(prefix) · \(image.imagePath)\(slice)"
    }

    private func sourceLabel(_ origin: LibraryEntry.Origin) -> String {
        switch origin {
        case .source(let url):
            return url.host ?? "Source feed"
        case .file:
            return "Files or share import"
        case .link:
            return "Link / OTA import"
        }
    }

    private func signatureState(_ image: CodeSignatureImageReport) -> String {
        if image.structureDetected == false { return "Missing signature structure" }
        if image.pageHashesVerified == false || image.cmsSignatureVerified == false
            || image.cmsToCodeDirectoryBindingVerified == false
        {
            return "Failed integrity check"
        }
        if image.structureDetected == true && image.pageHashesVerified == true
            && image.cmsSignatureVerified == true
            && image.cmsToCodeDirectoryBindingVerified == true
        {
            return "Supported checks passed; Apple-wide trust not implied"
        }
        return "Partial / unverified"
    }

    private func evidenceText(_ value: Bool?) -> String {
        guard let value else { return "Unknown / not established" }
        return value ? "Verified / matched" : "Failed / mismatched"
    }

    @ViewBuilder
    private func compatibilityFindings(
        _ findings: [IPAInspectionReport.CompatibilityFinding]
    ) -> some View {
        if !findings.isEmpty {
            DisclosureGroup("Package compatibility findings · \(findings.count)") {
                ForEach(findings) { finding in
                    VStack(alignment: .leading, spacing: 3) {
                        Label(
                            finding.message,
                            systemImage: finding.severity == .actionRequired
                                ? "exclamationmark.triangle.fill" : "info.circle"
                        )
                        .font(.footnote.weight(.medium))
                        Text("\(finding.component): \(finding.evidence)")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                        Text(finding.recommendation)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    private func findingList(_ title: String, keys: [String]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            ForEach(keys, id: \.self) { Text($0).font(.caption2.monospaced()) }
        }
    }

    private func authorizedIdentityCount(
        in profile: IPAInspectionReport.ProfileSummary
    ) -> Int {
        guard profile.signatureVerified, profile.coversMainBundle,
            profile.expirationDate > Date(),
            profile.creationDate.map({ $0 <= Date() }) ?? true
        else { return 0 }
        return signingStore.identities.filter { identity in
            guard identity.isValid(), let team = identity.teamIdentifier,
                profile.teamIdentifiers.contains(team)
            else { return false }
            let digest = SHA256.hash(data: identity.certificateDER)
                .map { String(format: "%02x", $0) }.joined()
            return profile.developerCertificateSHA256.contains(digest)
        }.count
    }

    private func loadReport() async {
        guard !isInspecting else { return }
        isInspecting = true
        errorMessage = nil
        defer { isInspecting = false }
        do {
            let validated = await IPAPackageIntegrityValidator().validateInBackground(packageURL)
            integrity = validated
            guard let inspected = validated.inspection,
                inspected.bundleIdentifier == expectedBundleIdentifier
            else {
                let details = validated.findings.map(\.message).joined(separator: " ")
                throw IPAInspectionService.InspectionError.unreadableArchive(
                    details.isEmpty
                        ? "The retained package bundle identifier no longer matches this Library entry."
                        : details)
            }
            report = inspected
        } catch {
            report = nil
            errorMessage = error.localizedDescription
        }
    }
}
