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
    /// Delivery stage: hands a signed package to the channel.
    public typealias Deliverer = @Sendable (URL, InstallRequest.Channel) async throws -> Void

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
    private let inspector: IPAInspector
    private let download: Downloader
    private let deliver: Deliverer
    private let material: MaterialProvider
    private let log: StoreLog

    private var progressHandler: (@Sendable (InstallProgress) -> Void)?

    public init(
        signer: CodeSigner? = nil,
        configuration: SigningConfiguration = .default,
        inspector: IPAInspector = IPAInspector(),
        download: @escaping Downloader = InstallPipeline.defaultDownload,
        deliver: @escaping Deliverer = InstallPipeline.defaultDeliver,
        material: @escaping MaterialProvider,
        log: StoreLog = .shared
    ) {
        self.signer = signer
        self.signingConfiguration = configuration
        self.inspector = inspector
        self.download = download
        self.deliver = deliver
        self.material = material
        self.log = log
    }

    /// Installs progress listener; called off the main actor.
    public func onProgress(_ handler: @escaping @Sendable (InstallProgress) -> Void) {
        progressHandler = handler
    }

    /// Runs the pipeline to completion, reporting stage transitions.
    /// Throws `InstallFailure` when a stage cannot proceed.
    public func run(_ request: InstallRequest) async throws -> SigningResult {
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
        let admitted = try await material(request)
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
                throw InstallFailure.downloadFailed(error.localizedDescription)
            }
            packageURL = destination
            report(.downloading, progress: 1, detail: nil)
        }

        try Task.checkCancellation()
        // Stage 2 — look inside before touching anything expensive.
        report(.inspecting, progress: 0, detail: nil)
        let appInfo: AppBundleInfo
        do {
            appInfo = try inspector.inspect(contentsOf: packageURL)
        } catch {
            throw InstallFailure.invalidPackage(error.localizedDescription)
        }
        // Preflight before any material is spent: structure,
        // executables, and hostile paths in the untrusted archive.
        let preflight = PreflightCheck.check(url: packageURL)
        if let problem = preflight.first {
            throw InstallFailure.invalidPackage(problem.message)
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
        guard
            let selectedProfile = ProfileProvisioner.bestMatch(
                in: candidateProfiles, for: expectedIdentifier),
            selectedProfile.developerCertificates.contains(signing.identity.certificateDER)
        else {
            throw InstallFailure.profileRejected(
                "No verified profile for this certificate covers \(expectedIdentifier).")
        }
        let selectedExtensionProfiles = candidateProfiles.filter {
            $0.uuid != selectedProfile.uuid
        }

        let signedURL = request.workspaceDirectory
            .appendingPathComponent("signed-\(appInfo.bundleIdentifier).ipa")
        let outcome: SigningResult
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
                extensionProfiles: selectedExtensionProfiles)
            // Signer choice is capability-driven: an injected signer
            // wins with no fallback, otherwise the selector runs the
            // request — walking compatible backends when the
            // configuration allows it — and fails closed when nothing
            // qualifies.
            if let signer {
                outcome = try await signer.sign(signRequest)
            } else {
                let run = try await SignerSelector().run(
                    for: signRequest, configuration: signingConfiguration)
                outcome = run.result
                log.info("install", run.report.summary)
            }
        } catch let failure as StoreError {
            if case .cancelled = failure { throw InstallFailure.cancelled }
            throw InstallFailure.signingFailed(failure.errorDescription ?? "unknown")
        }
        try Task.checkCancellation()
        report(.signing, progress: 1, detail: "\(outcome.signedImageCount) images")

        // Stage 4 — deliver through the chosen channel.
        report(.packaging, progress: 1, detail: nil)
        report(.delivering, progress: 0, detail: request.channel.rawValue)
        do {
            try await deliver(signedURL, request.channel)
        } catch is CancellationError {
            throw InstallFailure.cancelled
        } catch {
            throw InstallFailure.deliveryFailed(error.localizedDescription)
        }
        try Task.checkCancellation()

        report(.finished, progress: 1, detail: outcome.bundleIdentifier)
        log.info("install", "Delivered \(outcome.bundleIdentifier) via \(request.channel.rawValue)")
        return outcome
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
    public static let defaultDeliver: Deliverer = { url, channel in
        switch channel {
        case .export:
            // Export is complete once the file exists where the caller can
            // hand it to Files; nothing else to do here.
            guard FileManager.default.fileExists(atPath: url.path) else {
                throw InstallFailure.deliveryFailed("signed package missing")
            }
        case .tunnel, .ota:
            // Real transport lives in the device layer; the app wires it in.
            throw InstallFailure.channelUnavailable(
                "\(channel.rawValue) channel is not configured")
        }
    }
}
