//
//  PackageFileTypes.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import KagiStoreKit
import UniformTypeIdentifiers

/// The content types the app opens as a signable package.
///
/// A `.tipa` is the same zip as a `.ipa`, so the app has to accept both wherever
/// it accepts a package: the document picker, the share extension handoff, the
/// Files browser and Shortcuts. The declaration lives in one place because a
/// picker that offers the wrong types is a bug the user sees as "the file is
/// greyed out".
enum PackageFileTypes {
    /// `.ipa`. Resolved through Launch Services, falling back to the archive
    /// type so a simulator without the declaration still shows a picker.
    static let ipa: UTType =
        UTType(filenameExtension: PackageExportFormat.ipa.fileExtension)
        ?? .archive

    /// `.tipa`, declared by this bundle's `UTImportedTypeDeclarations`. Launch
    /// Services resolves it from that declaration; the MIME type is the fallback
    /// for a build whose plist has not been regenerated yet.
    static let tipa: UTType =
        UTType(filenameExtension: PackageExportFormat.tipa.fileExtension)
        ?? UTType(mimeType: PackageFileTypes.tipaMimeType)
        ?? .archive

    /// The MIME type the imported declaration registers for `.tipa`.
    static let tipaMimeType = "application/x-tipa"

    /// Every package type, in the order a picker shows them.
    static let all: [UTType] = [ipa, tipa]

    /// The picker list: the two package types plus the generic archive, because a
    /// package that arrived with no extension is still offered by some sources.
    static let importable: [UTType] = all + [.archive]

    /// Certificate, provisioning, pairing and tweak payloads the universal
    /// importer accepts alongside packages. Each is resolved by extension with a
    /// `public.data` parent, so a picker offers the file even on a device whose
    /// Launch Services has no declaration for it.
    static let certificate: UTType = type(for: "p12")
    static let certificateBundle: UTType = type(for: "bscert")
    static let provisioningProfile: UTType = type(for: "mobileprovision")
    static let pairingRecord: UTType = type(for: "mobiledevicepairing")
    static let tweakArchive: UTType = type(for: "deb")
    static let tweakLibrary: UTType = type(for: "dylib")

    /// Every file the universal importer accepts, in the order it lists them.
    ///
    /// One picker, one list: the Library's corner button is the entry point for
    /// anything the app can take, so the user never has to know which screen
    /// owns which extension.
    static let universal: [UTType] =
        all + [.archive, .propertyList]
        + [
            certificate, certificateBundle, provisioningProfile, pairingRecord,
            tweakArchive, tweakLibrary,
        ]

    /// A type for one extension, falling back to `public.data` so the picker
    /// still offers the file rather than greying it out.
    private static func type(for fileExtension: String) -> UTType {
        UTType(filenameExtension: fileExtension, conformingTo: .data) ?? .data
    }

    /// Whether `url` (or any URL in `urls`) is a package this build signs.
    static func isPackage(_ url: URL) -> Bool {
        PackageExportFormat.isPackage(fileName: url.lastPathComponent)
    }

    static func containsPackage(_ urls: [URL]) -> Bool {
        urls.contains(where: isPackage)
    }

    /// The format a picked file carries, for the export sheet and the importer.
    static func format(of url: URL) -> PackageExportFormat? {
        PackageExportFormat.inferred(fromFileName: url.lastPathComponent)
    }
}
