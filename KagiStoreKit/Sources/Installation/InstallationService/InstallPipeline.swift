//
//  InstallPipeline.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// One install run, from source to delivery.
///
/// The pipeline is a single coroutine that walks the stages in order and
/// reports `InstallProgress` after each step. Every dependency —
/// downloads, signing, delivery — arrives injected, which keeps the stage
/// logic unit-testable without a network, a keychain, or a device.
public actor InstallPipeline {
    /// Download stage: fetches a remote package into the workspace.
    public typealias Downloader = @Sendable (InstallRequest, URL) async throws -> Void
    /// Delivery stage: hands a signed package to the channel and returns a
    /// channel receipt when an externally observable result exists.
    public typealias Deliverer = @Sendable (
        URL, InstallRequest, UUID, InstallProgressReporter
    ) async throws -> InstallDeliveryResult?

    /// A sendable reference to the live progress callback. Passing a reference
    /// instead of a nested closure keeps delivery adapters free to retain and
    /// invoke progress safely across asynchronous provider callbacks.
    public final class InstallProgressReporter: @unchecked Sendable {
        private let handler: @Sendable (Double, String?) -> Void

        public init(handler: @escaping @Sendable (Double, String?) -> Void) {
            self.handler = handler
        }

        public func report(_ fraction: Double, _ detail: String?) {
            handler(fraction, detail)
        }
    }
    /// App-specific admission check run before identity lookup or signing.
    public typealias DeliveryPreflight = @Sendable (InstallRequest) async throws -> Void

    /// The signing identity store the pipeline draws from.
    public struct SigningMaterial: Sendable {
        public let identity: PKCS12Identity
        public let profile: ProvisioningProfile
        public let extensionProfiles: [ProvisioningProfile]
        public let revocationStatus: RevocationStatus?

        public init(
            identity: PKCS12Identity, profile: ProvisioningProfile,
            extensionProfiles: [ProvisioningProfile] = [],
            revocationStatus: RevocationStatus? = nil
        ) {
            self.identity = identity
            self.profile = profile
            self.extensionProfiles = extensionProfiles
            self.revocationStatus = revocationStatus
        }
    }

    /// Supplies signing material for a request, or throws when none fits.
    public typealias MaterialProvider = @Sendable (InstallRequest) async throws -> SigningMaterial

    /// Explicit signer for tests and callers with a fixed policy;
    /// `nil` resolves per request through `SignerSelector`.
    private let signer: CodeSigner?
    private let signingConfiguration: SigningConfiguration
    private let signingPolicyStore: SigningPolicyStore?
    private let inspector: IPAInspector
    private let download: Downloader
    private let deliver: Deliverer
    private let preflightDelivery: DeliveryPreflight
    private let material: MaterialProvider
    private let log: StoreLog

    private var progressHandler: (@Sendable (InstallProgress) -> Void)?
    private var signingCompletionHandler: (@Sendable (SigningResult) async -> Void)?

    public init(
        signer: CodeSigner? = nil,
        configuration: SigningConfiguration = .default,
        signingPolicyStore: SigningPolicyStore? = nil,
        inspector: IPAInspector = IPAInspector(),
        download: @escaping Downloader = InstallPipeline.defaultDownload,
        deliver: @escaping Deliverer = InstallPipeline.defaultDeliver,
        preflightDelivery: @escaping DeliveryPreflight = { _ in },
        material: @escaping MaterialProvider,
        log: StoreLog = .shared
    ) {
        self.signer = signer
        self.signingConfiguration = configuration
        self.signingPolicyStore = signingPolicyStore
        self.inspector = inspector
        self.download = download
        self.deliver = deliver
        self.preflightDelivery = preflightDelivery
        self.material = material
        self.log = log
    }

    /// Installs progress listener; called off the main actor.
    public func onProgress(_ handler: @escaping @Sendable (InstallProgress) -> Void) {
        progressHandler = handler
    }

    /// Observes a fully signed and verified artifact before the delivery stage.
    /// This lets signing history distinguish a successful signature from a
    /// later export/OTA/device-delivery failure.
    public func onSigningCompleted(
        _ handler: @escaping @Sendable (SigningResult) async -> Void
    ) {
        signingCompletionHandler = handler
    }

    /// Runs the pipeline to completion, reporting stage transitions.
    /// Throws `InstallFailure` when a stage cannot proceed.
    public func run(
        _ request: InstallRequest,
        operationID: UUID = UUID()
    ) async throws -> SigningResult {
        let policySnapshot =
            request.signingPolicy
            ?? signingPolicyStore?.snapshot()
            ?? SigningPolicySnapshot(configuration: signingConfiguration)
        log.info("install", "Operation \(operationID.uuidString) started")
        try Task.checkCancellation()
        // Refuse an unavailable delivery mode before resolving credentials,
        // downloading, or signing anything.
        do {
            try await preflightDelivery(request)
        } catch {
            log.capture(
                error, category: "install.preflight", context: "Delivery preflight",
                operationID: operationID)
            throw error
        }
        try Task.checkCancellation()
        if case .remote(let url) = request.source {
            guard url.scheme?.lowercased() == "https", url.host != nil,
                url.user == nil, url.password == nil
            else {
                throw InstallFailure.invalidPackage(
                    "Remote packages must use an HTTPS URL without embedded credentials.")
            }
        }
        report(.validating, progress: 0, detail: nil)

        // Stage 0 — the single identity rule, before any download row
        // exists: resolve the material now (bundle hints arrive after
        // inspection anyway) so a refused identity never queues a
        // transfer that could not be signed.
        let admitted: SigningMaterial
        do {
            admitted = try await material(request)
        } catch {
            log.capture(
                error, category: "install.signing-material",
                context: "Initial signing material resolution", operationID: operationID)
            throw error
        }
        let admission = DownloadAdmission(registering: admitted.identity)
        try admit(admission, candidate: admitted.identity)
        try Task.checkCancellation()

        // Stage 1 — materialize the package.
        let packageURL: URL
        switch request.source {
        case .local(let url):
            guard FileManager.default.fileExists(atPath: url.path) else {
                throw InstallFailure.invalidPackage("file not found: \(url.lastPathComponent)")
            }
            packageURL = url
            report(.validating, progress: 1, detail: url.lastPathComponent)

        case .remote(let url):
            report(.downloading, progress: 0, detail: url.host)
            let sourceName = URL(fileURLWithPath: url.lastPathComponent)
                .lastPathComponent
            let safeName =
                sourceName.isEmpty || sourceName == "." || sourceName == ".."
                ? "package.ipa" : sourceName
            let destination = request.workspaceDirectory
                .appendingPathComponent("InstallDownloads", isDirectory: true)
                .appendingPathComponent("\(UUID().uuidString)-\(safeName)")
            do {
                try await download(request, destination)
            } catch is CancellationError {
                throw InstallFailure.cancelled
            } catch let failure as InstallFailure {
                throw failure
            } catch {
                log.capture(error, category: "install.download", context: "Package download", operationID: operationID)
                throw InstallFailure.downloadFailed(error.localizedDescription)
            }
            packageURL = destination
            report(.downloading, progress: 1, detail: nil)
        }

        try Task.checkCancellation()
        if let expectedSourceSHA256 = request.expectedSourceSHA256 {
            let actual = try Self.artifactSHA256(at: packageURL)
            guard actual.caseInsensitiveCompare(expectedSourceSHA256) == .orderedSame else {
                throw InstallFailure.invalidPackage(
                    "The package bytes changed after inspection. Reopen signing preparation and review the current package.")
            }
        }
        // Stage 2 — look inside before touching anything expensive.
        report(.inspecting, progress: 0, detail: nil)
        let appInfo: AppBundleInfo
        do {
            appInfo = try inspector.inspect(contentsOf: packageURL)
        } catch {
            log.capture(error, category: "install.preflight", context: "Package inspection", operationID: operationID)
            throw InstallFailure.invalidPackage(error.localizedDescription)
        }
        // Preflight before any material is spent: structure,
        // executables, and hostile paths in the untrusted archive.
        let preflight = PreflightCheck.check(url: packageURL)
        if let problem = preflight.first {
            throw InstallFailure.invalidPackage(problem.message)
        }
        if request.expectedBundleIdentifier != nil || request.expectedVersion != nil {
            guard let expectedBundleIdentifier = request.expectedBundleIdentifier,
                let expectedVersion = request.expectedVersion,
                ExpectedPackageIdentity(
                    bundleIdentifier: expectedBundleIdentifier,
                    version: expectedVersion
                ).matches(
                    bundleIdentifier: appInfo.bundleIdentifier,
                    version: appInfo.versionString)
            else {
                throw InstallFailure.invalidPackage(
                    "The inspected package bundle identifier or version does not match the selected source release.")
            }
        }
        report(.inspecting, progress: 1, detail: appInfo.displayName)

        try Task.checkCancellation()
        // Stage 3 — sign with the material the provider selected.
        // The provider runs again so the object that signs is checked
        // against the object admitted before the download: a re-import
        // mid-transfer replaces the stored instance and must not slip
        // through on certificate bytes alone.
        report(.signing, progress: 0, detail: appInfo.displayName)
        let signing: SigningMaterial
        do {
            signing = try await material(request)
        } catch let failure as InstallFailure {
            throw failure
        } catch {
            log.capture(error, category: "install.signing-material", context: "Signing material selection", operationID: operationID)
            throw InstallFailure.identityUnavailable(error.localizedDescription)
        }
        try admit(admission, candidate: signing.identity)

        // The bundle ID is now known. Select the most-specific profile from
        // verified profiles authorized for this exact identity.
        let expectedIdentifier =
            request.edits?
            .resolvedBundleIdentifier(current: appInfo.bundleIdentifier)
            ?? appInfo.bundleIdentifier
        let candidateProfiles = [signing.profile] + signing.extensionProfiles
        let coveringMainProfiles = candidateProfiles.filter {
            $0.isValid() && $0.covers(bundleIdentifier: expectedIdentifier)
        }
        let selectedProfile: ProvisioningProfile
        if let requestedUUID = request.profileAssignments[expectedIdentifier] {
            let selectedMatches = candidateProfiles.filter { $0.uuid == requestedUUID }
            guard selectedMatches.count == 1, let selected = selectedMatches.first,
                selected.isValid(), selected.covers(bundleIdentifier: expectedIdentifier),
                selected.developerCertificates.contains(signing.identity.certificateDER),
                selected.matches(teamIdentifier: signing.identity.teamIdentifier ?? "")
            else {
                throw InstallFailure.profileRejected(
                    "The selected profile is expired, untrusted, mismatched, or does not cover \(expectedIdentifier). Choose a current profile authorized for this identity."
                )
            }
            selectedProfile = selected
        } else if let selected = ProfileProvisioner.bestMatch(
            in: coveringMainProfiles.filter {
                $0.developerCertificates.contains(signing.identity.certificateDER)
                    && $0.matches(teamIdentifier: signing.identity.teamIdentifier ?? "")
            }, for: expectedIdentifier)
        {
            selectedProfile = selected
        } else {
            throw InstallFailure.profileRejected(
                "No unique verified profile for this certificate covers \(expectedIdentifier). Select a matching profile in Signing Studio or import one in Certificates."
            )
        }
        guard candidateProfiles.filter({ $0.uuid == selectedProfile.uuid }).count == 1 else {
            throw InstallFailure.profileRejected(
                "The selected profile UUID is ambiguous in the current signing material.")
        }
        let selectedExtensionProfiles = candidateProfiles.filter {
            $0.uuid != selectedProfile.uuid
        }

        let signedURL = request.workspaceDirectory
            .appendingPathComponent("signed-\(appInfo.bundleIdentifier).ipa")
        var outcome: SigningResult
        let signingProgressHandler = progressHandler
        do {
            let signRequest = SigningRequest(
                inputURL: packageURL,
                outputURL: signedURL,
                identity: signing.identity,
                profile: selectedProfile,
                revocationStatus: signing.revocationStatus,
                deviceUDID: request.deviceUDID,
                entitlementOverrides: try request.entitlementOverrides.propertyListValues(),
                increaseMemoryLimit: request.increaseMemoryLimit,
                edits: request.edits,
                injections: request.injections,
                injectionOptions: request.injectionOptions,
                appGroups: request.appGroups,
                extensionProfiles: selectedExtensionProfiles,
                profileAssignments: request.profileAssignments,
                progressHandler: { update in
                    let detail = update.detail ?? update.stage.rawValue
                    let progress = InstallProgress(
                        stage: .signing,
                        fraction: InstallProgress.fraction(
                            for: .signing, stageProgress: update.fraction),
                        detail: detail)
                    signingProgressHandler?(progress)
                })
            // Signer choice is capability-driven: an injected signer
            // wins; otherwise one compatible backend is selected before
            // execution. Capability fallback never retries a failed signing
            // or authorization stage with another backend.
            if let signer {
                outcome = try await signer.sign(signRequest)
            } else {
                let run = try await SignerSelector().run(
                    for: signRequest, configuration: policySnapshot.configuration)
                outcome = run.result
                log.info("install", run.report.summary)
            }
        } catch let failure as StoreError {
            if case .cancelled = failure { throw InstallFailure.cancelled }
            throw InstallFailure.signingFailed(failure.errorDescription ?? "unknown")
        }
        let certificateFingerprint = SHA256.hash(signing.identity.certificateDER)
            .map { String(format: "%02x", $0) }
            .joined()
        outcome = outcome.withMetadata(
            displayName: appInfo.displayName,
            version: appInfo.versionString,
            backendID: outcome.backendID ?? signer?.id.rawValue,
            backendName: outcome.backendName ?? signer?.displayName,
            certificateFingerprint: certificateFingerprint,
            certificateName: signing.identity.label,
            presetID: request.signingPresetID ?? policySnapshot.presetID,
            presetName: request.signingPresetName ?? policySnapshot.presetName,
            executedBackendID: outcome.executedBackendID ?? signer?.id.rawValue,
            executedBackendName: outcome.executedBackendName ?? signer?.displayName)
        await signingCompletionHandler?(outcome)
        try Task.checkCancellation()
        report(.signing, progress: 1, detail: "\(outcome.signedImageCount) images")

        // Stage 4 — deliver through the chosen channel.
        report(.packaging, progress: 1, detail: nil)
        report(.delivering, progress: 0, detail: request.channel.rawValue)
        let deliveryResult: InstallDeliveryResult?
        do {
            let deliveryProgressHandler = progressHandler
            let reporter = InstallProgressReporter { fraction, stage in
                deliveryProgressHandler?(
                    InstallProgress(
                        stage: .delivering,
                        fraction: InstallProgress.fraction(
                            for: .delivering, stageProgress: fraction),
                        detail: stage ?? "Installing on device"))
            }
            deliveryResult = try await deliver(signedURL, request, operationID, reporter)
        } catch is CancellationError {
            throw InstallFailure.cancelled
        } catch {
            log.capture(error, category: "install.delivery", context: "Artifact delivery", operationID: operationID)
            throw InstallFailure.deliveryFailed(error.localizedDescription)
        }
        try Task.checkCancellation()
        guard
            Self.hasValidDeliveryReceipt(
                deliveryResult, for: request.channel, signedArtifactURL: signedURL,
                expectedDeviceUDID: request.deviceUDID)
        else {
            throw InstallFailure.channelUnavailable(
                "The selected delivery channel did not provide a valid completion receipt. No installation success was recorded.")
        }

        report(.finished, progress: 1, detail: outcome.bundleIdentifier)
        log.info("install", "Delivery stage completed for \(outcome.bundleIdentifier) via \(request.channel.rawValue)")
        return outcome.withDeliveryResult(deliveryResult)
    }

    // MARK: - Reporting

    /// Applies the admission rule, mapping a typed refusal onto the
    /// install failure the pipeline already speaks.
    private func admit(
        _ admission: DownloadAdmission,
        candidate: PKCS12Identity?
    ) throws {
        do {
            try admission.admit(candidate).get()
        } catch let refusal as DownloadAdmission.Refusal {
            throw InstallFailure.identityUnavailable(refusal.detail)
        }
    }

    static func hasValidDeliveryReceipt(
        _ receipt: InstallDeliveryResult?, for channel: InstallRequest.Channel,
        signedArtifactURL: URL, expectedDeviceUDID: String? = nil
    ) -> Bool {
        guard let receipt,
            let expectedDigest = try? artifactSHA256(at: signedArtifactURL),
            receipt.artifactSHA256 == expectedDigest
        else { return false }

        switch (channel, receipt) {
        case (.export, .exported(let exportedURL, let receiptDigest)),
            (.ota, .otaFallbackExported(let exportedURL, let receiptDigest, _)):
            guard receiptDigest == expectedDigest,
                exportedURL.isFileURL,
                let values = try? exportedURL.resourceValues(
                    forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                values.isRegularFile == true, values.isSymbolicLink != true,
                let exportedDigest = try? artifactSHA256(at: exportedURL)
            else { return false }
            return exportedDigest == expectedDigest
        case (.ota, .otaHandoffOpened(let handoffURL, let receiptDigest)):
            return receiptDigest == expectedDigest
                && handoffURL.scheme?.lowercased() == "itms-services"
                && handoffURL.host == nil
        case (.tunnel, .deviceInstalled(let deviceUDID, let receiptDigest)):
            guard let expectedDeviceUDID, !expectedDeviceUDID.isEmpty else { return false }
            return deviceUDID.caseInsensitiveCompare(expectedDeviceUDID) == .orderedSame
                && receiptDigest == expectedDigest
        case (.tunnel, _), (.export, _), (.ota, _):
            return false
        }
    }

    /// Compatibility entry point for delivery receipt validation.
    /// The digest implementation is shared with inspection and signing.
    public static func artifactSHA256(at url: URL) throws -> String {
        do {
            return try ArtifactDigest.sha256(at: url)
        } catch ArtifactDigestError.notRegularFile {
            throw InstallFailure.deliveryFailed("delivery artifact is not a regular file")
        }
    }

    public static func artifactSHA256(of data: Data) -> String {
        ArtifactDigest.sha256(of: data)
    }

    private func report(_ stage: InstallStage, progress: Double, detail: String?) {
        let overall = InstallProgress.fraction(for: stage, stageProgress: progress)
        let update = InstallProgress(stage: stage, fraction: overall, detail: detail)
        progressHandler?(update)
    }

    // MARK: - Default stage implementations

    /// Downloads with resume support and progress forwarded to the caller.
    public static let defaultDownload: Downloader = { installRequest, destination in
        guard case .remote(let url) = installRequest.source else {
            throw InstallFailure.invalidPackage("local packages cannot enter the remote downloader")
        }
        let manager = DownloadManager()
        let request = DownloadRequest(
            url: url, destination: destination,
            expectedChecksum: installRequest.expectedChecksum,
            expectedSize: installRequest.expectedSize)
        try Task.checkCancellation()
        let id = await manager.enqueue(request)
        try await withTaskCancellationHandler {
            while true {
                try Task.checkCancellation()
                guard let state = await manager.state(of: id) else {
                    throw InstallFailure.downloadFailed("queue lost the request")
                }
                switch state {
                case .finished:
                    return
                case .failed(let message):
                    throw InstallFailure.downloadFailed(message)
                case .cancelled:
                    throw InstallFailure.cancelled
                default:
                    try await Task.sleep(nanoseconds: 100_000_000)
                }
            }
        } onCancel: {
            Task { await manager.cancel(id) }
        }
    }

    /// Default delivery routes packages to the workspace for the channel's
    /// own handler; the app-level composition supplies real delivery.
    public static let defaultDeliver: Deliverer = { url, request, _, _ in
        switch request.channel {
        case .export:
            // Export is complete once the file exists where the caller can
            // hand it to Files; nothing else to do here.
            guard FileManager.default.fileExists(atPath: url.path) else {
                throw InstallFailure.deliveryFailed("signed package missing")
            }
            return .exported(
                url, sha256: try InstallPipeline.artifactSHA256(at: url))
        case .tunnel, .ota:
            // Real transport lives in the device layer; the app wires it in.
            throw InstallFailure.channelUnavailable(
                "\(request.channel.rawValue) channel is not configured")
        }
    }
}
