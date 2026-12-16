// Copyright (c) KagiStore. All rights reserved.

import CoreSigner
import Foundation
import KagiFoundation
import SigningModels
import Signing
import Storage
import SwiftData
import SwiftUI
import UIKit

extension SigningSheetView {
    // This coordinator intentionally keeps retry, cancellation, and fallback handling together.
    // swiftlint:disable cyclomatic_complexity function_body_length
    @MainActor
    func performSignature(
        sourceArchive: URL,
        configuration: SigningConfiguration
    ) async throws -> (artifact: SignedArchiveArtifact, certificateID: UUID?) {
        let mode = SigningEngineMode(persistedValue: preferredSigningEngine)
        if mode == .core && !SigningEngineMode.coreIsAvailable && !autoFallbackEnabled {
            throw SigningSheetError.coreEngineUnavailable
        }
        let candidates = preferredSigningPlan(for: mode)
        guard !candidates.isEmpty else {
            if mode == .core && autoFallbackEnabled {
                throw SigningSheetError.noUsableIdentity
            }
            throw missingIdentityError(for: mode)
        }

        var lastFailure: (any Error)?
        var failedEngine: SigningEngineMode?
        let retryLimit = max(0, signingRetryCount)
        for engine in candidates {
            if engine == .standard, coreRevokedCurrentCertificate { continue }
            if let failedEngine {
                await container.diagnostics.record(
                    domain: .library,
                    operation: "signing-engine-fallback",
                    stage: "fallback-selected",
                    severity: .warning,
                    engineUsed: engine.rawValue,
                    humanSummary: "Signing switched to the next available engine.",
                    state: ["previousEngine": failedEngine.rawValue, "selectedEngine": engine.rawValue]
                )
            }
            await container.diagnostics.record(
                domain: .library,
                operation: "signing-engine",
                stage: "attempt-started",
                severity: .trace,
                engineUsed: engine.rawValue,
                humanSummary: "Signing engine attempt started."
            )
            failedEngine = nil
            for attempt in 0...retryLimit {
                do {
                    let result = try await sign(
                        using: engine,
                        sourceArchive: sourceArchive,
                        configuration: configuration
                    )
                    successfulSigningEngine = engine
                    await container.diagnostics.record(
                        domain: .library,
                        operation: "signing-engine",
                        stage: "attempt-succeeded",
                        severity: .info,
                        engineUsed: engine.rawValue,
                        humanSummary: "Signing engine completed successfully."
                    )
                    return result
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    if Task.isCancelled { throw CancellationError() }
                    lastFailure = error
                    if engine == .core, let coreError = error as? CoreCodeSigner.PipelineError {
                        switch coreError {
                        case .liveRevocationCheckFailed(.revoked),
                             .revokedCertificateBlocked,
                             .revocationConfirmationRequired:
                            coreRevokedCurrentCertificate = true
                        case .liveRevocationCheckFailed:
                            break
                        case .preflight(_), .coreFailure(_):
                            break
                        }
                    }
                    let nsError = error as NSError
                    let canRetry = attempt < retryLimit
                        && engine == .native
                        && isTransientNetworkFailure(error)
                    await container.diagnostics.record(
                        domain: .library,
                        operation: "signing-engine",
                        stage: canRetry ? "retrying" : "attempt-failed",
                        severity: .warning,
                        engineUsed: engine.rawValue,
                        errorCode: "\(nsError.domain):\(nsError.code)",
                        humanSummary: canRetry
                            ? "Signing engine encountered a temporary failure and will retry."
                            : "Signing engine attempt failed.",
                        technicalDetail: error.localizedDescription,
                        state: ["attempt": String(attempt + 1), "retryLimit": String(retryLimit)]
                    )
                    failedEngine = engine
                    guard canRetry else { break }
                    try await Task.sleep(for: .milliseconds(Int64(250 * (attempt + 1))))
                }
            }
        }
        if let lastFailure { throw lastFailure }
        throw SigningSheetError.noUsableIdentity
    }
    // swiftlint:enable cyclomatic_complexity function_body_length

    private func isTransientNetworkFailure(_ error: any Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        return switch urlError.code {
        case .timedOut, .cannotFindHost, .cannotConnectToHost, .networkConnectionLost,
             .notConnectedToInternet, .dnsLookupFailed, .resourceUnavailable:
            true
        default:
            false
        }
    }

    private func preferredSigningPlan(for mode: SigningEngineMode) -> [SigningEngineMode] {
        let hasNativeIdentity = selectedAppleIDAccountID != nil
        let hasStandardIdentity = selectedCertificateID != nil
        guard mode == .automatic else {
            return mode.signingPlan(
                coreIsActive: SigningEngineMode.coreIsAvailable,
                hasNativeIdentity: hasNativeIdentity,
                hasStandardIdentity: hasStandardIdentity,
                fallbackEnabled: autoFallbackEnabled
            )
        }

        var candidates = mode.preferenceOrder(
            coreIsActive: SigningEngineMode.coreIsAvailable,
            hasNativeIdentity: hasNativeIdentity,
            hasStandardIdentity: hasStandardIdentity
        )
        if SigningEngineMode.coreIsAvailable {
            return autoFallbackEnabled ? candidates : Array(candidates.prefix(1))
        }

        let selectedEngine: SigningEngineMode = method == .appleID ? .native : .standard
        if let index = candidates.firstIndex(of: selectedEngine), index > 0 {
            candidates.remove(at: index)
            candidates.insert(selectedEngine, at: 0)
        }
        return autoFallbackEnabled ? candidates : Array(candidates.prefix(1))
    }

