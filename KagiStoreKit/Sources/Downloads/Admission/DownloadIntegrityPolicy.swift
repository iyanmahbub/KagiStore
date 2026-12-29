//
//  DownloadIntegrityPolicy.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// What has to be true before a transfer enters the queue.
///
/// The transfer itself already refuses a body that does not match the
/// digest it was given. The gap this closes is the other half: a request
/// that arrives with *no* digest at all used to be admitted and finished
/// "successfully", because the check was written as `if let expected`.
/// A package with no measured digest is not a package that passed
/// verification; it is one that was never verified, and a source row that
/// says otherwise is the exact claim this project refuses to make.
///
/// The rule is therefore a requirement, not a filter:
///
/// - A request that names where it came from (a source provenance, a
///   release channel, an expected bundle identity) must carry a SHA-256.
///   Without one it is refused before any bytes move.
/// - A request the user started directly from a link or a picker carries
///   no upstream claim, so it is admitted and recorded as unverified
///   rather than being dressed up as checked.
/// - A digest that is present but cannot be a SHA-256 (wrong length, not
///   hexadecimal) is refused in both cases: it would never match, so
///   admitting it would only fail later with a less useful message.
public struct DownloadIntegrityPolicy: Sendable {
    /// Whether an unverified request may proceed.
    public enum Requirement: Sendable {
        /// The request makes an upstream claim; the digest is mandatory.
        case digestRequired
        /// The request is a plain user download; no digest is expected.
        case digestOptional
    }

    /// Why a request was stopped before it started.
    public enum Refusal: Error, Equatable, Sendable {
        /// A source-backed request arrived without a digest.
        case digestMissing
        /// A digest was present but is not a SHA-256.
        case digestMalformed(String)

        /// What the user can do next. A refusal that only says "no" leaves the
        /// tap unexplained, so every case names the way forward.
        public var remedy: String {
            switch self {
            case .digestMissing:
                return "Ask the source to publish a SHA-256, or import the file "
                    + "yourself and check it before signing."
            case .digestMalformed:
                return "The source needs to publish the full 64-character "
                    + "SHA-256 before this package can be downloaded."
            }
        }

        /// Evidence the caller can show instead of a silent no-op row.
        public var detail: String {
            switch self {
            case .digestMissing:
                return "This source did not publish a SHA-256 for the package, "
                    + "so it was not downloaded."
            case .digestMalformed(let value):
                return "The advertised SHA-256 is not a SHA-256 (" 
                    + "\(value.count) characters), so the package was not downloaded."
            }
        }
    }

    /// The outcome for one request.
    public enum Verdict: Sendable {
        /// `checksum` is the normalised digest, or `nil` when the request
        /// carries no upstream claim and proceeds unverified.
        case admitted(checksum: String?)
        case refused(Refusal)

        /// Whether the finished body will be compared against a digest.
        public var willBeVerified: Bool {
            if case .admitted(let checksum) = self { return checksum != nil }
            return false
        }
    }

    public init() {}

    /// The policy the queue uses.
    public static let standard = DownloadIntegrityPolicy()

    /// The requirement a request's own provenance implies.
    public static func requirement(for request: DownloadRequest) -> Requirement {
        if request.sourceProvenance != nil || request.releaseChannel != nil
            || request.expectedBundleIdentifier != nil
        {
            return .digestRequired
        }
        return .digestOptional
    }

    /// Decides one request. Pure: no bytes are touched, so it can run before
    /// the queue row exists.
    public func verdict(
        for request: DownloadRequest,
        requirement: Requirement? = nil
    ) -> Verdict {
        let requirement = requirement ?? Self.requirement(for: request)
        guard let raw = request.expectedChecksum else {
            switch requirement {
            case .digestRequired:
                return .refused(.digestMissing)
            case .digestOptional:
                return .admitted(checksum: nil)
            }
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isSHA256(trimmed) else {
            return .refused(.digestMalformed(raw))
        }
        return .admitted(checksum: trimmed.lowercased())
    }

    /// A SHA-256 is 64 hexadecimal characters and nothing else.
    public static func isSHA256(_ value: String) -> Bool {
        guard value.count == 64 else { return false }
        return value.allSatisfy { character in
            character.isNumber || ("a"..."f").contains(character)
                || ("A"..."F").contains(character)
        }
    }
}
