//
//  SignerHandoff.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Where a package is in the handoff to a signing app the user already has.
///
/// The stages are deliberately narrow about what they assert. `handoffCompleted` means the
/// system accepted a signed package for installation; it does **not** mean anything is
/// installed, and no stage ever does. Android-style "installed" claims are not available to
/// an iOS app: only the Home Screen knows, and only the user can see it.
public enum SignerHandoffStage: String, Codable, Sendable, Hashable, CaseIterable {
    /// The package is in KagiStore and readable.
    case imported
    /// Metadata, profile and signature have been inspected.
    case inspected
    /// KagiStore is waiting for the user to hand the package to their signer.
    case awaitingSigner
    /// Handed to the signer through a documented OS interface.
    case sentToSigner
    /// A package came back from the signer. Not trusted yet.
    case signedReturned
    /// The returned package passed independent re-validation.
    case readyForHandoff
    /// The system accepted the signed package for installation. Outcome still unknown.
    case handoffCompleted
    /// The system accepted it and KagiStore cannot see whether it appeared. The honest
    /// resting state after a handoff.
    case outcomeUnknown
    /// Something failed; `failureReason` says what.
    case failed
    /// The user stopped.
    case cancelled

    /// No stage is evidence of installation, and none may be presented as such.
    public var isInstallationEvidence: Bool { false }

    public var isTerminal: Bool {
        switch self {
        case .handoffCompleted, .outcomeUnknown, .failed, .cancelled: true
        case .imported, .inspected, .awaitingSigner, .sentToSigner, .signedReturned,
            .readyForHandoff:
            false
        }
    }

    /// Whether the stage can follow `self`. Explicit, so a screen cannot skip the fact that
    /// a package came back untrusted.
    public func canTransition(to next: SignerHandoffStage) -> Bool {
        switch (self, next) {
        case (.imported, .inspected), (.imported, .failed), (.imported, .cancelled),
            (.inspected, .awaitingSigner), (.inspected, .failed), (.inspected, .cancelled),
            (.awaitingSigner, .sentToSigner), (.awaitingSigner, .failed),
            (.awaitingSigner, .cancelled),
            (.sentToSigner, .signedReturned), (.sentToSigner, .failed),
            (.sentToSigner, .cancelled), (.sentToSigner, .outcomeUnknown),
            (.signedReturned, .readyForHandoff), (.signedReturned, .failed),
            (.signedReturned, .cancelled),
            (.readyForHandoff, .handoffCompleted), (.readyForHandoff, .outcomeUnknown),
            (.readyForHandoff, .failed), (.readyForHandoff, .cancelled),
            (.failed, .awaitingSigner), (.failed, .cancelled):
            true
        default:
            false
        }
    }

    public var title: String {
        switch self {
        case .imported: "Imported"
        case .inspected: "Inspected"
        case .awaitingSigner: "Waiting for your signer"
        case .sentToSigner: "Sent to your signer"
        case .signedReturned: "Signed package returned"
        case .readyForHandoff: "Re-validated, ready to hand to iOS"
        case .handoffCompleted: "Handed to iOS — check your Home Screen"
        case .outcomeUnknown: "Handed off; outcome not visible to KagiStore"
        case .failed: "Failed"
        case .cancelled: "Cancelled"
        }
    }
}

/// How a package leaves KagiStore for a signing app.
///
/// Only OS-level interfaces are offered. No third-party URL scheme is used, because none of
/// the signing apps publishes a documented, stable one, and guessing at another app's scheme
/// is exactly the kind of inference this project refuses to make. A user whose signer only
/// accepts URL handoffs has the share sheet: the signer appears there when it declares the
/// file type, which is the documented contract.
public enum SignerHandoffMethod: String, Codable, Sendable, Hashable, CaseIterable {
    /// `UIActivityViewController` with the package file — the signer appears if it claims IPAs.
    case shareSheet
    /// Save to Files, then open the file in the signer from Files.
    case saveToFiles
    /// The returned package comes back through the document picker.
    case documentPickerReturn

    public var title: String {
        switch self {
        case .shareSheet: "Share the package"
        case .saveToFiles: "Save to Files"
        case .documentPickerReturn: "Choose the returned package"
        }
    }

    public var detail: String {
        switch self {
        case .shareSheet:
            "Opens the system share sheet. A signing app appears there if it declares that it handles IPA files; KagiStore does not probe for it."
        case .saveToFiles:
            "Saves the untouched package to Files, where the signing app can open it. The package and its metadata stay as they were."
        case .documentPickerReturn:
            "Pick the signed package the signer produced. KagiStore re-inspects it before offering it to iOS."
        }
    }

    /// Whether this method sends a package out (as opposed to receiving one back).
    public var sendsPackage: Bool {
        switch self {
        case .shareSheet, .saveToFiles: true
        case .documentPickerReturn: false
        }
    }
}

/// One package's handoff, with the identity KagiStore measured for it.
public struct SignerHandoffRecord: Codable, Sendable, Hashable, Identifiable {
    public let id: UUID
    public let bundleIdentifier: String
    public let displayName: String
    public let version: String
    public let build: String
    /// SHA-256 of the package KagiStore handed out, so the returned package can be compared.
    public let originalSHA256: String
    public var returnedSHA256: String?
    public var stage: SignerHandoffStage
    public var method: SignerHandoffMethod?
    public let importedAt: Date
    public var sentAt: Date?
    public var returnedAt: Date?
    /// The expiry date from the returned package's own profile. Never assumed.
    public var profileExpiry: Date?
    public var failureReason: String?

