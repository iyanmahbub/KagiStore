//
//  IPAInspectionView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import CryptoKit
import UniformTypeIdentifiers
import KagiStoreKit

/// Batch IPA/TIPA inspection backed by the shared bounded archive reader,
/// package inspector, and signing preflight. Deep archive checks extract only
/// into the private durable workspace; selected packages are never modified,
/// signed, or installed by this view.
struct IPAInspectionView: View {
    @EnvironmentObject private var signingStore: SigningStore
    @EnvironmentObject private var environment: AppEnvironment
    @State private var reports: [IPAInspectionReport] = []
    @State private var importingDigest: String?
    @State private var importedDigests: Set<String> = []
    @State private var packageURLsByDigest: [String: URL] = [:]
    @State private var manifestsByDigest: [String: PackageManifest] = [:]
    @State private var healthByDigest: [String: PackageHealthReport] = [:]
    @State private var batchResults: [PackageBatchValidationService.ItemResult] = []
    @State private var batchProgress: (completed: Int, total: Int)?
    @State private var batchTask: Task<Void, Never>?
    @State private var inspectionTask: Task<Void, Never>?
    @State private var packageComparison: PackageComparison?
    @State private var comparisonError: String?
    @State private var scopedURLs: Set<URL> = []
    @State private var validatingDigest: String?
    @State private var failures: [(name: String, reason: String)] = []
    @State private var isImporting = false
    @State private var isInspecting = false
    @State private var errorMessage: String?
    private let initialPackageURL: URL?
    @State private var didInspectInitialURL = false

    init(packageURL: URL? = nil) {
        self.initialPackageURL = packageURL
    }

