//
//  UniversalImportRouter.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import KagiStoreKit

/// What one file picked from the universal importer is, decided by extension.
///
/// The Library's corner button accepts packages, certificates, provisioning
/// profiles, pairing records and tweak payloads. Routing them by name before
/// reading anything means a `.p12` is never handed to the package extractor,
/// and an unknown file is refused once, with a sentence, rather than four times
/// by four subsystems.
enum UniversalImportRoute: Equatable {
    /// A package the signing pipeline can stage: `.ipa`, `.tipa`, an archive.
    case package
    /// A password-protected certificate bundle: `.p12`, `.bscert`.
    case certificate
    /// A provisioning profile: `.mobileprovision`.
    case provisioningProfile
    /// A pairing record: `.mobiledevicepairing`, `.plist`.
    case pairingRecord
    /// A tweak payload: `.deb`, `.dylib`.
    case tweak
    /// Nothing the app can act on.
    case unsupported

    /// One line saying what will happen, shown before the file is read.
    var explanation: String {
        switch self {
        case .package: "Inspected, then queued for signing or install."
        case .certificate: "Opens the certificate importer, which asks for its password."
        case .provisioningProfile: "Stored with your provisioning profiles."
        case .pairingRecord: "Opens the pairing tools that read this record."
        case .tweak: "Kept for the tweak vault used by Customize & Tweaks."
        case .unsupported: "KagiStore cannot open this file type."
        }
    }
}

enum UniversalImportRouter {
    /// The route for a file name, matched on its extension in lower case.
    static func route(for url: URL) -> UniversalImportRoute {
        switch url.pathExtension.lowercased() {
        case "ipa", "tipa", "zip":
            return .package
        case "p12", "bscert", "cer":
            return .certificate
        case "mobileprovision":
            return .provisioningProfile
        case "mobiledevicepairing", "plist":
            return .pairingRecord
        case "deb", "dylib":
            return .tweak
        default:
            return .unsupported
        }
    }

    /// Reads a bounded file the picker handed over, releasing the security
    /// scope it came with.
    ///
    /// The bound is the installer's own 4 GiB ceiling: a file larger than that
    /// could not be staged anyway, and refusing it here keeps the read off the
    /// memory of a phone that is already holding the picker.
    static func readBoundedData(of url: URL, maximumSize: Int64 = 4 * 1024 * 1024 * 1024)
        throws -> Data
    {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true else {
            throw UniversalImportError.notAFile
        }
        if let size = values.fileSize, Int64(size) > maximumSize {
            throw UniversalImportError.tooLarge
        }
        return try Data(contentsOf: url, options: .mappedIfSafe)
    }
}

enum UniversalImportError: Error, LocalizedError, Equatable {
    case notAFile
    case tooLarge

    var errorDescription: String? {
        switch self {
        case .notAFile: "That is a folder, not a file KagiStore can import."
        case .tooLarge: "That file is larger than the 4 GiB import limit."
        }
    }
}
