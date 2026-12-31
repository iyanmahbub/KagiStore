//
//  OnboardingHandoff.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import KagiStoreKit

/// File names found in the app's workspace when KagiStore opens for the first time.
///
/// This is a read-only inventory, not a handoff receipt. A filename does not prove
/// that a pairing record is valid, a certificate has a matching profile, or a live
/// device session exists. The wizard reports discovered files without skipping
/// validation or claiming that installation work has completed.
struct OnboardingHandoff: Equatable, Sendable {
    /// The newest pairing record found, by file name.
    let pairingRecordName: String?
    /// The newest identity file found, by file name.
    let certificateName: String?

    static let none = OnboardingHandoff(pairingRecordName: nil, certificateName: nil)

    init(pairingRecordName: String?, certificateName: String?) {
        self.pairingRecordName = pairingRecordName
        self.certificateName = certificateName
    }

    var foundPairingRecordFile: Bool { pairingRecordName != nil }

    var foundCertificateFile: Bool { certificateName != nil }

    var foundBothFiles: Bool { foundPairingRecordFile && foundCertificateFile }

    /// One sentence for the banner, or `nil` when there is nothing to report.
    var banner: String? {
        switch (foundPairingRecordFile, foundCertificateFile) {
        case (true, true):
            return "Found a pairing-record file and a certificate file. Neither has "
                + "been validated or connected yet; import and inspect each before use."
        case (true, false):
            return "Found a pairing-record file. It has not been validated or used to "
                + "authenticate a live session; import and inspect it before use."
        case (false, true):
            return "Found a certificate file. It has not been validated or matched to "
                + "a provisioning profile; import and inspect it before signing."
        case (false, false):
            return nil
        }
    }

    /// The screen a first launch should open on, given this handoff.
    func suggestedStep(for plan: OnboardingPathPlan) -> OnboardingPathPlan.Step {
        guard plan.isSupported else { return .finish }
        // File names are only hints. This scan does not parse the credential,
        // validate a certificate chain, or establish an authenticated session.
        return plan.firstStep
    }

    /// Reads a directory for the two file kinds the installer leaves behind.
    ///
    /// Only the newest of each is reported, only regular files are considered, and
    /// a directory that cannot be read reports an empty handoff rather than an
    /// error: a first launch must still open when there is nothing to find.
    static func scan(directory: URL, fileManager: FileManager = .default) -> OnboardingHandoff {
        let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey]
        guard
            let entries = try? fileManager.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants])
        else { return .none }

        func newest(withExtension suffix: String) -> String? {
            let matches =
                entries
                .filter { $0.pathExtension.lowercased() == suffix }
                .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
                .map { url -> (URL, Date) in
                    let date =
                        (try? url.resourceValues(forKeys: [.contentModificationDateKey])
                            .contentModificationDate) ?? .distantPast
                    return (url, date)
                }
                .sorted { $0.1 > $1.1 }
            return matches.first?.0.lastPathComponent
        }

        return OnboardingHandoff(
            pairingRecordName: newest(withExtension: "mobiledevicepairing"),
            certificateName: newest(withExtension: "p12"))
    }
}
