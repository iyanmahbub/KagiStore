//
//  IPAPackageIntegrityValidator.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// One authoritative, bounded integrity assessment for imported and retained
/// IPA/TIPA packages. This is diagnostic only: signing eligibility and CMS
/// trust continue to be decided by the signing pipeline.
public struct IPAPackageIntegrityValidator: Sendable {
    public enum Status: String, Codable, Sendable, Equatable {
        case valid
        case warnings
        case blocked
        case unavailable
    }

    public struct Finding: Codable, Sendable, Equatable, Identifiable {
        public enum Severity: String, Codable, Sendable { case blocker, warning }
        public let id: String
        public let severity: Severity
        public let message: String
        public let remediation: String

        public init(id: String, severity: Severity, message: String, remediation: String) {
            self.id = id
            self.severity = severity
            self.message = message
            self.remediation = remediation
        }
    }

    public struct Result: Sendable {
        public let status: Status
        public let findings: [Finding]
        public let inspection: IPAInspectionReport?
        /// True only after every member's local header, expanded size, and CRC
        /// has been checked through the bounded file-backed extractor.
        public let archiveMembersVerified: Bool

        public var blockers: [Finding] { findings.filter { $0.severity == .blocker } }
        public var warnings: [Finding] { findings.filter { $0.severity == .warning } }
    }

    public init() {}

    /// Runs the bounded synchronous verifier away from UI actors and forwards
    /// caller cancellation into the file-backed extraction checkpoints.
    public func validateInBackground(_ url: URL) async -> Result {
        let validationTask = Task.detached(priority: .userInitiated) {
            self.validate(url)
        }
        return await withTaskCancellationHandler {
            await validationTask.value
        } onCancel: {
            validationTask.cancel()
        }
    }

