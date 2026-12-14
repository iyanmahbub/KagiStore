// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import Signing
import Storage

/// KagiStore's certificate signing coordinator with verified OCSP and atomic artifact publication.
public actor CoreCodeSigner {
    /// Compact compatibility configuration for clients that only customize core bundle metadata.
    public struct Configuration: Sendable {
        public let bundleIdentifier: String
        public let displayName: String
        public let version: String
        public let entitlementsXML: String?

        public init(
            bundleIdentifier: String,
            displayName: String,
            version: String,
            entitlementsXML: String? = nil
        ) {
            self.bundleIdentifier = bundleIdentifier
            self.displayName = displayName
            self.version = version
            self.entitlementsXML = entitlementsXML
        }

        var signingConfiguration: SigningConfiguration {
            SigningConfiguration(
                customBundleIdentifier: bundleIdentifier,
                customDisplayName: displayName,
                customVersion: version,
                customEntitlementsXML: entitlementsXML
            )
        }
    }

    public enum PipelineError: Error, LocalizedError {
        case liveRevocationCheckFailed(RevocationStatus)
        case revokedCertificateBlocked
        case revocationConfirmationRequired

        public var errorDescription: String? {
            switch self {
            case .liveRevocationCheckFailed(let status):
                "Core signing could not verify the signing certificate as valid (\(status.displayTitle))."
            case .revokedCertificateBlocked:
                "Signing stopped because Apple OCSP reports this certificate as revoked. Change the policy only if you accept the risk."
            case .revocationConfirmationRequired:
                "Apple OCSP reports this certificate as revoked. Confirm the risk before retrying the signing request."
            }
        }
    }

    private struct SigningInput: Sendable {
        let ipaURL: URL
        let p12Data: Data
        let p12Password: String
        let mobileProvisionData: Data
        let configuration: SigningConfiguration
        let hostOSVersion: String
        let deviceUDID: String?
    }

    private let standardFallback: CertificateSigningService
    private let revocationChecker: OCSPRevocationChecker
    private let requireLiveRevocationCheck: Bool
    private let verifySignedArtifact: Bool
    private let coreExperimentalNativeCMS: Bool

    public init(
        standardFallback: CertificateSigningService = CertificateSigningService(),
        revocationChecker: OCSPRevocationChecker = OCSPRevocationChecker(),
        requireLiveRevocationCheck: Bool = true,
        verifySignedArtifact: Bool = true,
        coreExperimentalNativeCMS: Bool = false
    ) {
        self.standardFallback = standardFallback
        self.revocationChecker = revocationChecker
        self.requireLiveRevocationCheck = requireLiveRevocationCheck
        self.verifySignedArtifact = verifySignedArtifact
        self.coreExperimentalNativeCMS = coreExperimentalNativeCMS
    }

    // Legacy compatibility entry point.
    // swiftlint:disable:next function_parameter_count
    public func signIPA(
        at ipaURL: URL,
        p12Data: Data,
        p12Password: String,
        mobileProvisionData: Data,
        configuration: Configuration,
        outputDirectory: URL
    ) async throws -> URL {
        let artifact = try await signIPA(
            at: ipaURL,
            p12Data: p12Data,
            p12Password: p12Password,
            mobileProvisionData: mobileProvisionData,
            configuration: configuration.signingConfiguration,
            outputDirectory: outputDirectory
        )
        return artifact.signedIPAURL
    }

    // This mirrors the shared Signing request contract so all engines receive identical inputs.
    // swiftlint:disable:next function_parameter_count
    public func signIPA(
        at ipaURL: URL,
        p12Data: Data,
        p12Password: String,
        mobileProvisionData: Data,
        configuration: SigningConfiguration,
        hostOSVersion: String = "18.0",
        deviceUDID: String? = nil,
        revocationStatus: RevocationStatus? = nil,
        outputDirectory: URL? = nil,
        revocationPolicy: RevokedCertificateSigningPolicy = .warn,
        confirmedRevoked: Bool = false
    ) async throws -> SignedArchiveArtifact {
        let input = SigningInput(
            ipaURL: ipaURL,
            p12Data: p12Data,
            p12Password: p12Password,
            mobileProvisionData: mobileProvisionData,
            configuration: configuration,
            hostOSVersion: hostOSVersion,
            deviceUDID: deviceUDID
        )
        let status = try await verifiedRevocationStatus(
            for: input,
            cachedStatus: revocationStatus,
            policy: revocationPolicy,
            confirmedRevoked: confirmedRevoked
        )
        guard let outputDirectory else {
            return try await signWithoutPublicationTransaction(input, status: status)
        }
        return try await signAtomically(input, status: status, outputDirectory: outputDirectory)
    }

    private func verifiedRevocationStatus(
        for input: SigningInput,
        cachedStatus: RevocationStatus?,
        policy: RevokedCertificateSigningPolicy,
        confirmedRevoked: Bool
    ) async throws -> RevocationStatus {
        let status: RevocationStatus
        if requireLiveRevocationCheck {
            status = await revocationChecker.checkPKCS12(
                data: input.p12Data,
                password: input.p12Password,
                mobileProvisionData: input.mobileProvisionData
            )
        } else {
            status = cachedStatus ?? .unknown
        }
        if case .revoked = status {
            switch policy.decision(for: status, confirmed: confirmedRevoked) {
            case .blocked: throw PipelineError.revokedCertificateBlocked
            case .confirmationRequired: throw PipelineError.revocationConfirmationRequired
            case .proceed:
                await DiagnosticLogger.shared.record(
                    domain: .certificates,
                    operation: "core-signing-ocsp",
                    stage: "revoked-policy-override",
                    severity: .warning,
                    humanSummary: "Signing continued with a revoked certificate under the selected policy.",
                    technicalDetail: status.displayTitle
                )
                return .unknown
            }
        }
        await DiagnosticLogger.shared.record(
            domain: .certificates,
            operation: "core-signing-ocsp",
            stage: status == .valid ? "verified" : "verification-failed",
            severity: status == .valid ? .info : .error,
            humanSummary: "Core engine live certificate revocation verification completed.",
            technicalDetail: status.displayTitle
        )
        guard status == .valid else { throw PipelineError.liveRevocationCheckFailed(status) }
        return status
    }

    private func signWithoutPublicationTransaction(
        _ input: SigningInput,
        status: RevocationStatus
    ) async throws -> SignedArchiveArtifact {
        let artifact = try await performStandardSigning(input, status: status, outputDirectory: nil)
        if verifySignedArtifact || coreExperimentalNativeCMS {
            try await CoreSigningIntegrityVerifier.verifyIPA(at: artifact.signedIPAURL)
        }
        return artifact
    }

    private func signAtomically(
        _ input: SigningInput,
        status: RevocationStatus,
        outputDirectory: URL
    ) async throws -> SignedArchiveArtifact {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let transactionDirectory = outputDirectory.appendingPathComponent(
            ".core-signing-\(UUID().uuidString)",
            isDirectory: true
        )
        try fileManager.createDirectory(at: transactionDirectory, withIntermediateDirectories: false)
        defer { try? fileManager.removeItem(at: transactionDirectory) }

        let staged = try await performStandardSigning(input, status: status, outputDirectory: transactionDirectory)
        if verifySignedArtifact || coreExperimentalNativeCMS {
            try await CoreSigningIntegrityVerifier.verifyIPA(at: staged.signedIPAURL)
        }
        let destination = uniqueDestination(for: staged.signedIPAURL.lastPathComponent, in: outputDirectory)
        try fileManager.moveItem(at: staged.signedIPAURL, to: destination)
        return makeArtifact(staged, at: destination)
    }

    private func performStandardSigning(
        _ input: SigningInput,
        status: RevocationStatus,
        outputDirectory: URL?
    ) async throws -> SignedArchiveArtifact {
        try await standardFallback.signIPA(
            archiveURL: input.ipaURL,
            p12Data: input.p12Data,
            p12Password: input.p12Password,
            mobileProvisionData: input.mobileProvisionData,
            configuration: input.configuration,
            hostOSVersion: input.hostOSVersion,
            deviceUDID: input.deviceUDID,
            revocationStatus: status,
            outputDirectory: outputDirectory
        )
    }

    private func makeArtifact(_ artifact: SignedArchiveArtifact, at url: URL) -> SignedArchiveArtifact {
        SignedArchiveArtifact(
            signedIPAURL: url,
            bundleIdentifier: artifact.bundleIdentifier,
            displayName: artifact.displayName,
            version: artifact.version,
            signingIdentityName: artifact.signingIdentityName,
            teamIdentifier: artifact.teamIdentifier,
            expirationDate: artifact.expirationDate,
            signedViaAppleID: artifact.signedViaAppleID,
            injectedTweakNames: artifact.injectedTweakNames,
            reclaimedBytes: artifact.reclaimedBytes
        )
    }

    private func uniqueDestination(for fileName: String, in directory: URL) -> URL {
        let fileManager = FileManager.default
        let candidate = directory.appendingPathComponent(fileName)
        guard fileManager.fileExists(atPath: candidate.path) else { return candidate }
        let name = candidate.deletingPathExtension().lastPathComponent
        let ext = candidate.pathExtension
        return directory.appendingPathComponent("\(name)-\(UUID().uuidString).\(ext)")
    }
}
