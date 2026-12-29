//
//  OnboardingHandoff.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import KagiStoreKit

/// What the installer already left on this phone when KagiStore opens for the
/// first time.
///
/// The terminal installer pairs the device and signs the package before the app is
/// launched, so a first launch can legitimately arrive already paired and holding
/// the certificate that signed it. This type is the read-only answer to "what is
/// here" — it imports nothing, revokes nothing and deletes nothing. The wizard
/// uses it to open on the right screen and to say so in one sentence.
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

    var hasPairingRecord: Bool { pairingRecordName != nil }

    var hasCertificate: Bool { certificateName != nil }

    /// Both halves are present: the installer finished its work and the app has
    /// nothing left to set up.
    var isReady: Bool { hasPairingRecord && hasCertificate }

    /// One sentence for the banner, or `nil` when there is nothing to report.
    var banner: String? {
        switch (hasPairingRecord, hasCertificate) {
        case (true, true):
            return "The installer handed over a pairing record and a signing "
                + "certificate. KagiStore is ready to install apps, and it did not "
                + "revoke anything while importing them."
        case (true, false):
            return "The installer handed over a pairing record. Pairing is done; "
                + "sign in or import a certificate to sign packages."
        case (false, true):
            return "A signing certificate was handed over. Pairing is the one step "
                + "still to do."
        case (false, false):
            return nil
        }
    }

    /// The screen a first launch should open on, given this handoff.
    func suggestedStep(for plan: OnboardingPathPlan) -> OnboardingPathPlan.Step {
        guard plan.isSupported else { return .finish }
        if isReady { return .finish }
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
            let matches = entries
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