    public init(
        id: UUID = UUID(),
        bundleIdentifier: String,
        displayName: String,
        version: String,
        build: String,
        originalSHA256: String,
        returnedSHA256: String? = nil,
        stage: SignerHandoffStage = .imported,
        method: SignerHandoffMethod? = nil,
        importedAt: Date = Date(),
        sentAt: Date? = nil,
        returnedAt: Date? = nil,
        profileExpiry: Date? = nil,
        failureReason: String? = nil
    ) {
        self.id = id
        self.bundleIdentifier = bundleIdentifier
        self.displayName = displayName
        self.version = version
        self.build = build
        self.originalSHA256 = originalSHA256
        self.returnedSHA256 = returnedSHA256
        self.stage = stage
        self.method = method
        self.importedAt = importedAt
        self.sentAt = sentAt
        self.returnedAt = returnedAt
        self.profileExpiry = profileExpiry
        self.failureReason = failureReason
    }

    /// Moves the record, refusing a transition the state machine does not allow.
    public mutating func advance(to next: SignerHandoffStage, at date: Date = Date()) throws {
        guard stage.canTransition(to: next) else {
            throw SignerHandoffError.illegalTransition(from: stage, to: next)
        }
        stage = next
        switch next {
        case .sentToSigner: sentAt = sentAt ?? date
        case .signedReturned, .readyForHandoff: returnedAt = returnedAt ?? date
        case .awaitingSigner where stage == .failed: failureReason = nil
        default: break
        }
    }

    /// Guidance about the profile in the returned package. The date is read from that
    /// package; a seven-day free-account profile is common but is not assumed.
    public func expiryGuidance(at date: Date = Date()) -> String? {
        guard let expiry = profileExpiry else {
            return "No provisioning profile was found in the returned package, so KagiStore has "
                + "no expiry date to report."
        }
        let days =
            Calendar(identifier: .gregorian)
            .dateComponents([.day], from: date, to: expiry).day ?? 0
        if days < 0 {
            return "The profile in this package expired \(abs(days)) day(s) ago. Sign it again "
                + "before handing it to iOS."
        }
        if days == 0 {
            return "The profile in this package expires today. Re-sign it before the profile lapses."
        }
        return "The profile in this package expires in \(days) day(s), on "
            + expiry.formatted(date: .abbreviated, time: .omitted)
            + ". A free Apple ID's development profile is usually seven days; a paid profile is "
            + "usually a year. This date is the package's own, not an assumption."
    }
}

/// Failures the handoff can report, each naming what is wrong with the package rather than
/// with the user.
public enum SignerHandoffError: Error, LocalizedError, Equatable, Sendable {
    case unreadable(String)
    case notAPackage(String)
    case bundleMismatch(expected: String, found: String)
    case versionMismatch(expected: String, found: String)
    case buildMismatch(expected: String, found: String)
    case missingProfile
    case signatureNotVerified(String)
    case profileDoesNotCoverBundle
    case illegalTransition(from: SignerHandoffStage, to: SignerHandoffStage)

    public var errorDescription: String? {
        switch self {
        case let .unreadable(reason):
            "This file could not be read as a package: \(reason)"
        case let .notAPackage(reason):
            "This is not an installable package: \(reason)"
        case let .bundleMismatch(expected, found):
            "The returned package is for \(found), not \(expected)."
        case let .versionMismatch(expected, found):
            "The returned package is version \(found); \(expected) was handed out."
        case let .buildMismatch(expected, found):
            "The returned package is build \(found); \(expected) was handed out."
        case .missingProfile:
            "The returned package carries no provisioning profile, so iOS would refuse it."
        case let .signatureNotVerified(detail):
            "The returned package's signature did not verify: \(detail)"
        case .profileDoesNotCoverBundle:
            "The returned package's profile does not cover its own bundle identifier."
        case let .illegalTransition(from, to):
            "Cannot move from \(from.rawValue) to \(to.rawValue)."
        }
    }
}

/// Re-inspects a package that came back from a signer and refuses to trust it.
///
/// The validation is the same inspection KagiStore applies to anything it imports —
/// `IPAInspectionService` — plus a comparison against the identity measured before the
/// package left. A signer's own claim that it signed something is not evidence.
public struct SignerHandoffValidator: Sendable {
    private let service: IPAInspectionService

    public init(service: IPAInspectionService = IPAInspectionService()) {
        self.service = service
    }

    /// Inspects `url` and, if it is a valid signed package for the same app, returns the
    /// record advanced to `readyForHandoff`.
    public func validateReturned(
        _ url: URL,
        against record: SignerHandoffRecord,
        at date: Date = Date()
    ) throws -> SignerHandoffRecord {
        let report: IPAInspectionReport
        do {
            report = try service.inspect(url)
        } catch {
            throw SignerHandoffError.unreadable(error.localizedDescription)
        }
        guard report.bundleIdentifier == record.bundleIdentifier else {
            throw SignerHandoffError.bundleMismatch(
                expected: record.bundleIdentifier, found: report.bundleIdentifier)
        }
        guard report.version == record.version else {
            throw SignerHandoffError.versionMismatch(
                expected: record.version, found: report.version)
        }
        guard report.build == record.build else {
            throw SignerHandoffError.buildMismatch(
                expected: record.build, found: report.build)
        }
        guard let profile = report.embeddedProfile else {
            throw SignerHandoffError.missingProfile
        }
        guard profile.coversMainBundle else {
            throw SignerHandoffError.profileDoesNotCoverBundle
        }
        guard profile.signatureVerified else {
            throw SignerHandoffError.signatureNotVerified(
                report.signatureInspectionError ?? "the embedded profile's signature did not verify")
        }

        var updated = record
        try updated.advance(to: .signedReturned, at: date)
        try updated.advance(to: .readyForHandoff, at: date)
        updated.returnedSHA256 = report.packageSHA256
        updated.profileExpiry = profile.expirationDate
        return updated
    }
}
