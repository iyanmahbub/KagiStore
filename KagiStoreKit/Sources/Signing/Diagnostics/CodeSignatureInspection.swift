//
//  CodeSignatureInspection.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Findings for one CodeDirectory slot. Alternate candidates are evaluated
/// independently; CMS binding is never inferred from the primary directory.
public struct CodeDirectoryCandidateReport: Codable, Sendable, Equatable, Identifiable {
    public var id: String { "slot-\(slot)" }
    public let slot: Int
    public let isPrimary: Bool
    public let codeDirectoryVersion: String?
    public let hashAlgorithm: String?
    public let codeDirectoryIdentifier: String?
    public let codeDirectoryTeamIdentifier: String?
    public let pageHashesVerified: Bool?
    public let specialSlotsVerified: Bool?
    /// Whether the SignerInfo public-key signature over the signed attributes passed.
    public let cmsSignatureVerified: Bool?
    /// Whether a signed CMS digest/agility attribute binds this exact directory.
    public let cmsToCodeDirectoryBindingVerified: Bool?
    public let selectionPriority: Int?
    public let diagnostic: String

    public init(
        slot: Int,
        isPrimary: Bool,
        codeDirectoryVersion: String? = nil,
        hashAlgorithm: String? = nil,
        codeDirectoryIdentifier: String? = nil,
        codeDirectoryTeamIdentifier: String? = nil,
        pageHashesVerified: Bool? = nil,
        specialSlotsVerified: Bool? = nil,
        cmsSignatureVerified: Bool? = nil,
        cmsToCodeDirectoryBindingVerified: Bool? = nil,
        selectionPriority: Int? = nil,
        diagnostic: String
    ) {
        self.slot = slot
        self.isPrimary = isPrimary
        self.codeDirectoryVersion = codeDirectoryVersion
        self.hashAlgorithm = hashAlgorithm
        self.codeDirectoryIdentifier = codeDirectoryIdentifier
        self.codeDirectoryTeamIdentifier = codeDirectoryTeamIdentifier
        self.pageHashesVerified = pageHashesVerified
        self.specialSlotsVerified = specialSlotsVerified
        self.cmsSignatureVerified = cmsSignatureVerified
        self.cmsToCodeDirectoryBindingVerified = cmsToCodeDirectoryBindingVerified
        self.selectionPriority = selectionPriority
        self.diagnostic = diagnostic
    }
}