    var body: some View {
        List {
            DurableExtractionSessionsSection()
            Section {
                Button {
                    isImporting = true
                } label: {
                    Label("Choose IPA/TIPA packages", systemImage: "doc.viewfinder")
                }
                .disabled(isInspecting || validatingDigest != nil || batchTask != nil)
                if !reports.isEmpty {
                    Button {
                        validateBatch()
                    } label: {
                        Label("Validate all inspected packages", systemImage: "checkmark.shield")
                    }
                    .disabled(isInspecting || batchTask != nil)
                }
                if let progress = batchProgress {
                    HStack {
                        ProgressView(value: Double(progress.completed), total: Double(max(progress.total, 1)))
                        Text("\(progress.completed) / \(progress.total)")
                            .font(.caption.monospacedDigit())
                    }
                    Button("Cancel batch validation", role: .destructive) { batchTask?.cancel() }
                        .disabled(batchTask == nil)
                }
                if !batchResults.isEmpty {
                    DisclosureGroup("Batch validation results (\(batchResults.count))") {
                        ForEach(batchResults) { item in
                            let packageName = reports.first(where: { $0.packageSHA256 == item.id })?.fileName
                                ?? String(item.id.prefix(12))
                            let title: String = switch item.status {
                            case .valid: "Valid"
                            case .warnings: "Warnings"
                            case .blocked: "Blocked"
                            case .unavailable: "Unavailable"
                            }
                            Label("\(packageName) · \(title) · \(item.findingCount) finding(s)",
                                systemImage: item.status == .valid ? "checkmark.shield" : "exclamationmark.shield")
                                .font(.footnote)
                        }
                    }
                }
                Text("Inspection reads bounded metadata from each package. It does not modify, sign, export, or install the IPA.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if isInspecting {
                Section {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Inspecting packages…")
                    }
                    Button("Cancel inspection", role: .destructive) {
                        inspectionTask?.cancel()
                    }
                }
            }

            if !failures.isEmpty {
                Section("Could not inspect") {
                    ForEach(Array(failures.enumerated()), id: \.offset) { item in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.element.name).font(.subheadline.weight(.medium))
                            Text(item.element.reason)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            ForEach(reports, id: \.packageSHA256) { report in
                reportSection(report)
                if let manifest = manifestsByDigest[report.packageSHA256] {
                    packageAnalysisSection(report, manifest: manifest)
                }
                if let health = healthByDigest[report.packageSHA256] {
                    packageHealthSection(health)
                }
                CompatibilityPassportSection(
                    report: report, packageURL: packageURLsByDigest[report.packageSHA256])
            }

            if reports.count >= 2 {
                comparisonSection(reports[0], reports[1])
            }
        }
        .navigationTitle("IPA Inspector")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(
            isPresented: $isImporting,
            allowedContentTypes: [.data],
            allowsMultipleSelection: true,
            onCompletion: handleSelection)
        .task {
            environment.refreshDurableExtractionSessions()
            guard !didInspectInitialURL, let initialPackageURL else { return }
            didInspectInitialURL = true
            inspectPackages([initialPackageURL])
        }
        .onDisappear {
            scopedURLs.forEach { $0.stopAccessingSecurityScopedResource() }
            scopedURLs.removeAll()
            batchTask?.cancel()
            inspectionTask?.cancel()
        }
        .alert("Inspection", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } })) {
                Button("OK", role: .cancel) { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
    }

    @ViewBuilder
    private func reportSection(_ report: IPAInspectionReport) -> some View {
        Section {
            LabeledContent("App", value: report.displayName)
            LabeledContent("Bundle ID", value: report.bundleIdentifier)
            LabeledContent("Version / Build", value: "\(report.version) (\(report.build))")
            LabeledContent("Package size", value: ByteCountFormatter.string(
                fromByteCount: report.packageBytes, countStyle: .file))
            LabeledContent("SHA-256", value: report.packageSHA256)
                .textSelection(.enabled)
            if let minimumOSVersion = report.minimumOSVersion {
                LabeledContent("Minimum iOS", value: minimumOSVersion)
                let compatibility = osCompatibility(required: minimumOSVersion)
                Label(compatibility.message, systemImage: "iphone")
                    .font(.footnote)
                    .foregroundStyle(compatibility.isBelowMinimum ? Theme.warning : .secondary)
            }
            if !report.architectures.isEmpty {
                LabeledContent("Architectures", value: report.architectures.joined(separator: ", "))
            }
            if let sdk = report.builtWithSDK {
                LabeledContent("Built with SDK", value: sdk)
            }
            if let xcode = report.builtWithXcode {
                LabeledContent("Xcode build", value: xcode)
            }
            if !report.supportedDeviceFamilies.isEmpty {
                LabeledContent(
                    "Declared device families",
                    value: report.supportedDeviceFamilies.joined(separator: ", "))
            }
            if let fileSharingEnabled = report.fileSharingEnabled {
                LabeledContent("File sharing declared", value: fileSharingEnabled ? "Yes" : "No")
            }
            if let schemes = report.registeredURLSchemes, !schemes.isEmpty {
                DisclosureGroup("Registered URL schemes (\(schemes.count))") {
                    keyList(schemes)
                }
            }
            if let modes = report.backgroundModes, !modes.isEmpty {
                DisclosureGroup("Declared background modes (\(modes.count))") {
                    keyList(modes)
                }
            }
            if let localizations = report.localizationIdentifiers, !localizations.isEmpty {
                DisclosureGroup("Localization folders (\(localizations.count))") {
                    keyList(localizations)
                }
            }
            if let privacyUsages = report.privacyUsageDescriptions, !privacyUsages.isEmpty {
                DisclosureGroup("Privacy prompt strings (\(privacyUsages.count))") {
                    ForEach(privacyUsages) { usage in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(privacyPromptName(for: usage.key))
                                .font(.subheadline.weight(.medium))
                            Text(usage.reason)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            Text(usage.key)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.tertiary)
                        }
                        .textSelection(.enabled)
                        .padding(.vertical, 3)
                    }
                    Text(
                        "These are Info.plist declarations only. They do not prove runtime access, "
                            + "user consent, or that the app will request each permission.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if let encrypted = report.fairPlayEncrypted {
                LabeledContent("FairPlay", value: encrypted ? "Encrypted" : "Not encrypted")
            }
            if let signature = report.executableSignatureSlotDetected {
                LabeledContent(
                    "Signature slot",
                    value: signature ? "Present; see per-image signature checks below" : "Not detected")
            }
            if let profile = report.embeddedProfile {
                LabeledContent("Profile", value: profile.name)
                LabeledContent("Profile CMS", value: profile.signatureVerified ? "Verified" : "Unverified")
                LabeledContent("Profile covers app", value: profile.coversMainBundle ? "Yes" : "No")
                if let created = profile.creationDate {
                    LabeledContent("Profile created", value: created.formatted(date: .abbreviated, time: .omitted))
                }
                LabeledContent("Profile expires", value: profile.expirationDate.formatted(date: .abbreviated, time: .omitted))
                LabeledContent("Profile team", value: profile.teamIdentifiers.joined(separator: ", "))
                LabeledContent("App ID prefix", value: profile.applicationIdentifierPrefixes.joined(separator: ", "))
                LabeledContent("Provisioned devices", value: profile.provisionedDeviceCount.map { "\($0)" } ?? (profile.provisionsAllDevices ? "All devices" : "Not listed"))
                LabeledContent("Profile certs", value: "\(profile.developerCertificateSHA256.count) public certificate(s)")
                LabeledContent("Local authorized identities", value: "\(authorizedIdentityCount(in: profile))")
                Text("Profile certificates are authorization candidates, not identification of the actual code-signing certificate. The per-image signature section reports that certificate separately when supported; chain trust and Apple-wide trust are not implied.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Label("No parseable embedded provisioning profile", systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            LabeledContent("Extensions", value: "\(report.extensionInventory.count)")
            LabeledContent("Frameworks", value: "\(report.frameworkInventory.count)")
            LabeledContent("Dynamic libraries", value: "\(report.dynamicLibraryInventory.count)")
            LabeledContent("Archive entries", value: "\(report.archiveEntryCount)")
            if let fullIntegrity = report.fullArchiveIntegrity {
                Label("Deep ZIP check passed", systemImage: "checkmark.shield.fill")
                    .font(.footnote)
                    .foregroundStyle(Theme.success)
                LabeledContent("CRC-checked files", value: "\(fullIntegrity.verifiedEntryCount)")
                Text(fullIntegrity.result)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if validatingDigest == report.packageSHA256 {
                HStack {
                    ProgressView()
                    Text("CRC-checking archive members…")
                }
                .font(.footnote)
                Text("Pause, resume, or cancel this extraction in the Saved archive extractions section above.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Button {
                    verifyArchive(report)
                } label: {
                    Label("Deep-check ZIP members", systemImage: "checkmark.shield")
                }
                .disabled(validatingDigest != nil)
                Text("Copies the selected archive into a private app-owned snapshot, then streams members to a checkpointed workspace and validates paths, sizes, compression and CRC. Recovery is available in IPA Inspector and Library; the selected source IPA is never modified.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if !report.embeddedEntitlementKeys.isEmpty {
                DisclosureGroup("Embedded entitlement keys (\(report.embeddedEntitlementKeys.count))") {
                    keyList(report.embeddedEntitlementKeys)
                }
            }
            if !report.entitlementDifferenceKeys.isEmpty {
                DisclosureGroup("Entitlement differences (\(report.entitlementDifferenceKeys.count))") {
                    Text("These signed values are missing from or exceed the embedded profile grants. This is diagnostic only; the signing policy remains authoritative.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    keyList(report.entitlementDifferenceKeys)
                }
            }
            if !report.unsupportedEntitlementKeys.isEmpty {
                DisclosureGroup("Entitlement comparisons needing manual review (\(report.unsupportedEntitlementKeys.count))") {
                    Text("The advisory comparator does not interpret these wildcard or value forms; they are not treated as authorized.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    keyList(report.unsupportedEntitlementKeys)
                }
            }
            if !report.extensionInventory.isEmpty {
                DisclosureGroup("Extension inventory") {
                    ForEach(report.extensionInventory, id: \.bundleIdentifier) { item in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name).font(.subheadline)
                            Text(item.bundleIdentifier).font(.caption).foregroundStyle(.secondary)
                            if let version = item.versionString {
                                Text("Version \(version)").font(.caption2).foregroundStyle(.tertiary)
                            }
                        }
                    }
                }
            }
            if !report.frameworkInventory.isEmpty {
                DisclosureGroup("Framework inventory") { keyList(report.frameworkInventory) }
            }
            if !report.dynamicLibraryInventory.isEmpty {
                DisclosureGroup("Dynamic-library inventory") { keyList(report.dynamicLibraryInventory) }
            }
            if report.signatureInspectionError == nil {
                DisclosureGroup("Code-signature inspection (\(report.codeSignatureImages.count) images)") {
                    if report.codeSignatureImages.isEmpty {
                        Text("No candidate Mach-O images were discovered from bundle executable declarations, executable-mode entries, or .dylib names.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(report.codeSignatureImages) { image in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(image.imagePath).font(.subheadline.monospaced())
                            if let slice = image.sliceIndex {
                                LabeledContent("Slice", value: "#\(slice) · CPU \(image.sliceCPUType.map { String($0) } ?? "unknown") / subtype \(image.sliceCPUSubtype.map { String($0) } ?? "unknown")")
                            }
                            LabeledContent("Signature structure", value: image.structureDetected.map { $0 ? "Detected" : "Missing" } ?? "Unknown / unsupported")
                            if let identifier = image.codeDirectoryIdentifier {
                                LabeledContent("CodeDirectory ID", value: identifier)
                            }
                            if let team = image.codeDirectoryTeamIdentifier {
                                LabeledContent("CodeDirectory Team ID", value: team)
                            }
                            if let version = image.codeDirectoryVersion {
                                LabeledContent("CodeDirectory version", value: version)
                            }
                            if let selection = image.codeDirectorySelectionNote {
                                Text(selection).font(.caption).foregroundStyle(.secondary)
                            }
                            if let boundSlot = image.cmsBoundCodeDirectorySlot {
                                LabeledContent("CMS binds CodeDirectory slot", value: String(boundSlot))
                            } else {
                                LabeledContent("CMS CodeDirectory binding", value: "Not established")
                            }
                            ForEach(image.codeDirectoryCandidates) { candidate in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(candidate.isPrimary ? "Primary" : "Alternate") slot \(candidate.slot)")
                                        .font(.caption.weight(.semibold))
                                    if let algorithm = candidate.hashAlgorithm {
                                        LabeledContent("Candidate hash", value: algorithm)
                                    }
                                    LabeledContent("Apple digest preference", value: candidate.selectionPriority.map { "Rank \($0)" } ?? "Unknown / not eligible")
                                    if let candidateID = candidate.codeDirectoryIdentifier {
                                        LabeledContent("Candidate identifier", value: candidateID)
                                    }
                                    if let candidateTeam = candidate.codeDirectoryTeamIdentifier {
                                        LabeledContent("Candidate Team ID", value: candidateTeam)
                                    }
                                    LabeledContent("Candidate page hashes", value: candidate.pageHashesVerified.map { $0 ? "Verified" : "Failed" } ?? "Unverified")
                                    LabeledContent("Candidate special slots", value: candidate.specialSlotsVerified.map { $0 ? "Checked" : "Failed" } ?? "Not independently checked")
                                    LabeledContent("CMS cryptographic signature", value: candidate.cmsSignatureVerified.map { $0 ? "Verified" : "Failed" } ?? "Unverified")
                                    LabeledContent("CMS binds this CodeDirectory", value: candidate.cmsToCodeDirectoryBindingVerified.map { $0 ? "Verified" : "Failed" } ?? "Not established")
                                    Text(candidate.diagnostic).font(.caption2).foregroundStyle(.secondary)
                                }
                                .padding(.leading, 8)
                            }
                            if let hash = image.hashAlgorithm {
                                LabeledContent("Page hashes", value: "\(hash) · \(image.pageHashesVerified == true ? "verified" : "not verified")")
                            }
                            LabeledContent("Special-slot digests", value: image.specialSlotsVerified.map { $0 ? "Present slots checked" : "Failed" } ?? "Not established")
                            if let cms = image.cmsSignatureAlgorithm {
                                LabeledContent("CMS cryptographic signature", value: "\(cms) · \(image.cmsSignatureVerified.map { $0 ? "verified" : "failed" } ?? "unverified")")
                            } else {
                                LabeledContent("CMS cryptographic signature", value: image.cmsSignatureVerified.map { $0 ? "Verified" : "Failed" } ?? "Unverified")
                            }
                            LabeledContent("CMS → primary CodeDirectory binding", value: image.cmsToCodeDirectoryBindingVerified.map { $0 ? "Verified" : "Failed" } ?? "Not established")
                            LabeledContent("CMS hash agility v1", value: image.cmsHashAgilityV1Verified.map { $0 ? "Verified" : "Failed" } ?? "Absent / not verified")
                            LabeledContent("CMS hash agility v2", value: image.cmsHashAgilityV2Verified.map { $0 ? "Verified" : "Failed" } ?? "Absent / not verified")
                            LabeledContent("Signer certificate identified", value: image.actualSignerCertificateIdentified.map { $0 ? "Yes" : "No" } ?? "Not established")
                            LabeledContent("Revocation status", value: image.revocationStatusEstablished.map { $0 ? "Established" : "Not established" } ?? "Not checked")
                            if let digest = image.cmsDigestAlgorithm {
                                LabeledContent("CMS digest", value: digest)
                            }
                            if let signer = image.actualSignerCommonName {
                                LabeledContent("Actual signer", value: signer)
                            }
                            if let fingerprint = image.actualSignerSHA256 {
                                Text("Signer certificate SHA-256: \(fingerprint)")
                                    .font(.caption2.monospaced())
                            }
                            if let match = image.signerIdentityMatched {
                                LabeledContent("Selected identity match", value: match ? "Yes" : "Not matched")
                            }
                            LabeledContent("Signer listed in profile", value: image.signerCertificateListedInProfile.map { $0 ? "Yes (membership only)" : "No" } ?? "Not assessed")
                            LabeledContent("Profile CMS", value: image.provisioningProfileAuthenticated.map { $0 ? "CMS and pinned profile trust passed" : "Not authenticated" } ?? "Not assessed")
                            LabeledContent("Profile covers code ID", value: image.profileCoversCodeDirectoryIdentifier.map { $0 ? "Yes" : "No" } ?? "Not assessed")
                            LabeledContent("Profile / CodeDirectory Team ID", value: image.profileTeamMatchesCodeDirectoryTeam.map { $0 ? "Match" : "Mismatch" } ?? "Not assessed")
                            if !image.embeddedEntitlementKeys.isEmpty {
                                Text("Signed entitlement keys: \(image.embeddedEntitlementKeys.joined(separator: ", "))")
                                    .font(.caption2)
                            }
                            if !image.missingProfileGrantKeys.isEmpty {
                                Text("Keys without profile grants: \(image.missingProfileGrantKeys.joined(separator: ", "))")
                                    .font(.caption2)
                                    .foregroundStyle(Theme.warning)
                            }
                            if !image.mismatchedProfileGrantKeys.isEmpty {
                                Text("Keys with differing profile values: \(image.mismatchedProfileGrantKeys.joined(separator: ", "))")
                                    .font(.caption2)
                                    .foregroundStyle(Theme.warning)
                            }
                            if !image.unsupportedProfileGrantKeys.isEmpty {
                                Text("Keys requiring manual grant review: \(image.unsupportedProfileGrantKeys.joined(separator: ", "))")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            LabeledContent("Certificate-chain trust", value: image.certificateChainTrusted.map { $0 ? "Trusted" : "Not trusted" } ?? "Not assessed")
                            LabeledContent("Apple-wide trust", value: image.appleGlobalTrustEstablished ? "Established" : "Not established")
                            if let requirements = image.requirements {
                                Text(requirements).font(.caption)
                            }
                            Text(image.diagnostic)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 6)
                    }
                    if !report.codeSignatureLimitations.isEmpty {
                        Divider()
                        ForEach(report.codeSignatureLimitations, id: \.self) { limitation in
                            Label(limitation, systemImage: "info.circle")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } else if let error = report.signatureInspectionError {
                Label("Code-signature inspection unavailable: \(error)", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(Theme.warning)
            }

            if !report.compatibilityFindings.isEmpty {
                DisclosureGroup("Compatibility and signing-readiness diagnostics (\(report.compatibilityFindings.count))") {
                    Text("These are advisory package/profile diagnostics, not a signing authorization or device-installability decision. The existing signing pipeline remains authoritative.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ForEach(report.compatibilityFindings) { finding in
                        VStack(alignment: .leading, spacing: 3) {
                            Label("\(finding.component): \(finding.message)", systemImage: finding.severity == .actionRequired ? "exclamationmark.triangle.fill" : "info.circle")
                                .font(.footnote)
                                .foregroundStyle(finding.severity == .actionRequired ? Theme.warning : .secondary)
                            Text("Evidence: \(finding.evidence)")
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

            if !report.duplicateArchivePaths.isEmpty {
                diagnosticGroup("Duplicate ZIP paths", paths: report.duplicateArchivePaths)
            }
            if !report.unsafeArchivePaths.isEmpty {
                diagnosticGroup("Unsafe ZIP paths", paths: report.unsafeArchivePaths)
            }
            if !report.structuralFindings.isEmpty {
                DisclosureGroup("Structural findings (\(report.structuralFindings.count))") {
                    ForEach(report.structuralFindings) { finding in
                        Label(finding.message, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(Theme.warning)
                    }
                }
            } else {
                Label("No structural preflight findings", systemImage: "checkmark.seal.fill")
                    .font(.footnote)
                    .foregroundStyle(Theme.success)
            }

            Text(report.integrityScope)
                .font(.caption2)
                .foregroundStyle(.secondary)
            if let packageURL = packageURLsByDigest[report.packageSHA256] {
                Button {
                    handoffToLibrary(report, packageURL: packageURL)
                } label: {
                    if importedDigests.contains(report.packageSHA256) {
                        Label("Added to Library", systemImage: "checkmark.folder.fill")
                    } else if importingDigest == report.packageSHA256 {
                        Label("Adding to Library…", systemImage: "folder.badge.plus")
                    } else {
                        Label("Add package to Library", systemImage: "folder.badge.plus")
                    }
                }
                .disabled(importingDigest != nil || importedDigests.contains(report.packageSHA256))
                Text("A staged copy is added; the selected source package remains unchanged. If you enabled auto-signing, that separate export-mode job may produce a newly signed package and applies the normal signing checks. This does not install the app on a device.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ShareLink(item: report.exportJSON, subject: Text("KagiStore IPA Inspection Report")) {
                Label("Export report", systemImage: "square.and.arrow.up")
            }
        } header: {
            Text(report.fileName)
        }
    }

    @ViewBuilder
    private func packageAnalysisSection(_ report: IPAInspectionReport, manifest: PackageManifest) -> some View {
        Section("Bundle graph & static dependencies") {
            LabeledContent("Bundles inspected", value: "\(manifest.bundles.count)")
            LabeledContent("Run paths", value: "\(manifest.runPaths.count)")
            LabeledContent("Dependency edges", value: "\(manifest.dependencies.count)")
            if manifest.nodeLimitReached || manifest.dependencyLimitReached {
                Label("Analysis reached a bound; omitted evidence is unknown.", systemImage: "exclamationmark.triangle")
                    .font(.footnote).foregroundStyle(Theme.warning)
            }
            DisclosureGroup("Bundle hierarchy") {
                ForEach(manifest.bundles) { bundle in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(bundle.displayName ?? bundle.path).font(.subheadline.weight(.medium))
                        Text("\(bundle.kind.rawValue) · \(bundle.bundleIdentifier ?? "Identifier unavailable")")
                            .font(.caption).foregroundStyle(.secondary)
                        Text("Parent: \(bundle.parentPath ?? "package root") · version \(bundle.version ?? "unknown") (build \(bundle.build ?? "unknown"))")
                            .font(.caption2).foregroundStyle(.secondary)
                        Text("Executable: \(bundle.executablePath ?? "unresolved") · \(bundle.executablePresent.map { $0 ? "present" : "missing" } ?? "not established") · architectures: \(bundle.architectures.isEmpty ? "unknown" : bundle.architectures.joined(separator: ", "))")
                            .font(.caption2).foregroundStyle(.secondary)
                        Text("Profile: \(bundle.profileState.rawValue) · signature authentication: \(bundle.profileSignatureVerified.map { $0 ? "verified" : "not verified" } ?? "unknown") · entitlement keys: \(bundle.entitlementKeys.count)")
                            .font(.caption2).foregroundStyle(.secondary)
                    }.padding(.vertical, 4)
                }
            }
            DisclosureGroup("Dependency graph") {
                ForEach(manifest.dependencies) { dependency in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(dependency.loadPath).font(.caption.monospaced())
                        Text("\(dependency.sourceImagePath) · \(dependency.architecture ?? "architecture unknown") · \(dependency.resolution.rawValue)\(dependency.resolvedPath.map { " → " + $0 } ?? "")")
                            .font(.caption2).foregroundStyle(.secondary)
                    }.padding(.vertical, 2)
                }
            }
            if !manifest.findings.isEmpty {
                DisclosureGroup("Analysis findings (\(manifest.findings.count))") {
                    ForEach(manifest.findings) { finding in
                        VStack(alignment: .leading, spacing: 2) {
                            Label(finding.message, systemImage: finding.severity == .warning ? "exclamationmark.triangle" : "questionmark.circle")
                            Text(finding.recommendation).font(.caption).foregroundStyle(.secondary)
                        }.padding(.vertical, 2)
                    }
                }
            }
            ShareLink(item: manifest.exportJSON, subject: Text("KagiStore Package Manifest")) {
                Label("Export bundle/dependency manifest", systemImage: "square.and.arrow.up")
            }
            Text("Dependency resolution and profile parsing are static observations only; no runtime compatibility, trust chain, or signing authorization is inferred.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func packageHealthSection(_ report: PackageHealthReport) -> some View {
        Section("Evidence-based package health") {
            ForEach(report.checks) { check in
                DisclosureGroup {
                    ForEach(check.evidence, id: \.self) { evidence in
                        Text(evidence).font(.caption).textSelection(.enabled)
                    }
                    Text(check.recommendation).font(.caption).foregroundStyle(.secondary)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Label("\(check.category.rawValue) · \(check.state.rawValue)",
                            systemImage: check.state == .verified ? "checkmark.circle" : "exclamationmark.circle")
                        Text(check.summary).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            ShareLink(item: report.exportJSON, subject: Text("KagiStore Package Health Report")) {
                Label("Export health report", systemImage: "square.and.arrow.up")
            }
            Text("This categorized review does not establish that an app will install or run.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func validateBatch() {
        guard batchTask == nil else { return }
        let items = reports.compactMap { report -> PackageBatchValidationService.Item? in
            guard let url = packageURLsByDigest[report.packageSHA256] else { return nil }
            return PackageBatchValidationService.Item(id: report.packageSHA256, url: url)
        }
        guard !items.isEmpty else { return }
        batchResults = []
        batchProgress = (0, items.count)
        batchTask = Task { @MainActor in
            let result = await PackageBatchValidationService.validate(items) { item, completed, total in
                if let index = batchResults.firstIndex(where: { $0.id == item.id }) {
                    batchResults[index] = item
                } else {
                    batchResults.append(item)
                }
                if let report = reports.first(where: { $0.packageSHA256 == item.id }),
                    let manifest = manifestsByDigest[report.packageSHA256]
                {
                    healthByDigest[report.packageSHA256] = PackageHealthReport.assess(
                        report: report, manifest: manifest, integrityStatus: item.status)
                }
                batchProgress = (completed, total)
            }
            if result.cancelled {
                errorMessage = "Batch validation was cancelled after \(result.items.count) completed package(s); \(result.remainingItemCount) remain unvalidated."
            }
            batchTask = nil
        }
    }

    private func privacyPromptName(for key: String) -> String {
        switch key {
        case "NSCameraUsageDescription": "Camera"
        case "NSMicrophoneUsageDescription": "Microphone"
        case "NSPhotoLibraryUsageDescription", "NSPhotoLibraryAddUsageDescription": "Photo Library"
        case "NSLocationWhenInUseUsageDescription": "Location While Using"
        case "NSLocationAlwaysAndWhenInUseUsageDescription",
            "NSLocationAlwaysUsageDescription": "Location Always"
        case "NSContactsUsageDescription": "Contacts"
        case "NSCalendarsUsageDescription", "NSCalendarsFullAccessUsageDescription": "Calendars"
        case "NSRemindersUsageDescription": "Reminders"
        case "NSBluetoothAlwaysUsageDescription",
            "NSBluetoothPeripheralUsageDescription": "Bluetooth"
        case "NSLocalNetworkUsageDescription": "Local Network"
        case "NSSpeechRecognitionUsageDescription": "Speech Recognition"
        case "NSMotionUsageDescription": "Motion & Fitness"
        case "NSFaceIDUsageDescription": "Face ID"
        case "NSAppleMusicUsageDescription": "Apple Music"
        case "NSUserTrackingUsageDescription": "Tracking Transparency"
        default: key
        }
    }

    private func osCompatibility(required: String) -> (message: String, isBelowMinimum: Bool) {
        let components = required.split(separator: ".").prefix(3).compactMap { Int($0) }
        guard !components.isEmpty, components.count == min(required.split(separator: ".").count, 3) else {
            return ("Minimum OS value is not parseable; compatibility is unknown.", false)
        }
        var version = Array(components)
        while version.count < 3 { version.append(0) }
        let current = ProcessInfo.processInfo.operatingSystemVersion
        let running = [current.majorVersion, current.minorVersion, current.patchVersion]
        let firstDifference = zip(version, running).first { pair in pair.0 != pair.1 }
        let below = firstDifference.map { pair in pair.0 > pair.1 } ?? false
        return below
            ? ("Current OS is below this package’s declared minimum; install compatibility is unlikely.", true)
            : ("Current OS meets the declared minimum; this does not guarantee the app can install or run.", false)
    }

    private func authorizedIdentityCount(
        in profile: IPAInspectionReport.ProfileSummary
    ) -> Int {
        guard profile.signatureVerified,
            profile.coversMainBundle,
            profile.expirationDate > Date(),
            profile.creationDate.map({ $0 <= Date() }) ?? true
        else { return 0 }
        return signingStore.identities.filter { identity in
            guard identity.isValid(),
                let team = identity.teamIdentifier,
                profile.teamIdentifiers.contains(team)
            else { return false }
            let digest = SHA256.hash(data: identity.certificateDER)
                .map { String(format: "%02x", $0) }.joined()
            return profile.developerCertificateSHA256.contains(digest)
        }.count
    }

    private func comparisonSection(
        _ first: IPAInspectionReport,
        _ second: IPAInspectionReport
    ) -> some View {
        Section("Metadata comparison · first two packages") {
            comparisonRow("Bundle ID", first.bundleIdentifier, second.bundleIdentifier)
            comparisonRow("Version", first.version, second.version)
            comparisonRow("Build", first.build, second.build)
            comparisonRow("Minimum iOS", first.minimumOSVersion ?? "Unknown", second.minimumOSVersion ?? "Unknown")
            comparisonRow("Architectures", first.architectures.joined(separator: ", "), second.architectures.joined(separator: ", "))
            comparisonRow("Extension count", "\(first.extensionInventory.count)", "\(second.extensionInventory.count)")
            comparisonRow("Profile", first.embeddedProfile?.applicationIdentifier ?? "None", second.embeddedProfile?.applicationIdentifier ?? "None")
            comparisonRow("Entitlement keys", "\(first.embeddedEntitlementKeys.count)", "\(second.embeddedEntitlementKeys.count)")
            comparisonRow("SHA-256", first.packageSHA256, second.packageSHA256)
            if let packageComparison {
                LabeledContent("Complete package bytes", value: packageComparison.packageBytesIdentical ? "Identical SHA-256" : "Different SHA-256")
                LabeledContent("Inspected executable comparison", value: packageComparison.executableComparison.displayTitle)
                if packageComparison.provenanceConflict {
                    Label("Different publication provenance is recorded for these packages.", systemImage: "exclamationmark.triangle")
                        .font(.footnote).foregroundStyle(Theme.warning)
                }
                if packageComparison.metadataComparisonIncomplete {
                    Label("Some metadata exceeded safe comparison bounds.", systemImage: "questionmark.circle")
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(packageComparison.metadataDifferences) { difference in
                    comparisonRow(difference.field, difference.left ?? "Unavailable", difference.right ?? "Unavailable")
                }
                if !packageComparison.addedExecutablePaths.isEmpty {
                    diagnosticGroup("Added executable images", paths: packageComparison.addedExecutablePaths)
                }
                if !packageComparison.removedExecutablePaths.isEmpty {
                    diagnosticGroup("Removed executable images", paths: packageComparison.removedExecutablePaths)
                }
                if !packageComparison.changedExecutablePaths.isEmpty {
                    diagnosticGroup("Changed executable images", paths: packageComparison.changedExecutablePaths)
                }
                ShareLink(item: packageComparison.exportJSON, subject: Text("KagiStore Package Comparison")) {
                    Label("Export package comparison", systemImage: "square.and.arrow.up")
                }
            } else if let comparisonError {
                Label(comparisonError, systemImage: "exclamationmark.triangle")
                    .font(.footnote).foregroundStyle(Theme.warning)
            } else {
                ProgressView("Comparing inspected package evidence…")
                    .task(id: first.packageSHA256 + second.packageSHA256) {
                        guard let leftURL = packageURLsByDigest[first.packageSHA256],
                            let rightURL = packageURLsByDigest[second.packageSHA256]
                        else {
                            comparisonError = "The original package URL is no longer available."
                            return
                        }
                        let leftSource = PackageComparisonService.Source(
                            report: first, packageURL: leftURL,
                            sourceProvenance: environment.libraryStore.entries.first(where: { $0.packageURL == leftURL })?.sourceProvenance)
                        let rightSource = PackageComparisonService.Source(
                            report: second, packageURL: rightURL,
                            sourceProvenance: environment.libraryStore.entries.first(where: { $0.packageURL == rightURL })?.sourceProvenance)
                        do {
                            packageComparison = try await PackageComparisonService.compareInBackground(
                                leftSource, rightSource)
                        } catch is CancellationError {
                            return
                        } catch {
                            comparisonError = "Comparison stopped: \\(error.localizedDescription)"
                        }
                    }
            }
            Text("Static executable-image comparisons are bounded and cannot establish runtime behavior, signature authenticity, target compatibility, or signing authorization.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func comparisonRow(_ title: String, _ lhs: String, _ rhs: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            HStack(alignment: .top) {
                Text(lhs).frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: lhs == rhs ? "equal" : "arrow.left.arrow.right")
                    .font(.caption2)
                    .foregroundStyle(lhs == rhs ? Theme.success : Theme.warning)
                Text(rhs).frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.caption.monospaced())
            .textSelection(.enabled)
        }
    }

    private func keyList(_ values: [String]) -> some View {
        ForEach(values, id: \.self) { value in
            Text(value)
                .font(.caption.monospaced())
                .textSelection(.enabled)
        }
    }

    private func diagnosticGroup(_ title: String, paths: [String]) -> some View {
        DisclosureGroup("\(title) (\(paths.count))") {
            keyList(paths)
        }
    }

    private func handoffToLibrary(
        _ report: IPAInspectionReport,
        packageURL: URL
    ) {
        guard importingDigest == nil,
            !importedDigests.contains(report.packageSHA256)
        else { return }
        importingDigest = report.packageSHA256
        Task { @MainActor in
            let imported = await environment.importInspectedPackage(from: packageURL)
            if imported {
                importedDigests.insert(report.packageSHA256)
            } else {
                errorMessage = environment.importStatus
                    ?? "The package could not be added to the Library."
            }
            importingDigest = nil
        }
    }

    private func verifyArchive(_ report: IPAInspectionReport) {
        guard validatingDigest == nil,
            let url = packageURLsByDigest[report.packageSHA256]
        else { return }
        validatingDigest = report.packageSHA256
        let hasExtractionScope = url.startAccessingSecurityScopedResource()
        Task {
            defer {
                if hasExtractionScope { url.stopAccessingSecurityScopedResource() }
            }
            do {
                let result = try await environment.runDurableArchiveExtraction(from: url)
                if let index = reports.firstIndex(where: {
                    $0.packageSHA256 == report.packageSHA256
                }) {
                    var updated = reports[index]
                    updated.fullArchiveIntegrity = IPAInspectionReport.ArchiveIntegrityCheck(
                        verifiedEntryCount: result.session.totalMembers,
                        completedAt: Date(),
                        result: "Every extracted ZIP member passed path, size, supported-compression and CRC validation under the standard archive budget. The source IPA remains unchanged; extraction output is private and is not an installed or re-signed package.")
                    reports[index] = updated
                }
            } catch {
                errorMessage = error.localizedDescription
            }
            validatingDigest = nil
            environment.refreshDurableExtractionSessions()
        }
    }

    private func handleSelection(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result else {
            if case .failure(let error) = result { errorMessage = error.localizedDescription }
            return
        }
        let packages = urls.filter { ["ipa", "tipa"].contains($0.pathExtension.lowercased()) }
        guard !packages.isEmpty else {
            errorMessage = "Select at least one .ipa or .tipa file."
            return
        }
        inspectPackages(packages)
    }

    private func inspectPackages(_ packages: [URL]) {
        scopedURLs.forEach { $0.stopAccessingSecurityScopedResource() }
        scopedURLs.removeAll()
        packageURLsByDigest.removeAll()
        packageComparison = nil
        comparisonError = nil
        manifestsByDigest.removeAll()
        healthByDigest.removeAll()
        batchResults = []
        batchProgress = nil
        isInspecting = true
        reports = []
        failures = []
        inspectionTask = Task { @MainActor in
            for url in packages {
                guard !Task.isCancelled else { break }
                let hasAccess = url.startAccessingSecurityScopedResource()
                if hasAccess { scopedURLs.insert(url) }
                do {
                    let inspection = Task.detached(priority: .userInitiated) {
                        try IPAInspectionService().inspect(url)
                    }
                    let report = try await withTaskCancellationHandler {
                        try await inspection.value
                    } onCancel: {
                        inspection.cancel()
                    }
                    guard !reports.contains(where: { $0.packageSHA256 == report.packageSHA256 }) else {
                        continue
                    }
                    reports.append(report)
                    packageURLsByDigest[report.packageSHA256] = url
                    let manifest = try await PackageAnalysisService.manifestInBackground(for: url, report: report)
                    manifestsByDigest[report.packageSHA256] = manifest
                    healthByDigest[report.packageSHA256] = PackageHealthReport.assess(
                        report: report, manifest: manifest)
                } catch is CancellationError {
                    break
                } catch {
                    if !Task.isCancelled {
                        failures.append((url.lastPathComponent, error.localizedDescription))
                    }
                }
            }
            if Task.isCancelled {
                errorMessage = "Inspection was cancelled. Completed results remain available; unfinished packages were not analyzed."
            }
            isInspecting = false
            inspectionTask = nil
        }
    }
}
