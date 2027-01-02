//
//  SignerHandoffStore.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import KagiStoreKit

/// Drives one package through the handoff to a signing app the user already has.
///
/// KagiStore does not detect signers, does not open another app's URL scheme, and does not
/// accept a package back on trust: the returned file is re-inspected by
/// `SignerHandoffValidator` before it is offered to iOS. Nothing here can claim a package is
/// installed — iOS gives no such signal, and the Home Screen is the only witness.
@MainActor
final class SignerHandoffStore: ObservableObject {
    @Published private(set) var current: SignerHandoffRecord?
    /// Where the untouched package lives, kept so the share sheet sends exactly what was measured.
    @Published private(set) var packageURL: URL?
    @Published private(set) var isWorking = false
    @Published private(set) var notice: String?
    @Published var errorMessage: String?

    private let validator = SignerHandoffValidator()

    /// Reads a package the user chose and measures it. The record starts at `awaitingSigner`
    /// only after inspection succeeded.
    func prepare(url: URL) async {
        isWorking = true
        errorMessage = nil
        notice = nil
        defer { isWorking = false }
        do {
            let report = try await Task.detached(priority: .userInitiated) {
                try IPAInspectionService().inspect(url)
            }.value
            var record = SignerHandoffRecord(
                bundleIdentifier: report.bundleIdentifier,
                displayName: report.displayName,
                version: report.version,
                build: report.build,
                originalSHA256: report.packageSHA256,
                profileExpiry: report.embeddedProfile?.expirationDate)
            try record.advance(to: .inspected)
            try record.advance(to: .awaitingSigner)
            current = record
            packageURL = url
            notice =
                report.embeddedProfile == nil
                ? "This package has no embedded profile, so a signer has to build one. KagiStore will check the returned package before iOS sees it."
                : "Package measured. Hand it to your signer, then bring the signed package back."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Records that the package left through a documented OS interface. It does not claim the
    /// signer accepted it.
    func markSent(_ method: SignerHandoffMethod) {
        guard var record = current else { return }
        do {
            try record.advance(to: .sentToSigner)
            record.method = method
            current = record
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Re-inspects a returned package. A rejection leaves the record where it was and says why.
    func receiveReturned(url: URL) async {
        guard let record = current else { return }
        isWorking = true
        errorMessage = nil
        defer { isWorking = false }
        do {
            let updated = try await Task.detached(priority: .userInitiated) {
                try SignerHandoffValidator().validateReturned(url, against: record)
            }.value
            current = updated
            notice = "The returned package passed inspection. Hand it to iOS; KagiStore cannot see whether iOS installed it."
        } catch let error as SignerHandoffError {
            var failed = record
            failed.stage = .failed
            failed.failureReason = error.errorDescription
            current = failed
            errorMessage = error.errorDescription
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Marks that iOS accepted the signed package. The outcome stays unknown on purpose.
    func markHandedOff() {
        guard var record = current else { return }
        do {
            try record.advance(to: .handoffCompleted)
            try record.advance(to: .outcomeUnknown)
            current = record
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func cancel() {
        guard var record = current else { return }
        if record.stage.canTransition(to: .cancelled) {
            record.stage = .cancelled
            current = record
        }
    }

    /// Returns a failed handoff to the point where the user can try another method.
    func retry() {
        guard var record = current, record.stage == .failed else { return }
        record.stage = .awaitingSigner
        record.failureReason = nil
        errorMessage = nil
        current = record
    }

    func reset() {
        current = nil
        packageURL = nil
        errorMessage = nil
        notice = nil
    }
}