/// Per-image inspection of Apple's embedded Mach-O code signature.
/// Verification states are deliberately independent: a valid CMS signature
/// does not establish an Apple certificate chain or global trust.
public struct CodeSignatureImageReport: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let imagePath: String
    public let sliceIndex: Int?
    public let sliceCPUType: UInt32?
    public let sliceCPUSubtype: UInt32?
    public let codeDirectoryCandidates: [CodeDirectoryCandidateReport]
    /// Hash-agility-authenticated directory slots; keys are decimal slot IDs.
    public let codeDirectoryCMSBindingStates: [String: Bool]
    public let cmsBoundCodeDirectorySlot: Int?
    public let cmsToCodeDirectoryBindingVerified: Bool?
    public let cmsHashAgilityV1Verified: Bool?
    public let cmsHashAgilityV2Verified: Bool?
    public let actualSignerCertificateIdentified: Bool?
    public let revocationStatusEstablished: Bool?
    public let codeDirectorySelectionNote: String?
    public let structureDetected: Bool?
    public let codeDirectoryVersion: String?
    public let codeDirectoryIdentifier: String?
    public let codeDirectoryFlags: UInt32?
    public let codeDirectoryTeamIdentifier: String?
    public let hashAlgorithm: String?
    public let pageSize: Int?
    public let codeSlotCount: Int?
    public let requirements: String?
    public let cmsDigestAlgorithm: String?
    public let cmsSignatureAlgorithm: String?
    public let actualSignerCommonName: String?
    public let actualSignerSHA256: String?
    public let pageHashesVerified: Bool?
    /// Present special-slot digests were compared with their bundle data.
    public let specialSlotsVerified: Bool?
    public let cmsSignatureVerified: Bool?
    public let signerIdentityMatched: Bool?
    public let certificateChainTrusted: Bool?
    public let provisioningProfileAuthenticated: Bool?
    /// Whether the CMS signer certificate appears in the embedded profile's
    /// developer-certificate list; this is not itself a trust decision.
    public let signerCertificateListedInProfile: Bool?
    public let profileCoversCodeDirectoryIdentifier: Bool?
    public let profileTeamMatchesCodeDirectoryTeam: Bool?
    public let embeddedEntitlementKeys: [String]
    public let missingProfileGrantKeys: [String]
    public let mismatchedProfileGrantKeys: [String]
    public let unsupportedProfileGrantKeys: [String]
    public let appleGlobalTrustEstablished: Bool
    public let diagnostic: String

    public init(
        id: String,
        imagePath: String? = nil,
        sliceIndex: Int? = nil,
        sliceCPUType: UInt32? = nil,
        sliceCPUSubtype: UInt32? = nil,
        codeDirectoryCandidates: [CodeDirectoryCandidateReport] = [],
        codeDirectoryCMSBindingStates: [String: Bool] = [:],
        cmsBoundCodeDirectorySlot: Int? = nil,
        cmsToCodeDirectoryBindingVerified: Bool? = nil,
        cmsHashAgilityV1Verified: Bool? = nil,
        cmsHashAgilityV2Verified: Bool? = nil,
        actualSignerCertificateIdentified: Bool? = nil,
        revocationStatusEstablished: Bool? = nil,
        codeDirectorySelectionNote: String? = nil,
        structureDetected: Bool?,
        codeDirectoryVersion: String? = nil,
        codeDirectoryIdentifier: String? = nil,
        codeDirectoryFlags: UInt32? = nil,
        codeDirectoryTeamIdentifier: String? = nil,
        hashAlgorithm: String? = nil,
        pageSize: Int? = nil,
        codeSlotCount: Int? = nil,
        requirements: String? = nil,
        cmsDigestAlgorithm: String? = nil,
        cmsSignatureAlgorithm: String? = nil,
        actualSignerCommonName: String? = nil,
        actualSignerSHA256: String? = nil,
        pageHashesVerified: Bool? = nil,
        specialSlotsVerified: Bool? = nil,
        cmsSignatureVerified: Bool? = nil,
        signerIdentityMatched: Bool? = nil,
        certificateChainTrusted: Bool? = nil,
        provisioningProfileAuthenticated: Bool? = nil,
        signerCertificateListedInProfile: Bool? = nil,
        profileCoversCodeDirectoryIdentifier: Bool? = nil,
        profileTeamMatchesCodeDirectoryTeam: Bool? = nil,
        embeddedEntitlementKeys: [String] = [],
        missingProfileGrantKeys: [String] = [],
        mismatchedProfileGrantKeys: [String] = [],
        unsupportedProfileGrantKeys: [String] = [],
        appleGlobalTrustEstablished: Bool = false,
        diagnostic: String
    ) {
        self.id = id
        self.imagePath = imagePath ?? id
        self.sliceIndex = sliceIndex
        self.sliceCPUType = sliceCPUType
        self.sliceCPUSubtype = sliceCPUSubtype
        self.codeDirectoryCandidates = codeDirectoryCandidates
        self.codeDirectoryCMSBindingStates = codeDirectoryCMSBindingStates
        self.cmsBoundCodeDirectorySlot = cmsBoundCodeDirectorySlot
        self.cmsToCodeDirectoryBindingVerified = cmsToCodeDirectoryBindingVerified
        self.cmsHashAgilityV1Verified = cmsHashAgilityV1Verified
        self.cmsHashAgilityV2Verified = cmsHashAgilityV2Verified
        self.actualSignerCertificateIdentified = actualSignerCertificateIdentified
        self.revocationStatusEstablished = revocationStatusEstablished
        self.codeDirectorySelectionNote = codeDirectorySelectionNote
        self.structureDetected = structureDetected
        self.codeDirectoryVersion = codeDirectoryVersion
        self.codeDirectoryIdentifier = codeDirectoryIdentifier
        self.codeDirectoryFlags = codeDirectoryFlags
        self.codeDirectoryTeamIdentifier = codeDirectoryTeamIdentifier
        self.hashAlgorithm = hashAlgorithm
        self.pageSize = pageSize
        self.codeSlotCount = codeSlotCount
        self.requirements = requirements
        self.cmsDigestAlgorithm = cmsDigestAlgorithm
        self.cmsSignatureAlgorithm = cmsSignatureAlgorithm
        self.actualSignerCommonName = actualSignerCommonName
        self.actualSignerSHA256 = actualSignerSHA256
        self.pageHashesVerified = pageHashesVerified
        self.specialSlotsVerified = specialSlotsVerified
        self.cmsSignatureVerified = cmsSignatureVerified
        self.signerIdentityMatched = signerIdentityMatched
        self.certificateChainTrusted = certificateChainTrusted
        self.provisioningProfileAuthenticated = provisioningProfileAuthenticated
        self.signerCertificateListedInProfile = signerCertificateListedInProfile
        self.profileCoversCodeDirectoryIdentifier = profileCoversCodeDirectoryIdentifier
        self.profileTeamMatchesCodeDirectoryTeam = profileTeamMatchesCodeDirectoryTeam
        self.embeddedEntitlementKeys = embeddedEntitlementKeys
        self.missingProfileGrantKeys = missingProfileGrantKeys
        self.mismatchedProfileGrantKeys = mismatchedProfileGrantKeys
        self.unsupportedProfileGrantKeys = unsupportedProfileGrantKeys
        self.appleGlobalTrustEstablished = appleGlobalTrustEstablished
        self.diagnostic = diagnostic
    }
}