    /// Performs bounded full-member verification and report-relevant metadata
    /// inspection. The source archive is read-only; no package code executes,
    /// and parsed profile/plist data is never treated as authenticity proof.
    public func validate(_ url: URL) -> Result {
        guard url.isFileURL, ["ipa", "tipa"].contains(url.pathExtension.lowercased()) else {
            return unavailable("Select a local IPA or supported TIPA package.")
        }
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
            let fileBytes = attributes[.size] as? NSNumber,
            fileBytes.int64Value >= 0
        else {
            return unavailable("The package size could not be read.")
        }
        guard fileBytes.int64Value <= 8_589_934_592 else {
            return Result(
                status: .blocked,
                findings: [blocker("archive-size", "The compressed package exceeds the 8 GiB input limit.", "Select a smaller package.")],
                inspection: nil,
                archiveMembersVerified: false)
        }
        let archive: FileBackedZipArchiveReader
        do {
            archive = try FileBackedZipArchiveReader(contentsOf: url)
        } catch {
            return unavailable("The ZIP directory could not be read: \(error.localizedDescription)")
        }

        var findings: [Finding] = []
        let entries = archive.entries
        if entries.count > 100_000 {
            findings.append(blocker("entry-count", "The package exceeds the 100,000-entry inspection limit.", "Reduce the package contents and create a new archive."))
        }
        var expanded: Int64 = 0
        var paths = Set<String>()
        for entry in entries {
            if Task.isCancelled {
                return unavailable("Package validation was cancelled before completion.")
            }
            let canonical = entry.name.precomposedStringWithCanonicalMapping
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                .lowercased()
            if !paths.insert(canonical).inserted {
                findings.append(blocker("path-collision-\(canonical)", "The archive contains duplicate or case-folded path collisions.", "Rebuild the archive with unique, case-consistent paths."))
            }
            let (sum, overflow) = expanded.addingReportingOverflow(entry.uncompressedSize)
            if overflow || sum > 4_294_967_296 {
                findings.append(blocker("expanded-size", "The archive exceeds the 4 GiB expanded-size inspection limit.", "Reduce uncompressed package size."))
                break
            }
            expanded = sum
            if entry.uncompressedSize > 1_073_741_824 {
                findings.append(blocker("entry-size-\(canonical)", "An archive member exceeds the 1 GiB per-entry limit.", "Reduce the oversized member."))
            }
            if entry.isSymbolicLink {
                findings.append(blocker("symlink-\(canonical)", "The archive contains a symbolic link: \(entry.name)", "Replace symbolic links with regular package files."))
            }
            if entry.compressionMethod != 0 && entry.compressionMethod != 8 {
                findings.append(blocker("compression-\(canonical)", "The archive uses an unsupported compression method.", "Repackage using stored or deflate ZIP entries."))
            }
            let unixType = (entry.externalAttributes >> 16) & 0xF000
            if unixType != 0 && unixType != 0x8000 && unixType != 0x4000 && unixType != 0xA000 {
                findings.append(blocker("file-type-\(canonical)", "The archive contains an unsupported special file type.", "Remove device, socket, or other special-file entries."))
            }
        }
        if findings.contains(where: { $0.severity == .blocker }) {
            return Result(status: .blocked, findings: deduplicate(findings), inspection: nil, archiveMembersVerified: false)
        }

        // Reuse the existing bounded file-backed extractor as the full archive
        // verifier. It cross-checks central/local headers, streams each member,
        // enforces limits, and validates CRC without loading the archive into RAM.
        let verificationDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiStore-ipa-integrity-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: verificationDirectory) }
        do {
            try archive.extract(
                to: verificationDirectory,
                limits: ArchiveExtractionLimits(
                    maximumEntryCount: 100_000,
                    maximumEntryBytes: 1_073_741_824,
                    maximumTotalBytes: 4_294_967_296,
                    minimumFreeBytes: 0),
                cancellationCheck: {
                    if Task.isCancelled { throw CancellationError() }
                })
        } catch {
            if Task.isCancelled {
                return unavailable("Package validation was cancelled before completion.")
            }
            return Result(
                status: .blocked,
                findings: [blocker("archive-member-verification", "A ZIP member failed bounded local-header, expansion, or CRC verification: \(error.localizedDescription)", "Repair or recreate the archive, then validate it again.")],
                inspection: nil,
                archiveMembersVerified: false)
        }
        do {
            try IPAPackageWorkspace.validateExtractedPackage(at: verificationDirectory)
        } catch {
            return Result(
                status: .blocked,
                findings: [blocker("package-tree-validation", "App bundle layout or nested bundle metadata is invalid: \(error.localizedDescription)", "Correct the affected bundle plist, identifier, executable reference, or device declaration, then create a new package.")],
                inspection: nil,
                archiveMembersVerified: true)
        }

        let preflight = PreflightCheck.check(url: url)
        for issue in preflight {
            findings.append(blocker("preflight-\(String(describing: issue))", issue.message,
                "Correct the archive structure or app metadata, then validate the new package."))
        }
        guard !preflight.isEmpty else {
            do {
                let report = try IPAInspectionService().inspect(url)
                // Signature/profile diagnostics are advisories here. The
                // signing implementation remains the sole authority.
                if report.signatureInspectionError != nil {
                    findings.append(warning("signature-unavailable", "Signature details could not be fully inspected; authenticity is unverified.", "Retry inspection and rely on the strict signing verifier before signing."))
                }
                if !report.entitlementDifferenceKeys.isEmpty || !report.unsupportedEntitlementKeys.isEmpty {
                    findings.append(warning("entitlement-differences", "Embedded entitlement declarations differ from or exceed the parsed embedded profile.", "Review in the signing flow; this report does not authorize entitlement changes."))
                }
                if let profile = report.embeddedProfile, !profile.signatureVerified {
                    findings.append(warning("profile-unverified", "The embedded provisioning profile signature is not verified.", "Use the strict signing verifier; parsed profile metadata is not authenticity proof."))
                }
                let status: Status = findings.contains(where: { $0.severity == .warning }) ? .warnings : .valid
                return Result(status: status, findings: deduplicate(findings), inspection: report, archiveMembersVerified: true)
            } catch {
                return Result(status: .unavailable, findings: [blocker("inspection-unavailable", "Required package validation is unavailable: \(error.localizedDescription)", "Do not treat this package as validated. Obtain a readable package and retry.")], inspection: nil, archiveMembersVerified: true)
            }
        }
        return Result(status: .blocked, findings: deduplicate(findings), inspection: nil, archiveMembersVerified: true)
    }

    private func unavailable(_ message: String) -> Result {
        Result(status: .unavailable, findings: [blocker("archive-unavailable", message, "Choose a readable, supported package and retry.")], inspection: nil, archiveMembersVerified: false)
    }

    private func blocker(_ id: String, _ message: String, _ remediation: String) -> Finding {
        Finding(id: id, severity: .blocker, message: message, remediation: remediation)
    }

    private func warning(_ id: String, _ message: String, _ remediation: String) -> Finding {
        Finding(id: id, severity: .warning, message: message, remediation: remediation)
    }

    private func deduplicate(_ findings: [Finding]) -> [Finding] {
        var seen = Set<String>()
        let unique = findings.filter { seen.insert($0.id).inserted }
        let diagnosticLimit = 128
        guard unique.count > diagnosticLimit else { return unique }
        let omittedBlockers = unique.dropFirst(diagnosticLimit)
            .contains { $0.severity == .blocker }
        return Array(unique.prefix(diagnosticLimit)) + [
            Finding(
                id: "additional-findings-omitted",
                severity: omittedBlockers ? .blocker : .warning,
                message: "Additional validation findings were omitted from this view.",
                remediation: "Review a corrected package with the detailed inspector."),
        ]
    }
}
