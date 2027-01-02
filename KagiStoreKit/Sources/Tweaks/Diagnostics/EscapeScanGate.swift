//
//  EscapeScanGate.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// The pre-install decision for a package an escape scan has already read.
///
/// `EscapeScanner` answers "what is in these binaries". This gate answers the
/// question the install button needs: given those findings and the user's policy,
/// is this package installed, installed with a warning, or refused — and in each
/// case what exactly was seen, so the warning is not a shrug.
///
/// Nothing here re-scans or re-hashes: the fingerprints and findings it takes are
/// the scanner's own, and a package the scanner could not read is refused rather
/// than assumed clean.
public enum EscapeScanGate {
    /// How much escape material the user is willing to install.
    public enum Policy: String, Sendable, Equatable, CaseIterable {
        /// Refuse anything the scanner flagged.
        case refuse
        /// Install, but say what was found.
        case warn
        /// Install quietly. Still reports the findings in the record.
        case allow

        public var title: String {
            switch self {
            case .refuse: return "Refuse flagged apps"
            case .warn: return "Warn about flagged apps"
            case .allow: return "Install flagged apps without a prompt"
            }
        }
    }

    /// One thing worth telling the user, with its own identity so the UI can
    /// group repeats across binaries.
    public struct Warning: Sendable, Equatable, Hashable {
        public enum Kind: String, Sendable, Equatable {
            /// A known escape/exploit rule matched.
            case escapePrimitive
            /// The binary is encrypted, so the scan could not see inside it.
            case encryptedBinary
            /// The app declares an entitlement that widens what it can do.
            case elevatedEntitlement

            public var title: String {
                switch self {
                case .escapePrimitive: return "Escape primitive found"
                case .encryptedBinary: return "Binary is encrypted"
                case .elevatedEntitlement: return "Elevated entitlement declared"
                }
            }
        }

        public let kind: Kind
        /// The binary or bundle the warning is about.
        public let location: String
        public let detail: String

        public var message: String { "\(kind.title): \(detail)" }
    }

    /// What to do with the package.
    public enum Decision: Sendable, Equatable {
        case install
        case installWithWarning([Warning])
        case refuse([Warning])

        public var warnings: [Warning] {
            switch self {
            case .install: return []
            case .installWithWarning(let warnings), .refuse(let warnings): return warnings
            }
        }

        public var canInstall: Bool {
            if case .refuse = self { return false }
            return true
        }

        public var summary: String {
            switch self {
            case .install: return "No escape primitives were found."
            case .installWithWarning(let warnings):
                return "\(warnings.count) finding(s) were flagged; installing will proceed."
            case .refuse(let warnings):
                return "\(warnings.count) finding(s) were flagged and the policy is to refuse."
            }
        }
    }

    /// Entitlement keys that widen what a sideloaded app can do, and therefore
    /// deserve a warning even when no escape string matched.
    public static let elevatedEntitlementKeys: Set<String> = [
        "com.apple.private.security.no-container",
        "com.apple.private.security.container-required",
        "com.apple.private.security.storage.AppDataContainers",
        "platform-application",
        "com.apple.private.skip-library-validation",
        "get-task-allow",
    ]

    /// Decides for one scanned package.
    ///
    /// - Parameters:
    ///   - reports: what the scanner produced, per binary.
    ///   - entitlements: the entitlements the signed app will carry, if known.
    ///   - policy: the user's setting.
    public static func decide(
        reports: [EscapeBinaryReport],
        entitlements: [String: Any] = [:],
        policy: Policy = .warn
    ) -> Decision {
        var warnings: [Warning] = []
        for report in reports {
            if report.encrypted {
                warnings.append(
                    Warning(
                        kind: .encryptedBinary, location: report.path,
                        detail:
                            "\(report.path) is encrypted, so its contents could not be scanned."))
            }
            for finding in report.findings {
                let needles =
                    finding.details.isEmpty
                    ? finding.rule.needles.joined(separator: ", ")
                    : finding.details.joined(
                        separator: ", ")
                warnings.append(
                    Warning(
                        kind: .escapePrimitive, location: report.path,
                        detail: "\(finding.rule.title) (\(needles))"))
            }
        }
        for key in elevatedEntitlementKeys.sorted() where entitlements[key] != nil {
            warnings.append(
                Warning(
                    kind: .elevatedEntitlement, location: "Info.plist",
                    detail: "\(key) is declared"))
        }
        guard !warnings.isEmpty else { return .install }
        switch policy {
        case .refuse: return .refuse(warnings)
        case .warn, .allow: return .installWithWarning(warnings)
        }
    }

    /// Whether a decision should stop an *automatic* install (a queued refresh),
    /// where there is nobody to read a warning.
    public static func blocksUnattendedInstall(_ decision: Decision) -> Bool {
        !decision.canInstall || !decision.warnings.isEmpty
    }
}