    private func missingIdentityError(for mode: SigningEngineMode) -> SigningSheetError {
        switch mode {
        case .native: .missingAppleIDSession
        case .standard: .missingCertificateCredentials
        case .core: .coreEngineUnavailable
        case .automatic: .noUsableIdentity
        }
    }

    private func sign(
        using engine: SigningEngineMode,
        sourceArchive: URL,
        configuration: SigningConfiguration
    ) async throws -> (artifact: SignedArchiveArtifact, certificateID: UUID?) {
        switch engine {
        case .native:
            try await signWithAppleID(sourceArchive: sourceArchive, configuration: configuration)
        case .standard:
            try await signWithCertificate(sourceArchive: sourceArchive, configuration: configuration)
        case .core:
            try await signWithCore(sourceArchive: sourceArchive, configuration: configuration)
        case .automatic:
            throw SigningSheetError.noUsableIdentity
        }
    }

    private func signWithCertificate(
        sourceArchive: URL,
        configuration: SigningConfiguration
    ) async throws -> (artifact: SignedArchiveArtifact, certificateID: UUID?) {
        guard let certID = selectedCertificateID,
              let certificate = certificates.first(where: { $0.id == certID }),
              let p12 = try await container.vault.data(for: CertificateVaultKeys.p12(certID)),
              let passwordData = try await container.vault.data(for: CertificateVaultKeys.password(certID)),
              let provision = try await container.vault.data(for: CertificateVaultKeys.provision(certID)) else {
            throw SigningSheetError.missingCertificateCredentials
        }
        let password = String(data: passwordData, encoding: .utf8) ?? ""
        let artifact = try await container.certificateSigner.signIPA(
            archiveURL: sourceArchive,
            p12Data: p12,
            p12Password: password,
            mobileProvisionData: provision,
            configuration: configuration,
            hostOSVersion: UIDevice.current.systemVersion,
            deviceUDID: deviceUDID,
            revocationStatus: revocationStatusForSigning(certificate.revocationStatus),
            outputDirectory: container.signedArchivesDirectory
        )
        return (artifact, certID)
    }

    private func signWithCore(
        sourceArchive: URL,
        configuration: SigningConfiguration
    ) async throws -> (artifact: SignedArchiveArtifact, certificateID: UUID?) {
        guard let certID = selectedCertificateID,
              let certificate = certificates.first(where: { $0.id == certID }),
              let p12 = try await container.vault.data(for: CertificateVaultKeys.p12(certID)),
              let passwordData = try await container.vault.data(for: CertificateVaultKeys.password(certID)),
              let provision = try await container.vault.data(for: CertificateVaultKeys.provision(certID)) else {
            throw SigningSheetError.missingCertificateCredentials
        }
        let password = String(data: passwordData, encoding: .utf8) ?? ""
        let artifact = try await container.coreCodeSigner.signIPA(
            at: sourceArchive,
            p12Data: p12,
            p12Password: password,
            mobileProvisionData: provision,
            configuration: configuration,
            hostOSVersion: UIDevice.current.systemVersion,
            deviceUDID: deviceUDID,
            revocationStatus: liveRevocationStatusForSigning ?? certificate.revocationStatus,
            outputDirectory: container.signedArchivesDirectory,
            revocationPolicy: RevokedCertificateSigningPolicy(rawValue: selectedRevocationGuardrail.rawValue) ?? .warn,
            confirmedRevoked: confirmedRevokedSigning
        )
        return (artifact, certID)
    }

    private func signWithAppleID(
        sourceArchive: URL,
        configuration: SigningConfiguration
    ) async throws -> (artifact: SignedArchiveArtifact, certificateID: UUID?) {
        guard let accountID = selectedAppleIDAccountID,
              let account = appleIDAccounts.first(where: { $0.id == accountID }),
              let credentialsData = try await container.vault.data(
                  for: CertificateVaultKeys.appleIDCredentials(accountID)
              ),
              let credentials = try? JSONDecoder().decode(
                  AppleIDDeveloperCredentials.self,
                  from: credentialsData
              ) else {
            throw SigningSheetError.missingAppleIDSession
        }
        let anisetteRecord = await AnisetteRecordVault.load(
            serverURL: account.anisetteServerURL,
            vault: container.vault
        )
        let result = try await container.appleIDSigner.signIPAWithAppleIDAndRecord(
            archiveURL: sourceArchive,
            credentials: credentials,
            deviceUDID: deviceUDID,
            deviceName: UIDevice.current.name,
            configuration: configuration,
            hostOSVersion: UIDevice.current.systemVersion,
            existingAnisetteRecord: anisetteRecord,
            requestTimeout: container.anisetteRequestTimeout,
            outputDirectory: container.signedArchivesDirectory
        )
        try await AnisetteRecordVault.save(
            result.anisetteRecord,
            serverURL: account.anisetteServerURL,
            vault: container.vault
        )
        try await container.vault.save(
            result.provisioningProfileData,
            for: CertificateVaultKeys.appleIDProvision(
                account.id,
                bundleIdentifier: result.profileBundleIdentifier
            )
        )
        return (result.artifact, nil)
    }
}