/// Read-only wrapper over either archive reader, allowing the signing
/// verifier to validate a file-backed IPA without materializing the ZIP.
protocol SignatureArchiveAccess {
    var signatureEntries: [SignatureArchiveEntry] { get }
    func signatureRead(
        named name: String,
        maximumBytes: Int64,
        cancellationCheck: () throws -> Void
    ) throws -> Data
    func signatureSymlinkTarget(
        named name: String,
        maximumBytes: Int64,
        cancellationCheck: () throws -> Void
    ) throws -> String
}

extension SignatureArchiveAccess {
    func signatureRead(named name: String, maximumBytes: Int64) throws -> Data {
        try signatureRead(named: name, maximumBytes: maximumBytes, cancellationCheck: {})
    }

    func signatureSymlinkTarget(named name: String, maximumBytes: Int64) throws -> String {
        try signatureSymlinkTarget(named: name, maximumBytes: maximumBytes, cancellationCheck: {})
    }
}

struct SignatureArchiveEntry: Sendable {
    let name: String
    let isDirectory: Bool
    let isSymbolicLink: Bool
    let unixMode: UInt32
    let uncompressedSize: Int64
}

extension FileBackedZipArchiveReader: SignatureArchiveAccess {
    var signatureEntries: [SignatureArchiveEntry] {
        entries.map {
            SignatureArchiveEntry(
                name: $0.name,
                isDirectory: $0.isDirectory,
                isSymbolicLink: $0.isSymbolicLink,
                unixMode: $0.externalAttributes >> 16,
                uncompressedSize: $0.uncompressedSize)
        }
    }

    func signatureRead(
        named name: String,
        maximumBytes: Int64,
        cancellationCheck: () throws -> Void
    ) throws -> Data {
        try readEntry(
            named: name, maximumBytes: maximumBytes,
            cancellationCheck: cancellationCheck)
    }

