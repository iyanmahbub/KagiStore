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
    @State private var comparisonLeftDigest: String?
    @State private var comparisonRightDigest: String?
    @State private var selectedRetainedEntryIDs: Set<String> = []
    @State private var conflictSeverityFilter = "all"
    @State private var conflictPackageFilter = "all"
    @State private var scopedURLs: Set<URL> = []
    @State private var validatingDigest: String?
    @State private var failures: [(name: String, reason: String)] = []
    @State private var isImporting = false
    @State private var isInspecting = false
    @State private var errorMessage: String?
    @State private var thinningInProgress: Set<String> = []
    @State private var thinningTasks: [String: Task<Void, Never>] = [:]
    @State private var thinnedURLsByDigest: [String: [String: URL]] = [:]
    @State private var thinningErrors: [String: String] = [:]
    private let initialPackageURLs: [URL]
    @State private var manifestViewer: ManifestViewerTarget?
    @State private var didInspectInitialURL = false
    private let maximumInspectedPackages = 16

    init(packageURL: URL? = nil) {
        self.initialPackageURLs = packageURL.map { [$0] } ?? []
    }

    init(packageURLs: [URL]) {
        self.initialPackageURLs = Array(packageURLs.prefix(16))
    }

    private var retainedPackageCandidates: [LibraryEntry] {
        environment.libraryStore.entries.filter { entry in
            guard let url = entry.packageURL else { return false }
            return ["ipa", "tipa"].contains(url.pathExtension.lowercased())
        }
    }

    private var retainedPackageEntries: [LibraryEntry] {
        let root = AppEnvironment.workspaceDirectory.standardizedFileURL.resolvingSymlinksInPath()
        return retainedPackageCandidates.prefix(200).filter { entry in
            guard let url = entry.packageURL, url.isFileURL,
                ["ipa", "tipa"].contains(url.pathExtension.lowercased()),
                let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                values.isRegularFile == true, values.isSymbolicLink != true
            else { return false }
            let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
            return resolved.path.hasPrefix(root.path + "/")
        }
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
                            let packageName =
                                reports.first(where: { $0.packageSHA256 == item.id })?.fileName
                                ?? String(item.id.prefix(12))
                            DisclosureGroup {
                                LabeledContent("Outcome", value: item.outcome.rawValue.capitalized)
                                LabeledContent("Validator status", value: item.status.rawValue.capitalized)
                                ForEach(Array(item.diagnostics.enumerated()), id: \.offset) { diagnostic in
                                    Text(diagnostic.element).font(.caption).foregroundStyle(.secondary)
                                }
                            } label: {
                                Label(
                                    "\(packageName) · \(item.outcome.rawValue.capitalized) · \(item.findingCount) finding(s)",
                                    systemImage: item.outcome == .succeeded ? "checkmark.shield" : "exclamationmark.shield"
                                )
                                .font(.footnote)
                            }
                        }
                    }
                }
                Text("Inspection reads bounded metadata from each package. It does not modify, sign, export, or install the IPA.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if !retainedPackageEntries.isEmpty {
                Section("Retained Library packages (\(retainedPackageEntries.count))") {
                    Text(
                        "Select retained packages to inspect alongside the current selection; each run is limited to 16 total inputs. Comparison uses actual archive contents; names and versions are selection labels only."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    ForEach(Array(retainedPackageEntries.prefix(200))) { entry in
                        Button {
                            if selectedRetainedEntryIDs.contains(entry.bundleIdentifier) {
                                selectedRetainedEntryIDs.remove(entry.bundleIdentifier)
                            } else if reports.count + selectedRetainedEntryIDs.count < maximumInspectedPackages {
                                selectedRetainedEntryIDs.insert(entry.bundleIdentifier)
                            } else {
                                errorMessage = "Inspection is limited to 16 total package inputs per run."
                            }
                        } label: {
                            HStack(spacing: 8) {
                                Image(
                                    systemName: selectedRetainedEntryIDs.contains(entry.bundleIdentifier)
                                        ? "checkmark.circle.fill" : "circle"
                                )
                                .foregroundStyle(
                                    selectedRetainedEntryIDs.contains(entry.bundleIdentifier)
                                        ? Theme.accent : Color.secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.name).font(.subheadline.weight(.medium))
                                    Text("\(entry.bundleIdentifier) · Library package version \(entry.versionString)")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    if retainedPackageCandidates.count > 200 {
                        Text("Only the first 200 retained package records are checked and shown here.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Button {
                        inspectSelectedRetainedPackages()
                    } label: {
                        Label(
                            "Inspect selected retained packages (\(selectedRetainedEntryIDs.count))",
                            systemImage: "arrow.clockwise")
                    }
                    .disabled(selectedRetainedEntryIDs.isEmpty || isInspecting || batchTask != nil)
                }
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
                BundleDependencySection(report: report)
                if let manifest = manifestsByDigest[report.packageSHA256] {
                    packageAnalysisSection(report, manifest: manifest)
                } else if !isInspecting {
                    packageAnalysisUnavailableSection(report)
                }
                if let health = healthByDigest[report.packageSHA256] {
                    packageHealthSection(health)
                }
                CompatibilityPassportSection(
                    report: report, packageURL: packageURLsByDigest[report.packageSHA256])
            }

            if !reports.isEmpty {
                packageConflictSection
            }
            if reports.count >= 2 {
                comparisonSection
            }
        }
        .navigationTitle("IPA Inspector")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(
            isPresented: $isImporting,
            allowedContentTypes: [.data],
            allowsMultipleSelection: true,
            onCompletion: handleSelection
        )
        .task {
            environment.refreshDurableExtractionSessions()
            guard !didInspectInitialURL, !initialPackageURLs.isEmpty else { return }
            didInspectInitialURL = true
            inspectPackages(initialPackageURLs)
        }
        .onDisappear {
            scopedURLs.forEach { $0.stopAccessingSecurityScopedResource() }
            scopedURLs.removeAll()
            batchTask?.cancel()
            inspectionTask?.cancel()
            thinningTasks.values.forEach { $0.cancel() }
            thinningTasks.removeAll()
        }
        .alert(
            "Inspection",
            isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } })
        ) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
        .sheet(item: $manifestViewer) { target in
            PackageManifestView(report: target.report, manifest: target.manifest)
        }
    }

    @ViewBuilder
    private func reportSection(_ report: IPAInspectionReport) -> some View {
        Section {
            LabeledContent("App", value: report.displayName)
            LabeledContent("Bundle ID", value: report.bundleIdentifier)
            LabeledContent("Version / Build", value: "\(report.version) (\(report.build))")
            LabeledContent(
                "Package size",
                value: ByteCountFormatter.string(
                    fromByteCount: report.packageBytes, countStyle: .file))
            LabeledContent("SHA-256", value: report.packageSHA256)
                .textSelection(.enabled)
            Button {
                manifestViewer = ManifestViewerTarget(
                    report: report,
                    manifest: manifestsByDigest[report.packageSHA256])
            } label: {
                Label("View manifest", systemImage: "doc.text.magnifyingglass")
            }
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
            if report.architectures.count > 1,
                let sourceURL = packageURLsByDigest[report.packageSHA256]
            {
                DisclosureGroup("Create architecture-specific package") {
                    Text(
                        "Thinning edits a staged copy, verifies every Mach-O image and ZIP member, and leaves the source unchanged. Any changed package has stale bundle seals removed and must be signed again before installation."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    ForEach(report.architectures, id: \.self) { architecture in
                        let key = thinningKey(report.packageSHA256, architecture)
                        if let outputURL = thinnedURLsByDigest[report.packageSHA256]?[architecture] {
                            ShareLink(item: outputURL) {
                                Label("Share \(architecture) IPA", systemImage: "square.and.arrow.up")
                            }
                            Text(
                                "Archive and architecture checks passed. This is not a signature-trust check or an install receipt; sign with an authorized identity before installing."
                            )
                            .font(.caption)
                            .foregroundStyle(.orange)
                        } else {
                            Button {
                                thinPackage(sourceURL, report: report, retaining: architecture)
                            } label: {
                                Label(
                                    thinningInProgress.contains(key)
                                        ? "Thinning \(architecture)…"
                                        : "Thin to \(architecture)",
                                    systemImage: "arrow.down.right.and.arrow.up.left")
                            }
                            .disabled(thinningInProgress.contains(key))
                            if let error = thinningErrors[key] {
                                Text(error).font(.caption).foregroundStyle(.red)
                            }
                        }
                    }
                }
            }
            if let sdk = report.builtWithSDK {
                LabeledContent("Built with SDK", value: sdk)
            }
            if let xcode = report.builtWithXcode {
                LabeledContent("Xcode build", value: xcode)
            }
            if let supportedDeviceFamilies = report.supportedDeviceFamilies,
                !supportedDeviceFamilies.isEmpty
            {
                LabeledContent(
                    "Declared device families",
                    value: supportedDeviceFamilies.joined(separator: ", "))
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
                            + "user consent, or that the app will request each permission."
                    )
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
                LabeledContent(
                    "Provisioned devices",
                    value: profile.provisionedDeviceCount.map { "\($0)" } ?? (profile.provisionsAllDevices ? "All devices" : "Not listed"))
                LabeledContent("Profile certs", value: "\(profile.developerCertificateSHA256.count) public certificate(s)")
                LabeledContent("Local authorized identities", value: "\(authorizedIdentityCount(in: profile))")
                Text(
                    "Profile certificates are authorization candidates, not identification of the actual code-signing certificate. The per-image signature section reports that certificate separately when supported; chain trust and Apple-wide trust are not implied."
                )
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
                Text(
                    "Copies the selected archive into a private app-owned snapshot, then streams members to a checkpointed workspace and validates paths, sizes, compression and CRC. Recovery is available in IPA Inspector and Library; the selected source IPA is never modified."
                )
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
                    Text(
                        "These signed values are missing from or exceed the embedded profile grants. This is diagnostic only; the signing policy remains authoritative."
                    )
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
                        Text(
                            "No candidate Mach-O images were discovered from bundle executable declarations, executable-mode entries, or .dylib names."
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    ForEach(report.codeSignatureImages) { image in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(image.imagePath).font(.subheadline.monospaced())
                            if let slice = image.sliceIndex {
                                LabeledContent(
                                    "Slice",
                                    value:
                                        "#\(slice) · CPU \(image.sliceCPUType.map { String($0) } ?? "unknown") / subtype \(image.sliceCPUSubtype.map { String($0) } ?? "unknown")"
                                )
                            }
                            LabeledContent(
                                "Signature structure",
                                value: image.structureDetected.map { $0 ? "Detected" : "Missing" } ?? "Unknown / unsupported")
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
                                    LabeledContent(
                                        "Apple digest preference",
                                        value: candidate.selectionPriority.map { "Rank \($0)" } ?? "Unknown / not eligible")
                                    if let candidateID = candidate.codeDirectoryIdentifier {
                                        LabeledContent("Candidate identifier", value: candidateID)
                                    }
                                    if let candidateTeam = candidate.codeDirectoryTeamIdentifier {
                                        LabeledContent("Candidate Team ID", value: candidateTeam)
                                    }
                                    LabeledContent(
                                        "Candidate page hashes",
                                        value: candidate.pageHashesVerified.map { $0 ? "Verified" : "Failed" } ?? "Unverified")
                                    LabeledContent(
                                        "Candidate special slots",
                                        value: candidate.specialSlotsVerified.map { $0 ? "Checked" : "Failed" }
                                            ?? "Not independently checked")
                                    LabeledContent(
                                        "CMS cryptographic signature",
                                        value: candidate.cmsSignatureVerified.map { $0 ? "Verified" : "Failed" } ?? "Unverified")
                                    LabeledContent(
                                        "CMS binds this CodeDirectory",
                                        value: candidate.cmsToCodeDirectoryBindingVerified.map { $0 ? "Verified" : "Failed" }
                                            ?? "Not established")
                                    Text(candidate.diagnostic).font(.caption2).foregroundStyle(.secondary)
                                }
                                .padding(.leading, 8)
                            }
                            if let hash = image.hashAlgorithm {
                                LabeledContent(
                                    "Page hashes", value: "\(hash) · \(image.pageHashesVerified == true ? "verified" : "not verified")")
                            }
                            LabeledContent(
                                "Special-slot digests",
                                value: image.specialSlotsVerified.map { $0 ? "Present slots checked" : "Failed" } ?? "Not established")
                            if let cms = image.cmsSignatureAlgorithm {
                                LabeledContent(
                                    "CMS cryptographic signature",
                                    value: "\(cms) · \(image.cmsSignatureVerified.map { $0 ? "verified" : "failed" } ?? "unverified")")
                            } else {
                                LabeledContent(
                                    "CMS cryptographic signature",
                                    value: image.cmsSignatureVerified.map { $0 ? "Verified" : "Failed" } ?? "Unverified")
                            }
                            LabeledContent(
                                "CMS → primary CodeDirectory binding",
                                value: image.cmsToCodeDirectoryBindingVerified.map { $0 ? "Verified" : "Failed" } ?? "Not established")
                            LabeledContent(
                                "CMS hash agility v1",
                                value: image.cmsHashAgilityV1Verified.map { $0 ? "Verified" : "Failed" } ?? "Absent / not verified")
                            LabeledContent(
                                "CMS hash agility v2",
                                value: image.cmsHashAgilityV2Verified.map { $0 ? "Verified" : "Failed" } ?? "Absent / not verified")
                            LabeledContent(
                                "Signer certificate identified",
                                value: image.actualSignerCertificateIdentified.map { $0 ? "Yes" : "No" } ?? "Not established")
                            LabeledContent(
                                "Revocation status",
                                value: image.revocationStatusEstablished.map { $0 ? "Established" : "Not established" } ?? "Not checked")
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
                            LabeledContent(
                                "Signer listed in profile",
                                value: image.signerCertificateListedInProfile.map { $0 ? "Yes (membership only)" : "No" } ?? "Not assessed")
                            LabeledContent(
                                "Profile CMS",
                                value: image.provisioningProfileAuthenticated.map {
                                    $0 ? "CMS and pinned profile trust passed" : "Not authenticated"
                                } ?? "Not assessed")
                            LabeledContent(
                                "Profile covers code ID",
                                value: image.profileCoversCodeDirectoryIdentifier.map { $0 ? "Yes" : "No" } ?? "Not assessed")
                            LabeledContent(
                                "Profile / CodeDirectory Team ID",
                                value: image.profileTeamMatchesCodeDirectoryTeam.map { $0 ? "Match" : "Mismatch" } ?? "Not assessed")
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
                            LabeledContent(
                                "Certificate-chain trust",
                                value: image.certificateChainTrusted.map { $0 ? "Trusted" : "Not trusted" } ?? "Not assessed")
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
                    Text(
                        "These are advisory package/profile diagnostics, not a signing authorization or device-installability decision. The existing signing pipeline remains authoritative."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    ForEach(report.compatibilityFindings) { finding in
                        VStack(alignment: .leading, spacing: 3) {
                            Label(
                                "\(finding.component): \(finding.message)",
                                systemImage: finding.severity == .actionRequired ? "exclamationmark.triangle.fill" : "info.circle"
                            )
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
                Text(
                    "A staged copy is added; the selected source package remains unchanged. If you enabled auto-signing, that separate export-mode job may produce a newly signed package and applies the normal signing checks. This does not install the app on a device."
                )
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
            LabeledContent("Dependency observations", value: "\(manifest.dependencies.count)")
            if manifest.nodeLimitReached || manifest.dependencyLimitReached {
                Label("Analysis reached a bound; omitted evidence is unknown.", systemImage: "exclamationmark.triangle")
                    .font(.footnote).foregroundStyle(Theme.warning)
            }
            PackageGraphView(manifest: manifest)
            if !manifest.findings.isEmpty {
                DisclosureGroup("Analysis findings (\(manifest.findings.count))") {
                    ForEach(manifest.findings) { finding in
                        VStack(alignment: .leading, spacing: 2) {
                            Label(
                                finding.message,
                                systemImage: finding.severity == .warning ? "exclamationmark.triangle" : "questionmark.circle")
                            Text(finding.recommendation).font(.caption).foregroundStyle(.secondary)
                        }.padding(.vertical, 2)
                    }
                }
            }
            ShareLink(item: manifest.exportJSON, subject: Text("KagiStore Package Manifest")) {
                Label("Export bundle/dependency manifest", systemImage: "square.and.arrow.up")
            }
            Text(
                "Dependency resolution and profile parsing are static observations only; no runtime compatibility, trust chain, or signing authorization is inferred."
            )
            .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func packageAnalysisUnavailableSection(_ report: IPAInspectionReport) -> some View {
        Section("Bundle graph unavailable") {
            if let failure = failures.first(where: { $0.name == report.fileName }) {
                Label("Package analysis did not complete: \(failure.reason)", systemImage: "exclamationmark.triangle")
                    .font(.footnote).foregroundStyle(Theme.warning)
            } else {
                ContentUnavailableView(
                    "No completed graph analysis",
                    systemImage: "point.3.connected.trianglepath.dotted",
                    description: Text(
                        "Analysis was cancelled or unavailable. No bundle or dependency relationships are inferred without a completed manifest."
                    ))
            }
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
                        Label(
                            "\(check.category.rawValue) · \(check.state.rawValue)",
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
                errorMessage =
                    "Batch validation was cancelled after \(result.items.count) completed package(s); \(result.remainingItemCount) remain unvalidated."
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
            "NSLocationAlwaysUsageDescription":
            "Location Always"
        case "NSContactsUsageDescription": "Contacts"
        case "NSCalendarsUsageDescription", "NSCalendarsFullAccessUsageDescription": "Calendars"
        case "NSRemindersUsageDescription": "Reminders"
        case "NSBluetoothAlwaysUsageDescription",
            "NSBluetoothPeripheralUsageDescription":
            "Bluetooth"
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

    private var conflictPackages: [PackageConflictAnalyzer.PackageEvidence] {
        reports.map { report in
            let url = packageURLsByDigest[report.packageSHA256]
            let entry = environment.libraryStore.entries.first { item in
                item.packageURL?.standardizedFileURL == url?.standardizedFileURL
            }
            return PackageConflictAnalyzer.PackageEvidence(
                entry: entry, report: report,
                manifest: manifestsByDigest[report.packageSHA256],
                displayLabel: report.fileName)
        }
    }

    private var packageConflictSection: some View {
        let findings = PackageConflictAnalyzer.analyze(conflictPackages)
        let severityFiltered =
            conflictSeverityFilter == "all"
            ? findings
            : findings.filter {
                $0.severity.rawValue == conflictSeverityFilter
            }
        let visible =
            conflictPackageFilter == "all"
            ? severityFiltered
            : severityFiltered.filter {
                $0.packageIDs.contains(conflictPackageFilter)
            }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let export =
            (try? encoder.encode(findings)).flatMap { data -> String? in
                guard data.count <= 2 * 1_024 * 1_024 else { return nil }
                return String(data: data, encoding: .utf8)
            } ?? "Conflict report exceeded the safe 2 MiB export limit; narrow the package set and retry."
        return Section("Package conflicts & review (\(findings.count))") {
            Text(
                "Findings combine inspected package evidence and Library lineage. Static observations are not proof of runtime incompatibility; missing evidence remains unknown."
            )
            .font(.caption).foregroundStyle(.secondary)
            Picker("Severity", selection: $conflictSeverityFilter) {
                Text("All").tag("all")
                ForEach(PackageConflictAnalyzer.Severity.allCases, id: \.rawValue) { severity in
                    Text(severity.rawValue.capitalized).tag(severity.rawValue)
                }
            }
            .pickerStyle(.menu)
            Picker("Package", selection: $conflictPackageFilter) {
                Text("All packages").tag("all")
                ForEach(conflictPackages, id: \.stableID) { package in
                    Text(package.displayLabel).tag(package.stableID)
                }
            }
            .pickerStyle(.menu)
            if findings.isEmpty {
                Label("No conflicts were observed in the inspected package set.", systemImage: "checkmark.circle")
                    .font(.footnote).foregroundStyle(Theme.success)
            } else if visible.isEmpty {
                ContentUnavailableView("No findings at this severity", systemImage: "line.3.horizontal.decrease.circle")
            } else {
                ForEach(visible) { finding in
                    DisclosureGroup {
                        Text(finding.explanation).font(.footnote)
                        LabeledContent("Certainty", value: finding.certainty.rawValue)
                        LabeledContent("Source", value: finding.source)
                        ForEach(Array(finding.evidence.enumerated()), id: \.offset) { item in
                            Text(item.element).font(.caption2.monospaced()).textSelection(.enabled)
                        }
                        Text("Next step · \(finding.recommendedAction)")
                            .font(.caption).foregroundStyle(.secondary)
                        if !finding.packageIDs.isEmpty {
                            Button("Select affected package(s) in comparison") {
                                let affected = conflictPackages.filter { finding.packageIDs.contains($0.stableID) }
                                if let first = affected.first?.report?.packageSHA256 {
                                    comparisonLeftDigest = first
                                }
                                if affected.count > 1 {
                                    comparisonRightDigest = affected[1].report?.packageSHA256
                                }
                            }
                            .disabled(
                                finding.packageIDs.allSatisfy { id in
                                    !conflictPackages.contains(where: { $0.stableID == id && $0.report != nil })
                                })
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Label(
                                "\(finding.severity.rawValue.capitalized) · \(finding.kind.rawValue)",
                                systemImage: finding.severity == .critical ? "exclamationmark.octagon.fill" : "exclamationmark.triangle"
                            )
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(finding.severity == .critical ? Theme.danger : Theme.warning)
                            Text("\(finding.component) · \(finding.packageLabels.joined(separator: ", "))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                ShareLink(item: export, subject: Text("KagiStore Package Conflict Review")) {
                    Label("Export conflict findings", systemImage: "square.and.arrow.up")
                }
            }
        }
    }

    private var comparisonSection: some View {
        let first = reports[0]
        let left = reports.first(where: { $0.packageSHA256 == comparisonLeftDigest }) ?? first
        let fallbackRight = reports.first(where: { $0.packageSHA256 != left.packageSHA256 }) ?? reports[1]
        let right = reports.first(where: { $0.packageSHA256 == comparisonRightDigest }) ?? fallbackRight
        let taskKey = left.packageSHA256 + "|" + right.packageSHA256
        return Section("Package comparison") {
            Picker(
                "Left package",
                selection: Binding(
                    get: { comparisonLeftDigest ?? first.packageSHA256 },
                    set: { comparisonLeftDigest = $0 })
            ) {
                ForEach(reports, id: \.packageSHA256) { report in
                    Text("\(report.fileName) · \(report.version) (\(report.build))")
                        .tag(report.packageSHA256)
                }
            }
            Picker(
                "Right package",
                selection: Binding(
                    get: { comparisonRightDigest ?? fallbackRight.packageSHA256 },
                    set: { comparisonRightDigest = $0 })
            ) {
                ForEach(reports, id: \.packageSHA256) { report in
                    Text("\(report.fileName) · \(report.version) (\(report.build))")
                        .tag(report.packageSHA256)
                }
            }
            Text("Each side is matched to its inspected package SHA-256; file labels do not supply comparison data.")
                .font(.caption).foregroundStyle(.secondary)

            if left.packageSHA256 == right.packageSHA256 {
                Label("Choose two different inspected packages.", systemImage: "arrow.left.arrow.right")
                    .font(.footnote).foregroundStyle(Theme.warning)
            } else if let packageComparison,
                packageComparison.leftSHA256 == left.packageSHA256,
                packageComparison.rightSHA256 == right.packageSHA256
            {
                LabeledContent(
                    "Complete package bytes",
                    value: packageComparison.packageBytesIdentical
                        ? "Identical SHA-256" : "Different SHA-256")
                LabeledContent("Inspected executable comparison", value: packageComparison.executableComparison.displayTitle)
                if packageComparison.provenanceConflict {
                    Label("Different publication provenance is recorded for these packages.", systemImage: "exclamationmark.triangle")
                        .font(.footnote).foregroundStyle(Theme.warning)
                }
                if packageComparison.metadataComparisonIncomplete || packageComparison.graphAnalysisIncomplete {
                    Label(
                        "Some bundle or dependency evidence was unavailable or exceeded safe analysis bounds.",
                        systemImage: "questionmark.circle"
                    )
                    .font(.caption).foregroundStyle(.secondary)
                }
                let riskFields: Set<String> = ["Bundle identifier", "Minimum OS", "Architectures"]
                let risky =
                    packageComparison.metadataDifferences.contains { riskFields.contains($0.field) }
                    || packageComparison.componentDifferences.contains {
                        ["Extension", "Framework", "Watch app", "Static dependency", "Run path"]
                            .contains($0.category)
                    }
                if risky {
                    Label(
                        "Bundle identity, deployment target, architecture, or nested-component changes may affect signing or compatibility. Review before replacing a retained package.",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(.footnote).foregroundStyle(Theme.warning)
                }
                ForEach(packageComparison.metadataDifferences) { difference in
                    comparisonRow(difference.field, difference.left ?? "Unavailable", difference.right ?? "Unavailable")
                }
                if !packageComparison.componentDifferences.isEmpty {
                    DisclosureGroup("Added, removed, or changed components (\(packageComparison.componentDifferences.count))") {
                        ForEach(packageComparison.componentDifferences) { difference in
                            VStack(alignment: .leading, spacing: 4) {
                                Label(
                                    "\(difference.change.rawValue.capitalized) · \(difference.category)",
                                    systemImage: componentChangeSymbol(difference.change)
                                )
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(difference.change == .changed ? Theme.warning : Theme.accent)
                                Text(difference.path).font(.caption2.monospaced()).textSelection(.enabled)
                                if let leftSummary = difference.leftSummary {
                                    Text("Left · \(leftSummary)").font(.caption2).foregroundStyle(.secondary)
                                }
                                if let rightSummary = difference.rightSummary {
                                    Text("Right · \(rightSummary)").font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                } else if !packageComparison.graphAnalysisIncomplete {
                    Label("No bundle or static dependency component changes were observed.", systemImage: "checkmark.circle")
                        .font(.caption).foregroundStyle(Theme.success)
                }
                if !packageComparison.identifierCollisions.isEmpty {
                    DisclosureGroup("Bundle identifier collisions (\(packageComparison.identifierCollisions.count))") {
                        ForEach(packageComparison.identifierCollisions) { collision in
                            VStack(alignment: .leading, spacing: 3) {
                                Label(
                                    "\(collision.side) package · \(collision.bundleIdentifier)",
                                    systemImage: "exclamationmark.triangle.fill"
                                )
                                .font(.caption.weight(.semibold)).foregroundStyle(Theme.warning)
                                ForEach(collision.bundlePaths, id: \.self) { path in
                                    Text(path).font(.caption2.monospaced()).foregroundStyle(.secondary)
                                }
                            }
                            .padding(.vertical, 3)
                        }
                    }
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
                    .task(id: taskKey) {
                        packageComparison = nil
                        comparisonError = nil
                        guard left.packageSHA256 != right.packageSHA256,
                            let leftURL = packageURLsByDigest[left.packageSHA256],
                            let rightURL = packageURLsByDigest[right.packageSHA256]
                        else {
                            comparisonError = "A distinct inspected package file is no longer available. Reinspect both packages."
                            environment.libraryManagementStore.record(
                                .comparePackages,
                                outcome: .failed, packageSHA256: left.packageSHA256,
                                sourceName: left.fileName, destinationName: right.fileName,
                                detail: "Comparison was unavailable because both current package files could not be verified.",
                                retryEligible: true)
                            return
                        }
                        let leftSource = PackageComparisonService.Source(
                            report: left,
                            packageURL: leftURL,
                            sourceProvenance: environment.libraryStore.entries.first(where: {
                                $0.packageURL?.standardizedFileURL == leftURL.standardizedFileURL
                            })?.sourceProvenance,
                            manifest: manifestsByDigest[left.packageSHA256])
                        let rightSource = PackageComparisonService.Source(
                            report: right,
                            packageURL: rightURL,
                            sourceProvenance: environment.libraryStore.entries.first(where: {
                                $0.packageURL?.standardizedFileURL == rightURL.standardizedFileURL
                            })?.sourceProvenance,
                            manifest: manifestsByDigest[right.packageSHA256])
                        do {
                            packageComparison = try await PackageComparisonService.compareInBackground(
                                leftSource, rightSource)
                            environment.libraryManagementStore.record(
                                .comparePackages,
                                outcome: .succeeded, packageSHA256: left.packageSHA256,
                                sourceName: left.fileName, destinationName: right.fileName,
                                detail:
                                    "Compared two inspected packages. The result is static evidence only; it does not assert runtime compatibility."
                            )
                        } catch is CancellationError {
                            environment.libraryManagementStore.record(
                                .comparePackages,
                                outcome: .cancelled, packageSHA256: left.packageSHA256,
                                sourceName: left.fileName, destinationName: right.fileName,
                                detail: "Package comparison was cancelled.", retryEligible: true)
                            return
                        } catch {
                            comparisonError = "Comparison stopped: \(error.localizedDescription)"
                            environment.libraryManagementStore.record(
                                .comparePackages,
                                outcome: .failed, packageSHA256: left.packageSHA256,
                                sourceName: left.fileName, destinationName: right.fileName,
                                detail: "Package comparison failed: \(error.localizedDescription)", retryEligible: true)
                        }
                    }
            }
            Text(
                "Static dependency observations do not establish runtime dependency resolution, app compatibility, signature authenticity, or signing authorization."
            )
            .font(.caption).foregroundStyle(.secondary)
        }
        .onChange(of: comparisonLeftDigest) { _, _ in
            packageComparison = nil
            comparisonError = nil
        }
        .onChange(of: comparisonRightDigest) { _, _ in
            packageComparison = nil
            comparisonError = nil
        }
    }

    private func componentChangeSymbol(_ change: PackageComparison.ComponentChange) -> String {
        switch change {
        case .added: "plus.circle"
        case .removed: "minus.circle"
        case .changed: "arrow.triangle.2.circlepath"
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
                errorMessage =
                    environment.importStatus
                    ?? "The package could not be added to the Library."
            }
            importingDigest = nil
        }
    }

    private func thinningKey(_ digest: String, _ architecture: String) -> String {
        digest + ":" + architecture
    }

    private func thinPackage(
        _ sourceURL: URL,
        report: IPAInspectionReport,
        retaining architecture: String
    ) {
        let key = thinningKey(report.packageSHA256, architecture)
        guard !thinningInProgress.contains(key) else { return }
        thinningInProgress.insert(key)
        thinningErrors[key] = nil
        let hasScope = sourceURL.startAccessingSecurityScopedResource()
        let outputDirectory = AppEnvironment.workspaceDirectory
            .appendingPathComponent("ThinnedPackages", isDirectory: true)
        let outputURL = outputDirectory.appendingPathComponent(
            "\(sourceURL.deletingPathExtension().lastPathComponent)-\(architecture)-\(UUID().uuidString).ipa")
        let task = Task { @MainActor in
            defer {
                if hasScope { sourceURL.stopAccessingSecurityScopedResource() }
                thinningInProgress.remove(key)
                thinningTasks[key] = nil
            }
            do {
                let result = try await IPAArchitectureThinner().thin(
                    inputURL: sourceURL,
                    retaining: architecture,
                    to: outputURL)
                var results = thinnedURLsByDigest[report.packageSHA256] ?? [:]
                results[architecture] = result.outputURL
                thinnedURLsByDigest[report.packageSHA256] = results
            } catch {
                thinningErrors[key] = error.localizedDescription
            }
        }
        thinningTasks[key] = task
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
                        result:
                            "Every extracted ZIP member passed path, size, supported-compression and CRC validation under the standard archive budget. The source IPA remains unchanged; extraction output is private and is not an installed or re-signed package."
                    )
                    reports[index] = updated
                }
            } catch {
                errorMessage = error.localizedDescription
            }
            validatingDigest = nil
            environment.refreshDurableExtractionSessions()
        }
    }

    private func inspectSelectedRetainedPackages() {
        let chosen = retainedPackageEntries.filter {
            selectedRetainedEntryIDs.contains($0.bundleIdentifier)
        }.compactMap(\.packageURL)
        guard !chosen.isEmpty else { return }
        let existing = reports.compactMap { packageURLsByDigest[$0.packageSHA256] }
        var seen = Set<URL>()
        let combined = (existing + chosen).filter { seen.insert($0.standardizedFileURL).inserted }
        selectedRetainedEntryIDs.removeAll()
        inspectPackages(combined)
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
        let boundedPackages = Array(packages.prefix(maximumInspectedPackages))
        if packages.count > maximumInspectedPackages {
            errorMessage = "Inspection is limited to the first 16 selected packages per run."
        }
        scopedURLs.forEach { $0.stopAccessingSecurityScopedResource() }
        scopedURLs.removeAll()
        packageURLsByDigest.removeAll()
        packageComparison = nil
        comparisonError = nil
        comparisonLeftDigest = nil
        comparisonRightDigest = nil
        conflictSeverityFilter = "all"
        conflictPackageFilter = "all"
        manifestsByDigest.removeAll()
        healthByDigest.removeAll()
        batchResults = []
        batchProgress = nil
        isInspecting = true
        reports = []
        failures = []
        selectedRetainedEntryIDs.removeAll()
        inspectionTask = Task { @MainActor in
            for url in boundedPackages {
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
                    if comparisonLeftDigest == nil {
                        comparisonLeftDigest = report.packageSHA256
                    } else if comparisonRightDigest == nil,
                        comparisonLeftDigest != report.packageSHA256
                    {
                        comparisonRightDigest = report.packageSHA256
                    }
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
