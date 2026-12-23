//
//  StructuralVerifier.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Structural post-sign verification shared by the Standard and
/// Native signers.
///
/// Confirms the output is a readable package whose identifier matches
/// what was signed, whose profile is embedded, and whose Mach-O images
/// all carry a signature blob. It does not re-parse signature contents
/// — that is the Native signer's deep verification.
enum StructuralVerifier {
    static func verify(
        outputURL: URL, expectedIdentifier: String,
        expectedImageCount: Int,
        expectedExtensionIdentifiers: [String] = [],
        expectedEmbeddedProfiles: [String: Data] = [:],
        expectedIdentityCertificateDER: Data? = nil,
        expectedTeamIdentifier: String? = nil,
        expectedDeviceUDID: String? = nil
    ) throws {
        let inspector = IPAInspector()
        let info: AppBundleInfo
        do {
            info = try inspector.inspect(contentsOf: outputURL)
        } catch {
            throw StoreError.signingFailed(
                "Post-sign verification could not read the output: \(error.localizedDescription)")
        }
        guard info.bundleIdentifier == expectedIdentifier else {
            throw StoreError.signingFailed(
                "Post-sign verification mismatch: \(info.bundleIdentifier) != \(expectedIdentifier)")
        }
        guard info.hasEmbeddedProfile else {
            throw StoreError.signingFailed(
                "Post-sign verification: embedded profile missing")
        }
        let actualExtensionIdentifiers = info.extensions.map(\.bundleIdentifier).sorted()
        guard actualExtensionIdentifiers == expectedExtensionIdentifiers.sorted() else {
            throw StoreError.signingFailed(
                "Post-sign verification: app extension set changed during signing")
        }
        if let expectedIdentityCertificateDER, let expectedTeamIdentifier {
            for (bundleIdentifier, profileData) in expectedEmbeddedProfiles {
                let selectedProfile: ProvisioningProfile
                do {
                    selectedProfile = try ProvisioningProfile.parse(profileData)
                } catch {
                    throw StoreError.signingFailed(
                        "Post-sign verification: selected profile for \(bundleIdentifier) could not be parsed")
                }
                guard selectedProfile.signatureVerified else {
                    throw StoreError.signingFailed(
                        "Post-sign verification: selected profile for \(bundleIdentifier) has no verified CMS signature and Apple trust chain")
                }
                guard selectedProfile.isValid() else {
                    throw StoreError.signingFailed(
                        "Post-sign verification: selected profile for \(bundleIdentifier) is expired or not yet valid")
                }
                guard selectedProfile.covers(bundleIdentifier: bundleIdentifier) else {
                    throw StoreError.signingFailed(
                        "Post-sign verification: selected profile does not authorize \(bundleIdentifier)")
                }
                guard selectedProfile.matches(teamIdentifier: expectedTeamIdentifier),
                    selectedProfile.developerCertificates.contains(expectedIdentityCertificateDER),
                    selectedProfile.isEligible(forDeviceUDID: expectedDeviceUDID)
                else {
                    throw StoreError.signingFailed(
                        "Post-sign verification: selected profile does not authorize the signing certificate and team for \(bundleIdentifier)")
                }
            }
        } else if expectedIdentityCertificateDER != nil || expectedTeamIdentifier != nil {
            throw StoreError.signingFailed(
                "Post-sign verification: incomplete signing identity expectations")
        }
        let archive = try ZipArchiveReader(contentsOf: outputURL)
        var verifiedProfileIdentifiers = Set<String>()
        for entry in archive.allEntries where entry.name.hasPrefix("Payload/")
            && entry.name.hasSuffix("/Info.plist")
            && (entry.name.contains(".app/") || entry.name.contains(".appex/"))
        {
            let infoData = try archive.extract(entry)
            guard let plist = try PropertyListSerialization.propertyList(
                from: infoData, options: [], format: nil) as? [String: Any],
                let identifier = plist["CFBundleIdentifier"] as? String
            else { continue }
            guard let expected = expectedEmbeddedProfiles[identifier] else { continue }
            let profileName = String(entry.name.dropLast("Info.plist".count))
                + "embedded.mobileprovision"
            guard let actual = try? archive.extract(name: profileName), actual == expected else {
                throw StoreError.signingFailed(
                    "Post-sign verification: selected profile missing or mismatched at \(profileName)")
            }
            verifiedProfileIdentifiers.insert(identifier)
        }
        guard verifiedProfileIdentifiers == Set(expectedEmbeddedProfiles.keys) else {
            throw StoreError.signingFailed(
                "Post-sign verification: one or more selected bundle profiles are missing")
        }

        // Every Mach-O in the repacked archive must carry a signature.
        var signedImages = 0
        for entry in archive.allEntries where !entry.isDirectory {
            let data = try archive.extract(entry)
            let prefix = Data(data.prefix(4))
            guard MachOImage.looksLikeMachO(prefix) else { continue }
            guard let image = try? MachOImage(data: data) else {
                // Fat containers are signed slice-by-slice before
                // packaging; any other Mach-O-shaped entry that cannot be
                // read is a failed envelope, never a file to skip.
                if MachOFatImage.looksLikeFat(prefix) { continue }
                throw StoreError.signingFailed(
                    "Post-sign verification: unreadable image \(entry.name)")
            }
            guard image.hasSignatureSlot, (image.signatureDataSize ?? 0) > 0 else {
                throw StoreError.signingFailed(
                    "Post-sign verification: unsigned image \(entry.name)")
            }
            signedImages += 1
        }
        guard signedImages >= expectedImageCount else {
            throw StoreError.signingFailed(
                "Post-sign verification: \(signedImages) signed images, expected \(expectedImageCount)")
        }
    }
}