    func signatureSymlinkTarget(
        named name: String,
        maximumBytes: Int64,
        cancellationCheck: () throws -> Void
    ) throws -> String {
        guard let entry = entries.first(where: { $0.name == name }), entry.isSymbolicLink else {
            throw FileBackedZipArchiveReader.ReaderError.invalidArchive(
                "Selected ZIP member is not a symbolic link.")
        }
        let data = try readEntry(
            named: name, maximumBytes: maximumBytes,
            allowSymbolicLinkPayload: true,
            cancellationCheck: cancellationCheck)
        guard let target = String(data: data, encoding: .utf8) else {
            throw FileBackedZipArchiveReader.ReaderError.invalidArchive(
                "Symbolic link target is not UTF-8.")
        }
        return target
    }
}

extension ZipArchiveReader: SignatureArchiveAccess {
    var signatureEntries: [SignatureArchiveEntry] {
        allEntries.map {
            SignatureArchiveEntry(
                name: $0.name,
                isDirectory: $0.isDirectory,
                isSymbolicLink: $0.isSymlink,
                unixMode: $0.externalAttributes >> 16,
                uncompressedSize: $0.uncompressedSize)
        }
    }

    func signatureRead(
        named name: String,
        maximumBytes: Int64,
        cancellationCheck: () throws -> Void
    ) throws -> Data {
        try cancellationCheck()
        guard let entry = entry(named: name), !entry.isDirectory, !entry.isSymlink else {
            throw ZipArchiveReader.ZipError.entryNotFound(name)
        }
        guard entry.uncompressedSize <= maximumBytes else {
            throw ZipArchiveReader.ZipError.extractionLimitExceeded(
                limit: "entry bytes", maximum: maximumBytes, actual: entry.uncompressedSize)
        }
        let data = try extract(entry, maximumUncompressedBytes: maximumBytes)
        try cancellationCheck()
        return data
    }

    func signatureSymlinkTarget(
        named name: String,
        maximumBytes: Int64,
        cancellationCheck: () throws -> Void
    ) throws -> String {
        guard let entry = entry(named: name), entry.isSymlink else {
            throw ZipArchiveReader.ZipError.entryNotFound(name)
        }
        try cancellationCheck()
        let data = try extract(entry, maximumUncompressedBytes: maximumBytes)
        try cancellationCheck()
        guard let target = String(data: data, encoding: .utf8) else {
            throw ZipArchiveReader.ZipError.unsupportedFeature("symbolic-link target is not UTF-8")
        }
        return target
    }
}

public struct CodeSignatureInspectionBatch: Sendable {
    public let images: [CodeSignatureImageReport]
    public let limitations: [String]

    public init(images: [CodeSignatureImageReport], limitations: [String]) {
        self.images = images
        self.limitations = limitations
    }
}

/// Internal safeguards for hostile or unusually large archives. Test and
/// product code can tune these without changing signing admission policy.
struct CodeSignatureInspectionLimits: Sendable {
    let maximumImageBytes: Int64
    let maximumCandidateImages: Int
    let maximumAggregateImageBytes: Int64
    let maximumSlicesPerImage: Int
    let maximumAdditionalDirectoryHashBytes: Int64

    static let standard = CodeSignatureInspectionLimits(
        maximumImageBytes: 64 * 1_024 * 1_024,
        maximumCandidateImages: 256,
        maximumAggregateImageBytes: 256 * 1_024 * 1_024,
        maximumSlicesPerImage: 32,
        maximumAdditionalDirectoryHashBytes: 512 * 1_024 * 1_024)
}

/// Bounds signature inspection to one candidate image at a time. The report
/// remains diagnostic; the signing pipeline's stricter verifier is still the
/// authority for output admission.
public struct CodeSignatureInspectionService: Sendable {
    public init() {}

    public func inspect(_ packageURL: URL) throws -> CodeSignatureInspectionBatch {
        try inspect(packageURL, limits: .standard)
    }

    func inspect(
        _ packageURL: URL,
        limits: CodeSignatureInspectionLimits
    ) throws -> CodeSignatureInspectionBatch {
        try SignatureVerifier.inspect(packageURL: packageURL, limits: limits)
    }
}
