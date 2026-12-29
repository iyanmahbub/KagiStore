//
//  SignatureVerifier.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CryptoKit
import Foundation
#if canImport(Security)
    import Security
#endif

/// Deep signature verification shared by the Standard and Native signers.
///
/// Walks the finished package and re-parses each Mach-O's embedded
/// signature: the superblob index, the code directory's header and
/// identity, every code-directory page hash recomputed against the
/// bytes on disk, bundle-ID alignment, special-slot hashes and the detached
/// CMS signature against the selected certificate. A signature that parses
/// but does not match its own content fails before output commit. This
/// verifies the generated signature and signer-key binding; profile trust is
/// independently checked by `ProvisioningProfile` / `StructuralVerifier`.
enum SignatureVerifier {
    enum VerificationError: LocalizedError, Equatable {
        case unreadablePackage
        case missingSignature(path: String)
        case malformedSuperblob(path: String)
        case missingCodeDirectory(path: String)
        case pageHashMismatch(path: String, page: Int)
        case missingCMS(path: String)
        case specialSlotMismatch(path: String, slot: Int)
        case missingBundleFile(path: String)
        case unreadableImage(path: String)
        case cmsSignatureInvalid(path: String)
        case cmsSignerMismatch(path: String)
        case unsupportedSignature(path: String, reason: String)
        case codeDirectoryIdentifierMismatch(path: String, expected: String, actual: String)
        case entitlementMismatch(path: String, key: String)

        var errorDescription: String? {
            switch self {
            case .unreadablePackage:
                return "The package archive could not be reopened as a readable regular IPA."
            case .missingSignature(let path):
                return "No signature is present in \(path)."
            case .malformedSuperblob(let path):
                return "The embedded signature is malformed in \(path)."
            case .missingCodeDirectory(let path):
                return "The code directory is missing or invalid in \(path)."
            case .pageHashMismatch(let path, let page):
                return "Code page \(page) does not match its recorded hash in \(path)."
            case .missingCMS(let path):
                return "The CMS signature is missing in \(path)."
            case .specialSlotMismatch(let path, let slot):
                return "Signature special slot \(slot) does not match bundle resources in \(path)."
            case .missingBundleFile(let path):
                return "A file committed by the signature is missing: \(path)."
            case .unreadableImage(let path):
                return "The signed Mach-O could not be read: \(path)."
            case .cmsSignatureInvalid(let path):
                return "The CMS signature does not verify against the signed CodeDirectory in \(path)."
            case .cmsSignerMismatch(let path):
                return "The CMS signer certificate does not match the selected signing identity in \(path)."
            case .unsupportedSignature(let path, let reason):
                return "Signature inspection for \(path) is unsupported: \(reason)"
            case .codeDirectoryIdentifierMismatch(let path, let expected, let actual):
                return "The CodeDirectory identifier in \(path) is \(actual), expected \(expected)."
            case .entitlementMismatch(let path, let key):
                return "Signed entitlement \(key) in \(path) is inconsistent with its authenticated profile."
            }
        }
    }

    static func verify(
        outputURL: URL,
        expectedCertificateDER: Data,
        cancellationCheck: () throws -> Void = {}
    ) throws {
        let archive: FileBackedZipArchiveReader
        do {
            archive = try FileBackedZipArchiveReader(contentsOf: outputURL)
        } catch {
            throw VerificationError.unreadablePackage
        }

        for entry in archive.entries where !entry.isDirectory && !entry.isSymbolicLink {
            try cancellationCheck()
            let data = try archive.readEntry(
                named: entry.name,
                maximumBytes: 512 * 1_024 * 1_024,
                cancellationCheck: cancellationCheck)
            let prefix = Data(data.prefix(4))
            if MachOFatImage.isFatContainer(prefix) {
                let slices: [MachOFatImage.Slice]
                do { slices = try MachOFatImage.parse(data) } catch {
                    throw VerificationError.unsupportedSignature(
                        path: entry.name,
                        reason: "universal container is malformed or uses an unsupported format")
                }
                for slice in slices {
                    try verifyThinImage(
                        slice.data,
                        path: entry.name,
                        archive: archive,
                        expectedCertificateDER: expectedCertificateDER)
                }
                continue
            }
            guard MachOImage.looksLikeMachO(prefix) else { continue }
            try verifyThinImage(
                data,
                path: entry.name,
                archive: archive,
                expectedCertificateDER: expectedCertificateDER)
        }
        try CodeResourcesVerifier.verify(
            archive: archive, cancellationCheck: cancellationCheck)
    }

    private static func verifyThinImage(
        _ data: Data,
        path: String,
        archive: any SignatureArchiveAccess,
        expectedCertificateDER: Data
    ) throws {
        guard let image = try? MachOImage(data: data) else {
            throw VerificationError.unreadableImage(path: path)
        }
        guard let offset = image.signatureDataOffset,
            let size = image.signatureDataSize, size > 0
        else {
            throw VerificationError.missingSignature(path: path)
        }
        guard offset >= 0, offset <= data.count, size <= data.count - offset else {
            throw VerificationError.malformedSuperblob(path: path)
        }
        let expectedIdentifier = try expectedCodeDirectoryIdentifier(
            for: path, archive: archive)
        _ = try verifySignature(
            in: data, offset: offset, size: size,
            path: path, archive: archive,
            expectedIdentifier: expectedIdentifier,
            expectedCertificateDER: expectedCertificateDER)
    }

    static func inspect(
        packageURL: URL,
        limits: CodeSignatureInspectionLimits = .standard
    ) throws -> CodeSignatureInspectionBatch {
        guard packageURL.isFileURL,
            ["ipa", "tipa"].contains(packageURL.pathExtension.lowercased()),
            let values = try? packageURL.resourceValues(
                forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
            values.isRegularFile == true, values.isSymbolicLink != true
        else { throw VerificationError.unreadablePackage }

        let archive = try FileBackedZipArchiveReader(contentsOf: packageURL)
        let entries = archive.entries
        let groupedEntries = Dictionary(grouping: entries, by: \.name)
        let duplicateNames = Set(groupedEntries.compactMap { $0.value.count > 1 ? $0.key : nil })
        let byName = Dictionary(entries.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        var candidatePaths = Set<String>()
        for entry in entries where !entry.isDirectory && !entry.isSymbolicLink {
            let lower = entry.name.lowercased()
            let unixMode = entry.externalAttributes >> 16
            if unixMode & 0o111 != 0 || lower.hasSuffix(".dylib") {
                candidatePaths.insert(entry.name)
            }
            guard entry.name.hasSuffix("/Info.plist"), entry.uncompressedSize <= 8 * 1_024 * 1_024 else {
                continue
            }
            let components = entry.name.split(separator: "/").map(String.init)
            guard components.count >= 3,
                CodeResourcesBuilder.isCodeBundleDirectory(components[components.count - 2]),
                let plistData = try? archive.readEntry(named: entry.name, maximumBytes: 8 * 1_024 * 1_024),
                let plist = try? PropertyListSerialization.propertyList(
                    from: plistData, options: [], format: nil) as? [String: Any],
                let executable = plist["CFBundleExecutable"] as? String,
                !executable.isEmpty, !executable.contains("/"), executable != ".", executable != ".."
            else { continue }
            let directory = components.dropLast().joined(separator: "/")
            candidatePaths.insert(directory + "/" + executable)
        }

        var reports: [CodeSignatureImageReport] = []
        var limitations = [
            "This pass examines bundle executable declarations, Unix executable-mode archive entries and .dylib members; other unmarked binary blobs may not be discovered.",
            "Certificate-chain trust, revocation, provisioning authorization and Apple-wide trust are not established by CMS signature verification.",
            "Alternate CodeDirectory page hashes are checked only for the supported SHA-256 CodeDirectory format. Alternate special-slot and CMS hash-agility binding remain unverified; CodeResources members are not all independently rehashed.",
        ]
        let sortedCandidates = candidatePaths.sorted()
        let orderedCandidates = Array(sortedCandidates.prefix(limits.maximumCandidateImages))
        if candidatePaths.count > limits.maximumCandidateImages {
            let omitted = Array(sortedCandidates.dropFirst(limits.maximumCandidateImages))
            limitations.append(
                "Only the first \(limits.maximumCandidateImages) of \(candidatePaths.count) candidate images were considered due to the inspection-count limit; omitted candidates are listed as partial/unverified image rows."
            )
            reports.append(
                contentsOf: omitted.map { path in
                    CodeSignatureImageReport(
                        id: path,
                        structureDetected: nil,
                        diagnostic:
                            "Partial inspection: candidate omitted because the configured image-count limit of \(limits.maximumCandidateImages) was reached; no signature conclusion was made."
                    )
                })
        }
        var remainingAdditionalDirectoryHashBytes = limits.maximumAdditionalDirectoryHashBytes
        var inspectedDeclaredBytes: Int64 = 0
        for path in orderedCandidates {
            guard let entry = byName[path], !entry.isDirectory, !entry.isSymbolicLink else { continue }
            if duplicateNames.contains(path) {
                reports.append(
                    CodeSignatureImageReport(
                        id: path, structureDetected: nil,
                        diagnostic: "Duplicate ZIP path makes the selected image ambiguous; no signature conclusion was made."))
                continue
            }
            guard entry.uncompressedSize <= limits.maximumImageBytes else {
                reports.append(
                    CodeSignatureImageReport(
                        id: path,
                        structureDetected: nil,
                        diagnostic:
                            "Candidate image exceeds the configured per-image inspection limit of \(limits.maximumImageBytes) bytes; no signature conclusion was made."
                    ))
                continue
            }
            guard entry.uncompressedSize <= limits.maximumAggregateImageBytes - inspectedDeclaredBytes else {
                reports.append(
                    CodeSignatureImageReport(
                        id: path, structureDetected: nil,
                        diagnostic: "Candidate image exceeds the remaining aggregate inspection budget; no signature conclusion was made."))
                continue
            }
            inspectedDeclaredBytes += entry.uncompressedSize
            let imageData: Data
            do {
                imageData = try archive.readEntry(named: path, maximumBytes: limits.maximumImageBytes)
            } catch {
                reports.append(
                    CodeSignatureImageReport(
                        id: path, structureDetected: nil,
                        diagnostic: "Candidate image could not be read and CRC-checked: \(error.localizedDescription)"))
                continue
            }
            if MachOFatImage.isFatContainer(imageData) {
                do {
                    let container = try MachOFatImage.inspectionContainer(
                        imageData, maximumSliceCount: limits.maximumSlicesPerImage)
                    for slice in container.slices {
                        let sliceBytes = Data(imageData[slice.range])
                        reports.append(
                            inspectImageSlice(
                                sliceBytes,
                                imagePath: path,
                                sliceIndex: slice.index,
                                expectedCPUType: slice.cputype,
                                expectedCPUSubtype: slice.cpusubtype,
                                archive: archive,
                                limits: limits,
                                remainingAdditionalDirectoryHashBytes: &remainingAdditionalDirectoryHashBytes))
                    }
                } catch {
                    reports.append(
                        CodeSignatureImageReport(
                            id: path, imagePath: path,
                            structureDetected: nil,
                            diagnostic: "Universal Mach-O container could not be safely parsed: \(error.localizedDescription)"))
                }
                continue
            }
            let prefix = Data(imageData.prefix(4))
            guard MachOImage.looksLikeMachO(prefix) else { continue }
            reports.append(
                inspectImageSlice(
                    imageData,
                    imagePath: path,
                    sliceIndex: 0,
                    expectedCPUType: nil,
                    expectedCPUSubtype: nil,
                    archive: archive,
                    limits: limits,
                    remainingAdditionalDirectoryHashBytes: &remainingAdditionalDirectoryHashBytes))
        }

        return CodeSignatureInspectionBatch(images: reports, limitations: limitations)
    }

    private static func inspectImageSlice(
        _ imageData: Data,
        imagePath: String,
        sliceIndex: Int,
        expectedCPUType: UInt32?,
        expectedCPUSubtype: UInt32?,
        archive: any SignatureArchiveAccess,
        limits: CodeSignatureInspectionLimits,
        remainingAdditionalDirectoryHashBytes: inout Int64
    ) -> CodeSignatureImageReport {
        let reportID = expectedCPUType == nil ? imagePath : "\(imagePath)#slice-\(sliceIndex)"
        let prefix = Data(imageData.prefix(4))
        guard MachOImage.looksLikeMachO(prefix) else {
            return CodeSignatureImageReport(
                id: reportID, imagePath: imagePath, sliceIndex: sliceIndex,
                sliceCPUType: expectedCPUType, sliceCPUSubtype: expectedCPUSubtype,
                structureDetected: nil,
                diagnostic: "Fat-container slice is not a recognized thin Mach-O; no signature conclusion was made.")
        }
        guard let image = try? MachOImage(data: imageData) else {
            let is32Bit =
                Array(prefix) == [0xCE, 0xFA, 0xED, 0xFE]
                || Array(prefix) == [0xFE, 0xED, 0xFA, 0xCE]
            return CodeSignatureImageReport(
                id: reportID, imagePath: imagePath, sliceIndex: sliceIndex,
                sliceCPUType: expectedCPUType, sliceCPUSubtype: expectedCPUSubtype,
                structureDetected: nil,
                diagnostic: is32Bit
                    ? "32-bit Mach-O slice detected; this inspector currently verifies only supported 64-bit little-endian slices."
                    : "Mach-O slice header or load commands are malformed or unsupported; no signature conclusion was made.")
        }
        let actualCPUType = readLittleEndianUInt32(imageData, at: 4)
        let actualCPUSubtype = readLittleEndianUInt32(imageData, at: 8)
        if let expectedCPUType,
            expectedCPUType != actualCPUType
                || (expectedCPUSubtype != nil && expectedCPUSubtype != actualCPUSubtype)
        {
            return CodeSignatureImageReport(
                id: reportID, imagePath: imagePath, sliceIndex: sliceIndex,
                sliceCPUType: expectedCPUType, sliceCPUSubtype: expectedCPUSubtype,
                structureDetected: true,
                diagnostic:
                    "Fat architecture-table CPU metadata conflicts with the embedded Mach-O slice header; signature verification was not attempted."
            )
        }
        guard let offset = image.signatureDataOffset,
            let size = image.signatureDataSize, size > 0
        else {
            return CodeSignatureImageReport(
                id: reportID, imagePath: imagePath, sliceIndex: sliceIndex,
                sliceCPUType: actualCPUType, sliceCPUSubtype: actualCPUSubtype,
                structureDetected: false,
                diagnostic: "Mach-O slice has no embedded LC_CODE_SIGNATURE slot.")
        }
        guard offset >= 0, size > 0, offset <= imageData.count,
            size <= imageData.count - offset
        else {
            return CodeSignatureImageReport(
                id: reportID, imagePath: imagePath, sliceIndex: sliceIndex,
                sliceCPUType: actualCPUType, sliceCPUSubtype: actualCPUSubtype,
                structureDetected: true,
                diagnostic: VerificationError.malformedSuperblob(path: imagePath).localizedDescription)
        }

        do {
            let expectedIdentifier = try expectedCodeDirectoryIdentifier(
                for: imagePath, archive: archive)
            let base = try verifySignature(
                in: imageData, offset: offset, size: size,
                path: imagePath, archive: archive,
                expectedIdentifier: expectedIdentifier,
                expectedCertificateDER: nil,
                enforceSigningProfile: false,
                enforceKagiRequirement: false,
                enforceHashAgility: false,
                maximumMemberBytes: limits.maximumImageBytes)
            let blob = Data(imageData[offset..<(offset + size)])
            let (directories, primaryBlob, alternateSelectionNote) =
                inspectDirectoryCandidates(
                    signatureBlob: blob,
                    image: imageData,
                    signatureOffset: offset,
                    primaryReport: base,
                    hashBudget: &remainingAdditionalDirectoryHashBytes)
            let selection =
                alternateSelectionNote
                ?? "Only primary CodeDirectory slot 0 was present; no alternate digest selection applies."
            let selectedNote =
                "\(selection) CMS cryptographic signature: \(base.cmsSignatureVerified == true ? "verified" : "not verified"); primary CMS-to-CodeDirectory binding: \(base.cmsToCodeDirectoryBindingVerified.map { $0 ? "verified" : "failed" } ?? "not established"); hash-agility v1: \(base.cmsHashAgilityV1Verified.map { $0 ? "verified" : "failed" } ?? "absent or unverified"); v2: \(base.cmsHashAgilityV2Verified.map { $0 ? "verified" : "failed" } ?? "absent or unverified")."
            let enriched = CodeSignatureImageReport(
                id: reportID,
                imagePath: imagePath,
                sliceIndex: sliceIndex,
                sliceCPUType: actualCPUType,
                sliceCPUSubtype: actualCPUSubtype,
                codeDirectoryCandidates: directories,
                codeDirectoryCMSBindingStates: base.codeDirectoryCMSBindingStates,
                cmsBoundCodeDirectorySlot: base.cmsToCodeDirectoryBindingVerified == true ? 0 : nil,
                cmsToCodeDirectoryBindingVerified: base.cmsToCodeDirectoryBindingVerified,
                cmsHashAgilityV1Verified: base.cmsHashAgilityV1Verified,
                cmsHashAgilityV2Verified: base.cmsHashAgilityV2Verified,
                actualSignerCertificateIdentified: base.actualSignerCertificateIdentified,
                revocationStatusEstablished: base.revocationStatusEstablished,
                codeDirectorySelectionNote: selectedNote,
                structureDetected: base.structureDetected,
                codeDirectoryVersion: base.codeDirectoryVersion,
                codeDirectoryIdentifier: base.codeDirectoryIdentifier,
                codeDirectoryFlags: base.codeDirectoryFlags,
                codeDirectoryTeamIdentifier: base.codeDirectoryTeamIdentifier,
                hashAlgorithm: base.hashAlgorithm,
                pageSize: base.pageSize,
                codeSlotCount: base.codeSlotCount,
                requirements: base.requirements,
                cmsDigestAlgorithm: base.cmsDigestAlgorithm,
                cmsSignatureAlgorithm: base.cmsSignatureAlgorithm,
                actualSignerCommonName: base.actualSignerCommonName,
                actualSignerSHA256: base.actualSignerSHA256,
                pageHashesVerified: base.pageHashesVerified,
                specialSlotsVerified: base.specialSlotsVerified,
                cmsSignatureVerified: base.cmsSignatureVerified,
                signerIdentityMatched: base.signerIdentityMatched,
                certificateChainTrusted: base.certificateChainTrusted,
                provisioningProfileAuthenticated: base.provisioningProfileAuthenticated,
                signerCertificateListedInProfile: base.signerCertificateListedInProfile,
                profileCoversCodeDirectoryIdentifier: base.profileCoversCodeDirectoryIdentifier,
                profileTeamMatchesCodeDirectoryTeam: base.profileTeamMatchesCodeDirectoryTeam,
                embeddedEntitlementKeys: base.embeddedEntitlementKeys,
                missingProfileGrantKeys: base.missingProfileGrantKeys,
                mismatchedProfileGrantKeys: base.mismatchedProfileGrantKeys,
                unsupportedProfileGrantKeys: base.unsupportedProfileGrantKeys,
                appleGlobalTrustEstablished: base.appleGlobalTrustEstablished,
                diagnostic: base.diagnostic)
            _ = primaryBlob
            return attachProfileFacts(to: enriched, imagePath: imagePath, archive: archive)
        } catch {
            return CodeSignatureImageReport(
                id: reportID, imagePath: imagePath, sliceIndex: sliceIndex,
                sliceCPUType: actualCPUType, sliceCPUSubtype: actualCPUSubtype,
                structureDetected: true,
                diagnostic: error.localizedDescription)
        }
    }

    private static func inspectDirectoryCandidates(
        signatureBlob: Data,
        image: Data,
        signatureOffset: Int,
        primaryReport: CodeSignatureImageReport,
        hashBudget: inout Int64
    ) -> ([CodeDirectoryCandidateReport], Data?, String?) {
        guard signatureBlob.count >= 12,
            readCSUInt32(signatureBlob, at: 0) == CodeSignatureBuilder.magicEmbeddedSignature
        else { return ([], nil, "CodeDirectory selection could not be determined: malformed superblob.") }
        let count = Int(readCSUInt32(signatureBlob, at: 8))
        guard count > 0, count <= 256, 12 + count * 8 <= signatureBlob.count else {
            return ([], nil, "CodeDirectory selection could not be determined: invalid superblob index.")
        }
        var indexed: [(slot: Int, offset: Int)] = []
        var seenSlots = Set<Int>()
        var seenOffsets = Set<Int>()
        for index in 0..<count {
            let base = 12 + index * 8
            let slot = Int(readCSUInt32(signatureBlob, at: base))
            let offset = Int(readCSUInt32(signatureBlob, at: base + 4))
            guard seenSlots.insert(slot).inserted,
                seenOffsets.insert(offset).inserted,
                offset >= 12 + count * 8,
                offset <= signatureBlob.count - 8
            else {
                return ([], nil, "CodeDirectory selection could not be determined: duplicate or out-of-bounds superblob index.")
            }
            indexed.append((slot, offset))
        }
        let byOffset = indexed.sorted { $0.offset < $1.offset }
        var dataBySlot: [Int: Data] = [:]
        for (position, member) in byOffset.enumerated() {
            let length = Int(readCSUInt32(signatureBlob, at: member.offset + 4))
            let nextOffset =
                position + 1 < byOffset.count
                ? byOffset[position + 1].offset : signatureBlob.count
            guard length >= 8, length <= signatureBlob.count - member.offset,
                member.offset + length <= nextOffset
            else {
                return ([], nil, "CodeDirectory selection could not be determined: malformed or overlapping superblob members.")
            }
            if member.slot == CodeSignatureBuilder.slotCodeDirectory
                || (member.slot >= 0x1000 && member.slot < 0x1005)
            {
                dataBySlot[member.slot] = Data(
                    signatureBlob[member.offset..<(member.offset + length)])
            }
        }
        var contiguousAlternateSlots = Set<Int>()
        var nextSlot = 0x1000
        while dataBySlot[nextSlot] != nil {
            contiguousAlternateSlots.insert(nextSlot)
            nextSlot += 1
        }
        let knownSlots = dataBySlot.keys.sorted()
        let primaryBlob = dataBySlot[0]
        var candidates: [CodeDirectoryCandidateReport] = []
        for slot in knownSlots {
            guard let data = dataBySlot[slot] else { continue }
            if slot == 0 {
                candidates.append(
                    CodeDirectoryCandidateReport(
                        slot: 0, isPrimary: true,
                        codeDirectoryVersion: primaryReport.codeDirectoryVersion,
                        hashAlgorithm: primaryReport.hashAlgorithm,
                        codeDirectoryIdentifier: primaryReport.codeDirectoryIdentifier,
                        codeDirectoryTeamIdentifier: primaryReport.codeDirectoryTeamIdentifier,
                        pageHashesVerified: primaryReport.pageHashesVerified,
                        specialSlotsVerified: primaryReport.specialSlotsVerified,
                        cmsSignatureVerified: primaryReport.cmsSignatureVerified,
                        cmsToCodeDirectoryBindingVerified: primaryReport.cmsToCodeDirectoryBindingVerified,
                        selectionPriority: hashPriority(for: primaryReport.hashAlgorithm),
                        diagnostic: "Primary slot 0; CMS binding status belongs to this exact CodeDirectory."))
            } else if !contiguousAlternateSlots.contains(slot) {
                candidates.append(
                    CodeDirectoryCandidateReport(
                        slot: slot, isPrimary: false,
                        diagnostic:
                            "Alternate slot is beyond a missing slot in the consecutive Apple alternate-directory sequence; it was not evaluated for selection."
                    ))
            } else {
                let inspected = inspectAlternateDirectory(
                    data, slot: slot, image: image,
                    signatureOffset: signatureOffset,
                    hashBudget: &hashBudget)
                candidates.append(
                    CodeDirectoryCandidateReport(
                        slot: inspected.slot,
                        isPrimary: inspected.isPrimary,
                        codeDirectoryVersion: inspected.codeDirectoryVersion,
                        hashAlgorithm: inspected.hashAlgorithm,
                        codeDirectoryIdentifier: inspected.codeDirectoryIdentifier,
                        codeDirectoryTeamIdentifier: inspected.codeDirectoryTeamIdentifier,
                        pageHashesVerified: inspected.pageHashesVerified,
                        cmsSignatureVerified: primaryReport.cmsSignatureVerified,
                        cmsToCodeDirectoryBindingVerified: primaryReport.codeDirectoryCMSBindingStates[String(slot)],
                        selectionPriority: inspected.selectionPriority,
                        diagnostic: inspected.diagnostic))
            }
        }
        let eligibleSlots = Set([0]).union(contiguousAlternateSlots)
        let eligible = candidates.filter { eligibleSlots.contains($0.slot) }
        let eligibleAlternates = eligible.filter { !$0.isPrimary }
        guard !eligibleAlternates.isEmpty else {
            let hasUnreachableAlternates = candidates.contains { !$0.isPrimary }
            return (
                candidates, primaryBlob,
                hasUnreachableAlternates
                    ? "Alternate CodeDirectory slots exist beyond a missing slot; Apple’s consecutive loader does not consider them. Primary slot 0 is the only eligible candidate."
                    : nil
            )
        }
        guard eligible.allSatisfy({ $0.selectionPriority != nil }) else {
            return (
                candidates, primaryBlob,
                "At least one consecutive CodeDirectory candidate has an unknown or malformed hash type; effective selection is not reported."
            )
        }
        let recognizedAlgorithms = eligible.compactMap(\.hashAlgorithm)
        if recognizedAlgorithms.count != Set(recognizedAlgorithms).count {
            return (
                candidates, primaryBlob,
                "Conflicting eligible CodeDirectory candidates use duplicate hash algorithms; no effective selection is reported."
            )
        }
        guard
            let preferred = eligible.filter({ $0.selectionPriority != nil })
                .min(by: { $0.selectionPriority! < $1.selectionPriority! })
        else {
            return (
                candidates, primaryBlob,
                "Alternate CodeDirectories are present, but none has a recognized Apple hash-priority algorithm; effective selection is unknown."
            )
        }
        let verifiedSuffix = preferred.pageHashesVerified == true ? "page hashes passed" : "not fully verified"
        return (
            candidates, primaryBlob,
            "Apple Security source priority makes slot \(preferred.slot) (\(preferred.hashAlgorithm ?? "unknown")) the preferred candidate among the consecutive eligible formats; its \(verifiedSuffix). CMS hash-agility binding for alternate directories is not checked, so effective runtime selection is not established."
        )
    }

    private static func inspectAlternateDirectory(
        _ directory: Data,
        slot: Int,
        image: Data,
        signatureOffset: Int,
        hashBudget: inout Int64
    ) -> CodeDirectoryCandidateReport {
        guard directory.count >= 88,
            readCSUInt32(directory, at: 0) == CodeSignatureBuilder.magicCodeDirectory
        else {
            return CodeDirectoryCandidateReport(
                slot: slot, isPrimary: false,
                diagnostic: "Alternate CodeDirectory has an invalid header or magic.")
        }
        let length = Int(readCSUInt32(directory, at: 4))
        guard length == directory.count else {
            return CodeDirectoryCandidateReport(
                slot: slot, isPrimary: false,
                diagnostic: "Alternate CodeDirectory length does not match its blob.")
        }
        let version = readCSUInt32(directory, at: 8)
        let versionString = String(format: "0x%08x", version)
        let hashType = directory[37]
        let hashSize = Int(directory[36])
        let algorithm: String
        let priority: Int?
        switch hashType {
        case 4: algorithm = "SHA-384"; priority = 0
        case 2: algorithm = "SHA-256"; priority = 1
        case 3: algorithm = "SHA-256-20"; priority = 2
        case 1: algorithm = "SHA-1"; priority = 3
        default: algorithm = "Hash type \(hashType)"; priority = nil
        }
        let identifierOffset = Int(readCSUInt32(directory, at: 20))
        let identifier: String? = {
            guard identifierOffset >= 88, identifierOffset < length,
                let end = directory[identifierOffset..<length].firstIndex(of: 0)
            else { return nil }
            return String(data: directory[identifierOffset..<end], encoding: .utf8)
        }()
        let teamOffset = version >= 0x20200 ? Int(readCSUInt32(directory, at: 48)) : 0
        let team: String? = {
            guard teamOffset > 0, teamOffset < length,
                let end = directory[teamOffset..<length].firstIndex(of: 0)
            else { return nil }
            return String(data: directory[teamOffset..<end], encoding: .utf8)
        }()
        guard version == CodeSignatureBuilder.codeDirectoryVersion,
            hashType == CodeSignatureBuilder.hashTypeSHA256,
            hashSize == CodeSignatureBuilder.hashSize,
            let identifier
        else {
            return CodeDirectoryCandidateReport(
                slot: slot, isPrimary: false,
                codeDirectoryVersion: versionString, hashAlgorithm: algorithm,
                codeDirectoryIdentifier: identifier,
                codeDirectoryTeamIdentifier: team,
                selectionPriority: priority,
                diagnostic:
                    "Alternate CodeDirectory is structurally identified but its version/hash/identifier is unsupported; page hashes are unverified. CMS-to-directory binding is shown independently when supported."
            )
        }
        let hashOffset = Int(readCSUInt32(directory, at: 16))
        let specialCount = Int(readCSUInt32(directory, at: 24))
        let codeCount = Int(readCSUInt32(directory, at: 28))
        let codeLimit = Int(readCSUInt32(directory, at: 32))
        let pageLog2 = Int(directory[39])
        guard pageLog2 > 0, pageLog2 <= 20,
            hashOffset >= 88, specialCount * hashSize <= hashOffset - 88,
            hashOffset + codeCount * hashSize <= length,
            codeLimit <= image.count, codeLimit <= signatureOffset
        else {
            return CodeDirectoryCandidateReport(
                slot: slot, isPrimary: false,
                codeDirectoryVersion: versionString, hashAlgorithm: algorithm,
                codeDirectoryIdentifier: identifier,
                codeDirectoryTeamIdentifier: team,
                selectionPriority: priority,
                diagnostic: "Alternate CodeDirectory geometry is malformed; no page hashes were verified.")
        }
        guard Int64(codeLimit) <= hashBudget else {
            return CodeDirectoryCandidateReport(
                slot: slot, isPrimary: false,
                codeDirectoryVersion: versionString, hashAlgorithm: algorithm,
                codeDirectoryIdentifier: identifier,
                codeDirectoryTeamIdentifier: team,
                selectionPriority: priority,
                diagnostic: "Alternate CodeDirectory skipped by the remaining aggregate hash-work budget.")
        }
        hashBudget -= Int64(codeLimit)
        let pageSize = 1 << pageLog2
        let computed = pageHashes(image: image, codeLimit: codeLimit, pageSize: pageSize)
        guard computed.count == codeCount else {
            return CodeDirectoryCandidateReport(
                slot: slot, isPrimary: false,
                codeDirectoryVersion: versionString, hashAlgorithm: algorithm,
                codeDirectoryIdentifier: identifier,
                codeDirectoryTeamIdentifier: team,
                pageHashesVerified: false,
                selectionPriority: priority,
                diagnostic: "Alternate CodeDirectory code-slot count does not cover its declared code limit.")
        }
        for (index, hash) in computed.enumerated() {
            let start = hashOffset + index * hashSize
            guard Data(directory[start..<(start + hashSize)]) == hash else {
                return CodeDirectoryCandidateReport(
                    slot: slot, isPrimary: false,
                    codeDirectoryVersion: versionString, hashAlgorithm: algorithm,
                    codeDirectoryIdentifier: identifier,
                    codeDirectoryTeamIdentifier: team,
                    pageHashesVerified: false,
                    selectionPriority: priority,
                    diagnostic: "Alternate CodeDirectory page hash mismatch at page \(index).")
            }
        }
        return CodeDirectoryCandidateReport(
            slot: slot, isPrimary: false,
            codeDirectoryVersion: versionString, hashAlgorithm: algorithm,
            codeDirectoryIdentifier: identifier,
            codeDirectoryTeamIdentifier: team,
            pageHashesVerified: true,
            cmsSignatureVerified: nil,
            selectionPriority: priority,
            diagnostic:
                "Alternate CodeDirectory page hashes verified independently. Alternate special-slot hashes and resource-seal members are not independently verified; CMS binding is reported separately."
        )
    }

    private static func hashPriority(for algorithm: String?) -> Int? {
        switch algorithm {
        case "SHA-384": return 0
        case "SHA-256": return 1
        case "SHA-256-20": return 2
        case "SHA-1": return 3
        default: return nil
        }
    }

    private static func decodeEntitlements(
        in blob: Data,
        range: Range<Int>
    ) -> [String: Any]? {
        guard range.count >= 8,
            readCSUInt32(blob, at: range.lowerBound) == CodeSignatureBuilder.magicEntitlements
        else { return nil }
        let length = Int(readCSUInt32(blob, at: range.lowerBound + 4))
        guard length >= 8, length <= range.count else { return nil }
        let bytes = Data(blob[(range.lowerBound + 8)..<(range.lowerBound + length)])
        return
            (try? PropertyListSerialization.propertyList(
                from: bytes, options: [], format: nil)) as? [String: Any]
    }

    private static func containingProfile(
        for imagePath: String,
        archive: any SignatureArchiveAccess
    ) -> ProvisioningProfile? {
        let components = imagePath.split(separator: "/").map(String.init)
        guard
            let index = components.indices.reversed().first(where: {
                components[$0].hasSuffix(".appex") || components[$0].hasSuffix(".app")
            })
        else { return nil }
        let profilePath = components[...index].joined(separator: "/") + "/embedded.mobileprovision"
        let matches = archive.signatureEntries.filter {
            $0.name == profilePath && !$0.isDirectory && !$0.isSymbolicLink
        }
        guard matches.count == 1,
            let bytes = try? archive.signatureRead(named: profilePath, maximumBytes: 16 * 1_024 * 1_024)
        else { return nil }
        return try? ProvisioningProfile.parse(bytes)
    }

    private static func attachProfileFacts(
        to report: CodeSignatureImageReport,
        imagePath: String,
        archive: any SignatureArchiveAccess
    ) -> CodeSignatureImageReport {
        let components = imagePath.split(separator: "/").map(String.init)
        guard
            let bundleIndex = components.indices.reversed().first(where: {
                components[$0].hasSuffix(".app") || components[$0].hasSuffix(".appex")
            })
        else { return report }
        let bundlePath = components[...bundleIndex].joined(separator: "/")
        let profilePath = bundlePath + "/embedded.mobileprovision"
        let profileEntries = archive.signatureEntries.filter {
            $0.name == profilePath && !$0.isDirectory && !$0.isSymbolicLink
        }
        guard profileEntries.count == 1,
            let bytes = try? archive.signatureRead(named: profilePath, maximumBytes: 16 * 1_024 * 1_024),
            let profile = try? ProvisioningProfile.parse(bytes)
        else { return report }

        let signerListed: Bool?
        if let signerHash = report.actualSignerSHA256 {
            signerListed = profile.developerCertificates.contains { certificate in
                SHA256.hash(certificate).hexEncodedString == signerHash
            }
        } else {
            signerListed = nil
        }
        let containsNestedCode = components.dropFirst(bundleIndex + 1).contains {
            $0.hasSuffix(".framework") || $0.hasSuffix(".dylib")
        }
        let coversIdentifier =
            containsNestedCode
            ? nil
            : report.codeDirectoryIdentifier.map {
                profile.covers(bundleIdentifier: $0)
            }
        let teamMatches = report.codeDirectoryTeamIdentifier.map {
            profile.teamIdentifiers.contains($0)
        }
        return CodeSignatureImageReport(
            id: report.id,
            imagePath: report.imagePath,
            sliceIndex: report.sliceIndex,
            sliceCPUType: report.sliceCPUType,
            sliceCPUSubtype: report.sliceCPUSubtype,
            codeDirectoryCandidates: report.codeDirectoryCandidates,
            codeDirectoryCMSBindingStates: report.codeDirectoryCMSBindingStates,
            cmsBoundCodeDirectorySlot: report.cmsBoundCodeDirectorySlot,
            cmsToCodeDirectoryBindingVerified: report.cmsToCodeDirectoryBindingVerified,
            cmsHashAgilityV1Verified: report.cmsHashAgilityV1Verified,
            cmsHashAgilityV2Verified: report.cmsHashAgilityV2Verified,
            actualSignerCertificateIdentified: report.actualSignerCertificateIdentified,
            revocationStatusEstablished: report.revocationStatusEstablished,
            codeDirectorySelectionNote: report.codeDirectorySelectionNote,
            structureDetected: report.structureDetected,
            codeDirectoryVersion: report.codeDirectoryVersion,
            codeDirectoryIdentifier: report.codeDirectoryIdentifier,
            codeDirectoryFlags: report.codeDirectoryFlags,
            codeDirectoryTeamIdentifier: report.codeDirectoryTeamIdentifier,
            hashAlgorithm: report.hashAlgorithm,
            pageSize: report.pageSize,
            codeSlotCount: report.codeSlotCount,
            requirements: report.requirements,
            cmsDigestAlgorithm: report.cmsDigestAlgorithm,
            cmsSignatureAlgorithm: report.cmsSignatureAlgorithm,
            actualSignerCommonName: report.actualSignerCommonName,
            actualSignerSHA256: report.actualSignerSHA256,
            pageHashesVerified: report.pageHashesVerified,
            specialSlotsVerified: report.specialSlotsVerified,
            cmsSignatureVerified: report.cmsSignatureVerified,
            signerIdentityMatched: report.signerIdentityMatched,
            certificateChainTrusted: report.certificateChainTrusted,
            provisioningProfileAuthenticated: profile.signatureVerified,
            signerCertificateListedInProfile: signerListed,
            profileCoversCodeDirectoryIdentifier: coversIdentifier,
            profileTeamMatchesCodeDirectoryTeam: teamMatches,
            embeddedEntitlementKeys: report.embeddedEntitlementKeys,
            missingProfileGrantKeys: report.missingProfileGrantKeys,
            mismatchedProfileGrantKeys: report.mismatchedProfileGrantKeys,
            unsupportedProfileGrantKeys: report.unsupportedProfileGrantKeys,
            appleGlobalTrustEstablished: report.appleGlobalTrustEstablished,
            diagnostic: report.diagnostic)
    }

    /// Parses one embedded signature superblob and checks it against
    /// the image it came from — and, for the bundle-relative special
    /// slots, against the sibling files the archive carries.
    private static func verifySignature(
        in image: Data, offset: Int, size: Int,
        path: String,
        archive: any SignatureArchiveAccess,
        expectedIdentifier: String,
        expectedCertificateDER: Data?,
        enforceSigningProfile: Bool = true,
        enforceKagiRequirement: Bool = true,
        enforceHashAgility: Bool = true,
        maximumMemberBytes: Int64 = Int64.max
    ) throws -> CodeSignatureImageReport {
        // Fresh copies keep indices zero-based, so member offsets read
        // straight from the file layout.
        let blob = Data(image[offset..<(offset + size)])

        // Superblob header: magic, length, member count, then the
        // (slot, offset) index.
        guard blob.count >= 12 else {
            throw VerificationError.malformedSuperblob(path: path)
        }
        let magic = readCSUInt32(blob, at: 0)
        guard magic == CodeSignatureBuilder.magicEmbeddedSignature else {
            throw VerificationError.malformedSuperblob(path: path)
        }
        let count = Int(readCSUInt32(blob, at: 8))
        let declaredLength = Int(readCSUInt32(blob, at: 4))
        let indexEnd = 12 + count * 8
        guard count > 0, indexEnd <= blob.count,
            declaredLength == blob.count
        else {
            throw VerificationError.malformedSuperblob(path: path)
        }

        var seenSlots = Set<Int>()
        var memberRanges: [Range<Int>] = []
        var codeDirectoryRange: Range<Int>?
        var codeDirectoryEntries: [(slot: Int, data: Data)] = []
        var cmsRange: Range<Int>?
        var entitlementsRange: Range<Int>?
        var derEntitlementsRange: Range<Int>?
        var requirementsRange: Range<Int>?
        for index in 0..<count {
            let base = 12 + index * 8
            let slot = Int(readCSUInt32(blob, at: base))
            let memberOffset = Int(readCSUInt32(blob, at: base + 4))
            guard seenSlots.insert(slot).inserted,
                memberOffset >= indexEnd,
                memberOffset <= blob.count - 8
            else {
                throw VerificationError.malformedSuperblob(path: path)
            }
            let memberLength = Int(readCSUInt32(blob, at: memberOffset + 4))
            guard memberLength >= 8, memberLength <= blob.count - memberOffset else {
                throw VerificationError.malformedSuperblob(path: path)
            }
            let memberRange = memberOffset..<(memberOffset + memberLength)
            memberRanges.append(memberRange)
            if slot == CodeSignatureBuilder.slotCodeDirectory
                || (slot >= 0x1000 && slot < 0x1005)
            {
                codeDirectoryEntries.append((slot, Data(blob[memberRange])))
                if slot == CodeSignatureBuilder.slotCodeDirectory {
                    codeDirectoryRange = memberRange
                }
            }
            if slot == CodeSignatureBuilder.slotSignature {
                guard memberLength >= 8,
                    readCSUInt32(blob, at: memberOffset) == CodeSignatureBuilder.magicBlobWrapper
                else {
                    throw VerificationError.malformedSuperblob(path: path)
                }
                cmsRange = (memberOffset + 8)..<(memberOffset + memberLength)
            } else if slot == CodeSignatureBuilder.slotRequirements {
                let length = Int(readCSUInt32(blob, at: memberOffset + 4))
                guard length >= 12, memberOffset + length <= blob.count else {
                    throw VerificationError.malformedSuperblob(path: path)
                }
                requirementsRange = memberOffset..<(memberOffset + length)
            } else if slot == CodeSignatureBuilder.slotEntitlements {
                let length = Int(readCSUInt32(blob, at: memberOffset + 4))
                guard length >= 8, memberOffset + length <= blob.count else {
                    throw VerificationError.malformedSuperblob(path: path)
                }
                entitlementsRange = memberOffset..<(memberOffset + length)
            } else if slot == CodeSignatureBuilder.slotDEREntitlements {
                let length = Int(readCSUInt32(blob, at: memberOffset + 4))
                guard length >= 8, memberOffset + length <= blob.count else {
                    throw VerificationError.malformedSuperblob(path: path)
                }
                derEntitlementsRange = memberOffset..<(memberOffset + length)
            }
        }

        let orderedMemberRanges = memberRanges.sorted { $0.lowerBound < $1.lowerBound }
        for (left, right) in zip(orderedMemberRanges, orderedMemberRanges.dropFirst()) {
            guard left.upperBound <= right.lowerBound else {
                throw VerificationError.malformedSuperblob(path: path)
            }
        }
        guard let cdRange = codeDirectoryRange else {
            throw VerificationError.missingCodeDirectory(path: path)
        }
        guard cmsRange != nil else {
            throw VerificationError.missingCMS(path: path)
        }

        // Code directory header: magic, version, flags, hashOffset,
        // identOffset, nSpecialSlots, nCodeSlots, codeLimit, hashSize,
        // hashType.
        let cd = Data(blob[cdRange])
        guard cd.count >= 88,
            readCSUInt32(cd, at: 0) == CodeSignatureBuilder.magicCodeDirectory
        else {
            throw VerificationError.missingCodeDirectory(path: path)
        }
        // The recorded length must cover the header and stay inside the
        // member (the slice may run to the end of the superblob).
        let cdLength = Int(readCSUInt32(cd, at: 4))
        guard cdLength >= 88, cdLength <= cd.count else {
            throw VerificationError.missingCodeDirectory(path: path)
        }
        let cdEnd = cd.startIndex + cdLength
        let cdVersion = readCSUInt32(cd, at: 8)
        guard cdVersion == CodeSignatureBuilder.codeDirectoryVersion else {
            throw VerificationError.unsupportedSignature(
                path: path, reason: "Only CodeDirectory version 2.4 is currently parsed.")
        }
        let cdFlags = readCSUInt32(cd, at: 12)
        let hashOffset = Int(readCSUInt32(cd, at: 16))
        let identOffset = Int(readCSUInt32(cd, at: 20))
        let nSpecialSlots = Int(readCSUInt32(cd, at: 24))
        let nCodeSlots = Int(readCSUInt32(cd, at: 28))
        let codeLimit = Int(readCSUInt32(cd, at: 32))
        let hashSize = Int(cd[cd.startIndex + 36])
        let hashType = cd[cd.startIndex + 37]
        let pageSizeLog2 = Int(cd[cd.startIndex + 39])
        guard hashSize == 32, hashType == 2 else {
            throw VerificationError.unsupportedSignature(
                path: path,
                reason: "Only SHA-256 CodeDirectory page hashes (type 2, 32 bytes) are currently verified.")
        }
        guard pageSizeLog2 > 0, pageSizeLog2 <= 20,
            identOffset >= 88, identOffset < cdLength,
            hashOffset >= 88, nSpecialSlots * hashSize <= hashOffset - 88,
            hashOffset + nCodeSlots * hashSize <= cdLength,
            codeLimit <= image.count, codeLimit <= offset
        else {
            throw VerificationError.missingCodeDirectory(path: path)
        }

        // The identifier must be a non-empty C string inside the blob.
        let identStart = cd.startIndex + identOffset
        var identEnd = identStart
        while identEnd < cdEnd, cd[identEnd] != 0 {
            identEnd += 1
        }
        guard identEnd > identStart else {
            throw VerificationError.missingCodeDirectory(path: path)
        }

        // Recompute every page hash against the image bytes and compare
        // with what the directory recorded.
        let contentEnd = min(codeLimit, image.count)
        let pageSize = 1 << pageSizeLog2
        let recomputed = Self.pageHashes(
            image: image,
            codeLimit: contentEnd,
            pageSize: pageSize)
        guard recomputed.count == nCodeSlots else {
            throw VerificationError.missingCodeDirectory(path: path)
        }
        for (page, expected) in recomputed.enumerated() {
            let storedStart = cd.startIndex + hashOffset + page * hashSize
            let stored = cd[storedStart..<(storedStart + hashSize)]
            guard Data(stored) == expected else {
                throw VerificationError.pageHashMismatch(path: path, page: page)
            }
        }

        // Special slots must match the content they commit to: the
        // requirements rebuilt from the identifier, the entitlements and
        // DER members inside this superblob, and the sibling Info.plist
        // and CodeResources seal the archive carries next to the image.
        func recordedSpecial(_ slot: Int) -> Data? {
            guard slot >= 1, slot <= nSpecialSlots else { return nil }
            let start = hashOffset - slot * hashSize
            guard start >= 88, start + hashSize <= cdLength else { return nil }
            let bytes = cd[(cd.startIndex + start)..<(cd.startIndex + start + hashSize)]
            guard bytes.contains(where: { $0 != 0 }) else { return nil }
            return Data(bytes)
        }
        func expectSpecial(
            _ slot: Int, _ recorded: Data?,
            _ recomputed: Data
        ) throws {
            guard let recorded else { return }
            guard SHA256.hash(recomputed) == recorded else {
                throw VerificationError.specialSlotMismatch(path: path, slot: slot)
            }
        }
        func sibling(_ name: String) throws -> Data {
            let components = path.split(separator: "/").map(String.init)
            let prefix =
                components.dropLast().isEmpty
                ? "" : components.dropLast().joined(separator: "/") + "/"
            let matches = archive.signatureEntries.filter {
                $0.name == prefix + name && !$0.isDirectory
            }
            guard !matches.isEmpty else {
                throw VerificationError.missingBundleFile(path: prefix + name)
            }
            guard matches.count == 1 else {
                throw VerificationError.unsupportedSignature(
                    path: path, reason: "Duplicate archive members make a signed bundle file ambiguous.")
            }
            return try archive.signatureRead(
                named: prefix + name,
                maximumBytes: maximumMemberBytes)
        }

        let identifier = String(decoding: cd[identStart..<identEnd], as: UTF8.self)
        let requirementSummary = requirementsRange.flatMap {
            Self.requirementDescription(Data(blob[$0]))
        }
        if requirementsRange != nil && requirementSummary == nil {
            throw VerificationError.malformedSuperblob(path: path)
        }
        guard identifier == expectedIdentifier else {
            throw VerificationError.codeDirectoryIdentifierMismatch(
                path: path, expected: expectedIdentifier, actual: identifier)
        }
        if enforceKagiRequirement {
            try expectSpecial(
                CodeSignatureBuilder.specialSlotRequirements,
                recordedSpecial(CodeSignatureBuilder.specialSlotRequirements),
                CodeSignatureBuilder.requirementsBlob(identifier: identifier))
        } else if let requirementsRange {
            try expectSpecial(
                CodeSignatureBuilder.specialSlotRequirements,
                recordedSpecial(CodeSignatureBuilder.specialSlotRequirements),
                Data(blob[requirementsRange]))
        } else if recordedSpecial(CodeSignatureBuilder.specialSlotRequirements) != nil {
            throw VerificationError.specialSlotMismatch(
                path: path, slot: CodeSignatureBuilder.specialSlotRequirements)
        }
        if try requiresProvisionedEntitlements(path: path, archive: archive),
            entitlementsRange == nil
        {
            throw VerificationError.entitlementMismatch(
                path: path, key: "missing app executable entitlement slot")
        }
        if let range = entitlementsRange {
            try expectSpecial(
                CodeSignatureBuilder.specialSlotEntitlements,
                recordedSpecial(CodeSignatureBuilder.specialSlotEntitlements),
                Data(blob[range]))
            if enforceSigningProfile {
                try verifyEntitlementIdentity(
                    blob: blob,
                    range: range,
                    derRange: derEntitlementsRange,
                    imagePath: path,
                    expectedIdentifier: expectedIdentifier,
                    archive: archive)
            } else {
                try verifyEntitlementBundleIdentity(
                    blob: blob, range: range, imagePath: path,
                    expectedIdentifier: expectedIdentifier)
            }
        }
        if let range = derEntitlementsRange {
            try expectSpecial(
                CodeSignatureBuilder.specialSlotDEREntitlements,
                recordedSpecial(CodeSignatureBuilder.specialSlotDEREntitlements),
                Data(blob[range]))
        }
        if recordedSpecial(CodeSignatureBuilder.specialSlotInfoPlist) != nil {
            try expectSpecial(
                CodeSignatureBuilder.specialSlotInfoPlist,
                recordedSpecial(CodeSignatureBuilder.specialSlotInfoPlist),
                try sibling("Info.plist"))
        }
        if recordedSpecial(CodeSignatureBuilder.specialSlotResources) != nil {
            try expectSpecial(
                CodeSignatureBuilder.specialSlotResources,
                recordedSpecial(CodeSignatureBuilder.specialSlotResources),
                try sibling("_CodeSignature/CodeResources"))
        }
        guard let cmsRange else {
            throw VerificationError.missingCMS(path: path)
        }
        let paddedCMS = Data(blob[cmsRange])
        var cmsReader = DERReader(data: paddedCMS)
        guard let cmsElement = try cmsReader.next(), cmsElement.isSequence else {
            throw VerificationError.cmsSignatureInvalid(path: path)
        }
        let cmsEnd = cmsElement.end
        guard paddedCMS.count - cmsEnd <= 3,
            paddedCMS[cmsEnd...].allSatisfy({ $0 == 0 })
        else { throw VerificationError.cmsSignatureInvalid(path: path) }
        let cmsData = Data(paddedCMS[..<cmsEnd])
        let entriesBySlot = Dictionary(
            codeDirectoryEntries.map { ($0.slot, $0.data) },
            uniquingKeysWith: { first, _ in first })
        var loadedSlots = [CodeSignatureBuilder.slotCodeDirectory]
        var alternateSlot = 0x1000
        while alternateSlot < 0x1005, entriesBySlot[alternateSlot] != nil {
            loadedSlots.append(alternateSlot)
            alternateSlot += 1
        }
        let cmsHashInputs: [CodeDirectoryHashInput] = loadedSlots.compactMap { slot in
            guard let data = entriesBySlot[slot], data.count >= 44 else { return nil }
            return CodeDirectoryHashInput(slot: slot, bytes: data, hashType: data[37])
        }
        let cmsFacts = try verifyDetachedCodeSignatureCMSFacts(
            cmsData,
            codeDirectory: Data(cd.prefix(cdLength)),
            codeDirectories: cmsHashInputs,
            expectedCertificateDER: expectedCertificateDER,
            path: path)
        if enforceHashAgility,
            cmsFacts.primaryCodeDirectoryBindingVerified == false
                || cmsFacts.hashAgilityV1Verified == false
                || cmsFacts.hashAgilityV2Verified == false
        {
            throw VerificationError.cmsSignatureInvalid(path: path)
        }

        let embeddedEntitlements = entitlementsRange.flatMap {
            decodeEntitlements(in: blob, range: $0)
        }
        let embeddedEntitlementKeys = embeddedEntitlements.map { $0.keys.sorted() } ?? []
        var missingProfileGrantKeys: [String] = []
        var mismatchedProfileGrantKeys: [String] = []
        var unsupportedProfileGrantKeys: [String] = []
        if let embeddedEntitlements,
            let containingProfile = containingProfile(for: path, archive: archive)
        {
            for (key, value) in embeddedEntitlements {
                switch PlistDiff.match(
                    key: key,
                    value: value,
                    against: containingProfile.entitlements,
                    applicationIdentifierPrefix: containingProfile.applicationIdentifierPrefix)
                {
                case .matches: break
                case .missing: missingProfileGrantKeys.append(key)
                case .differs: mismatchedProfileGrantKeys.append(key)
                case .unsupported: unsupportedProfileGrantKeys.append(key)
                }
            }
            missingProfileGrantKeys.sort()
            mismatchedProfileGrantKeys.sort()
            unsupportedProfileGrantKeys.sort()
        }
        let teamOffset = cdVersion >= 0x20200 ? Int(readCSUInt32(cd, at: 48)) : 0
        let teamIdentifier =
            teamOffset > 0 && teamOffset < cdLength
            ? Self.cString(in: cd, start: teamOffset, end: cdEnd) : nil
        let certificate = try? X509Certificate(der: cmsFacts.signerCertificateDER)
        return CodeSignatureImageReport(
            id: path,
            codeDirectoryCMSBindingStates: Dictionary(
                cmsFacts.hashAgilityDirectoryBindings.map { (String($0.key), $0.value) },
                uniquingKeysWith: { first, _ in first }),
            cmsToCodeDirectoryBindingVerified: cmsFacts.primaryCodeDirectoryBindingVerified,
            cmsHashAgilityV1Verified: cmsFacts.hashAgilityV1Verified,
            cmsHashAgilityV2Verified: cmsFacts.hashAgilityV2Verified,
            actualSignerCertificateIdentified: true,
            revocationStatusEstablished: nil,
            structureDetected: true,
            codeDirectoryVersion: String(format: "0x%08x", cdVersion),
            codeDirectoryIdentifier: identifier,
            codeDirectoryFlags: cdFlags,
            codeDirectoryTeamIdentifier: teamIdentifier,
            hashAlgorithm: "SHA-256",
            pageSize: pageSize,
            codeSlotCount: nCodeSlots,
            requirements: requirementSummary,
            cmsDigestAlgorithm: cmsFacts.digestAlgorithm,
            cmsSignatureAlgorithm: cmsFacts.signatureAlgorithm,
            actualSignerCommonName: certificate?.commonName,
            actualSignerSHA256: SHA256.hash(cmsFacts.signerCertificateDER).hexEncodedString,
            pageHashesVerified: true,
            specialSlotsVerified: true,
            cmsSignatureVerified: cmsFacts.signatureVerified,
            signerIdentityMatched: expectedCertificateDER.map { $0 == cmsFacts.signerCertificateDER },
            certificateChainTrusted: nil,
            provisioningProfileAuthenticated: nil,
            embeddedEntitlementKeys: embeddedEntitlementKeys,
            missingProfileGrantKeys: missingProfileGrantKeys,
            mismatchedProfileGrantKeys: mismatchedProfileGrantKeys,
            unsupportedProfileGrantKeys: unsupportedProfileGrantKeys,
            appleGlobalTrustEstablished: false,
            diagnostic:
                "CodeDirectory page hashes, special slots, bundle identity and detached CMS signature verified using the embedded signer certificate. Certificate-chain trust, profile authorization and Apple-wide trust are separate and not asserted here."
        )
    }

    private static func requiresProvisionedEntitlements(
        path: String,
        archive: any SignatureArchiveAccess
    ) throws -> Bool {
        let components = path.split(separator: "/").map(String.init)
        guard let executable = components.last,
            let bundleIndex = components.indices.reversed().first(where: {
                components[$0].hasSuffix(".app") || components[$0].hasSuffix(".appex")
            }), components.count == bundleIndex + 2
        else { return false }
        let infoPath = components[...bundleIndex].joined(separator: "/") + "/Info.plist"
        let matches = archive.signatureEntries.filter {
            $0.name == infoPath && !$0.isDirectory && !$0.isSymbolicLink
        }
        guard matches.count == 1 else {
            throw VerificationError.unsupportedSignature(
                path: path,
                reason: "The provisioned bundle executable has missing or duplicate Info.plist metadata.")
        }
        let data = try archive.signatureRead(named: infoPath, maximumBytes: 8 * 1_024 * 1_024)
        guard
            let info = try PropertyListSerialization.propertyList(
                from: data, options: [], format: nil) as? [String: Any],
            let declaredExecutable = info["CFBundleExecutable"] as? String
        else {
            throw VerificationError.missingBundleFile(path: infoPath)
        }
        return declaredExecutable == executable
    }

    private static func verifyEntitlementBundleIdentity(
        blob: Data,
        range: Range<Int>,
        imagePath: String,
        expectedIdentifier: String
    ) throws {
        guard range.count >= 8,
            readCSUInt32(blob, at: range.lowerBound) == CodeSignatureBuilder.magicEntitlements
        else { throw VerificationError.malformedSuperblob(path: imagePath) }
        let length = Int(readCSUInt32(blob, at: range.lowerBound + 4))
        guard length >= 8, length <= range.count else {
            throw VerificationError.malformedSuperblob(path: imagePath)
        }
        let data = Data(blob[(range.lowerBound + 8)..<(range.lowerBound + length)])
        guard
            let entitlements = try? PropertyListSerialization.propertyList(
                from: data, options: [], format: nil) as? [String: Any]
        else { throw VerificationError.malformedSuperblob(path: imagePath) }
        guard let applicationIdentifier = entitlements["application-identifier"] as? String else {
            return
        }
        guard
            applicationIdentifier == expectedIdentifier
                || applicationIdentifier.hasSuffix("." + expectedIdentifier)
        else {
            throw VerificationError.codeDirectoryIdentifierMismatch(
                path: imagePath, expected: expectedIdentifier, actual: applicationIdentifier)
        }
    }

    private static func verifyEntitlementIdentity(
        blob: Data,
        range: Range<Int>,
        derRange: Range<Int>?,
        imagePath: String,
        expectedIdentifier: String,
        archive: any SignatureArchiveAccess
    ) throws {
        guard range.count >= 8,
            readCSUInt32(blob, at: range.lowerBound) == CodeSignatureBuilder.magicEntitlements
        else { throw VerificationError.malformedSuperblob(path: imagePath) }
        let length = Int(readCSUInt32(blob, at: range.lowerBound + 4))
        guard length >= 8, length <= range.count else {
            throw VerificationError.malformedSuperblob(path: imagePath)
        }
        let entitlementData = Data(blob[(range.lowerBound + 8)..<(range.lowerBound + length)])
        guard
            let entitlements = try? PropertyListSerialization.propertyList(
                from: entitlementData, options: [], format: nil) as? [String: Any],
            let applicationIdentifier = entitlements["application-identifier"] as? String
        else { throw VerificationError.malformedSuperblob(path: imagePath) }
        if let derRange {
            guard derRange.count >= 8,
                readCSUInt32(blob, at: derRange.lowerBound) == CodeSignatureBuilder.magicEntitlementsDER
            else { throw VerificationError.malformedSuperblob(path: imagePath) }
            let derLength = Int(readCSUInt32(blob, at: derRange.lowerBound + 4))
            guard derLength >= 8, derLength <= derRange.count else {
                throw VerificationError.malformedSuperblob(path: imagePath)
            }
            do {
                let expectedDER = try EntitlementsPolicy.encodeDER(entitlements)
                let actualDER = Data(blob[(derRange.lowerBound + 8)..<(derRange.lowerBound + derLength)])
                guard actualDER == expectedDER else {
                    throw VerificationError.entitlementMismatch(
                        path: imagePath, key: "DER entitlements")
                }
            } catch let error as VerificationError {
                throw error
            } catch {
                throw VerificationError.entitlementMismatch(
                    path: imagePath, key: "DER entitlements")
            }
        }

        let components = imagePath.split(separator: "/").map(String.init)
        guard
            let bundleIndex = components.indices.reversed().first(where: {
                components[$0].hasSuffix(".app") || components[$0].hasSuffix(".appex")
            })
        else { throw VerificationError.missingBundleFile(path: imagePath) }
        let bundlePath = components[...bundleIndex].joined(separator: "/")
        guard
            let profileData = try? archive.signatureRead(
                named: bundlePath + "/embedded.mobileprovision",
                maximumBytes: 16 * 1_024 * 1_024),
            let profile = try? ProvisioningProfile.parse(profileData),
            profile.signatureVerified, profile.isValid(),
            profile.covers(bundleIdentifier: expectedIdentifier),
            let appIDPrefix = profile.applicationIdentifierPrefix,
            let teamIdentifier = profile.teamIdentifierFromEntitlements
        else { throw VerificationError.cmsSignatureInvalid(path: imagePath) }

        let expectedApplicationIdentifier = appIDPrefix + "." + expectedIdentifier
        guard applicationIdentifier == expectedApplicationIdentifier,
            (entitlements["com.apple.application-identifier"] as? String)
                .map({ $0 == expectedApplicationIdentifier }) ?? true,
            (entitlements["team-identifier"] as? String)
                .map({ $0 == teamIdentifier }) ?? true,
            (entitlements["com.apple.developer.team-identifier"] as? String)
                .map({ $0 == teamIdentifier }) ?? true
        else {
            throw VerificationError.codeDirectoryIdentifierMismatch(
                path: imagePath,
                expected: expectedApplicationIdentifier,
                actual: applicationIdentifier)
        }
        do {
            try EntitlementsPolicy.validateFinalGrantSubset(
                entitlements,
                granted: profile.entitlements,
                applicationIdentifierPrefix: appIDPrefix,
                teamIdentifier: teamIdentifier,
                bundleIdentifier: expectedIdentifier)
        } catch let error as EntitlementsPolicy.PolicyError {
            let key: String
            switch error {
            case .entitlementNotGranted(let rejectedKey),
                .signedIdentityMismatch(let rejectedKey):
                key = rejectedKey
            default:
                key = "profile authorization"
            }
            throw VerificationError.entitlementMismatch(path: imagePath, key: key)
        } catch {
            throw VerificationError.entitlementMismatch(
                path: imagePath, key: "profile authorization")
        }
    }

    /// Resolves the identifier used by the signer for this image: code
    /// bundle executables use their bundle ID; support binaries use their
    /// immediate containing bundle ID when present, otherwise their name.
    static func expectedCodeDirectoryIdentifier(
        for imagePath: String,
        archive: any SignatureArchiveAccess
    ) throws -> String {
        let components = imagePath.split(separator: "/").map(String.init)
        guard let filename = components.last else {
            throw VerificationError.missingCodeDirectory(path: imagePath)
        }
        func info(_ path: String) throws -> [String: Any]? {
            let matches = archive.signatureEntries.filter {
                $0.name == path && !$0.isDirectory
            }
            guard !matches.isEmpty else { return nil }
            guard matches.count == 1 else {
                throw VerificationError.unsupportedSignature(
                    path: imagePath, reason: "Duplicate Info.plist archive members make the code identity ambiguous.")
            }
            let data = try archive.signatureRead(named: path, maximumBytes: 8 * 1_024 * 1_024)
            guard
                let plist = try PropertyListSerialization.propertyList(
                    from: data, options: [], format: nil) as? [String: Any]
            else { throw VerificationError.missingCodeDirectory(path: imagePath) }
            return plist
        }

        if components.count > 1 {
            for index in stride(from: components.count - 2, through: 0, by: -1) {
                let name = components[index]
                guard CodeResourcesBuilder.isCodeBundleDirectory(name) else { continue }
                let bundlePath = components[...index].joined(separator: "/")
                guard let bundleInfo = try info(bundlePath + "/Info.plist") else { continue }
                if bundleInfo["CFBundleExecutable"] as? String == filename {
                    guard let identifier = bundleInfo["CFBundleIdentifier"] as? String,
                        BundleIdentifierPolicy.isValid(identifier)
                    else { throw VerificationError.missingCodeDirectory(path: imagePath) }
                    return identifier
                }
            }
            let parentPath = components.dropLast().joined(separator: "/") + "/Info.plist"
            if let parentInfo = try info(parentPath),
                let identifier = parentInfo["CFBundleIdentifier"] as? String
            {
                return identifier
            }
        }
        return filename
    }

    private static func cString(in data: Data, start: Int, end: Int) -> String? {
        guard start >= 0, start < end, end <= data.count,
            let terminator = data[start..<end].firstIndex(of: 0)
        else { return nil }
        return String(data: data[start..<terminator], encoding: .utf8)
    }

    private static func pageHashes(image: Data, codeLimit: Int, pageSize: Int) -> [Data] {
        guard codeLimit > 0, pageSize > 0 else { return [] }
        var hashes: [Data] = []
        var offset = 0
        while offset < codeLimit {
            let end = min(offset + pageSize, codeLimit)
            hashes.append(SHA256.hash(image[offset..<end]))
            offset = end
        }
        return hashes
    }

    private static func requirementDescription(_ blob: Data) -> String? {
        guard blob.count >= 12,
            readCSUInt32(blob, at: 0) == CodeSignatureBuilder.magicRequirements,
            Int(readCSUInt32(blob, at: 4)) == blob.count
        else { return nil }
        let count = Int(readCSUInt32(blob, at: 8))
        guard count > 0, count <= 64, 12 + count * 8 <= blob.count else { return nil }
        var summaries: [String] = []
        for index in 0..<count {
            let row = 12 + index * 8
            let kind = readCSUInt32(blob, at: row)
            let offset = Int(readCSUInt32(blob, at: row + 4))
            guard offset >= 12 + count * 8, offset <= blob.count - 12,
                readCSUInt32(blob, at: offset) == CodeSignatureBuilder.magicRequirement
            else { return nil }
            let length = Int(readCSUInt32(blob, at: offset + 4))
            guard length >= 12, length <= blob.count - offset else { return nil }
            let expression = offset + 8
            if readCSUInt32(blob, at: expression) == 2 {
                guard length >= 16 else { return nil }
                let stringLength = Int(readCSUInt32(blob, at: expression + 4))
                guard stringLength <= offset + length - expression - 8 else { return nil }
                let label = kind == 1 ? "designated" : "type \(kind)"
                guard stringLength <= 512,
                    let requiredIdentifier = String(
                        data: blob[(expression + 8)..<(expression + 8 + stringLength)],
                        encoding: .utf8)
                else {
                    summaries.append("\(label) identifier requirement (operand omitted: too large or invalid UTF-8)")
                    continue
                }
                let safeIdentifier = requiredIdentifier.unicodeScalars
                    .filter { !CharacterSet.controlCharacters.contains($0) }
                    .map { String($0) }.joined()
                summaries.append("\(label) requirement: identifier \"\(safeIdentifier)\"")
            } else {
                summaries.append("requirement type \(kind) (expression not decoded)")
            }
        }
        return summaries.joined(separator: "; ")
    }

    private struct CMSVerificationFacts {
        let signerCertificateDER: Data
        let digestAlgorithm: String
        let signatureAlgorithm: String
        let signatureVerified: Bool
        let primaryCodeDirectoryBindingVerified: Bool
        let hashAgilityV1Verified: Bool?
        let hashAgilityV2Verified: Bool?
        let hashAgilityDirectoryBindings: [Int: Bool]
    }

    struct CodeDirectoryHashInput {
        let slot: Int
        let bytes: Data
        let hashType: UInt8
    }

    /// Verifies the detached CMS generated for one CodeDirectory. Trust is
    /// anchored in the already-authenticated provisioning profile and the
    /// selected identity; this check proves the CMS signature and signer
    /// certificate binding, not Apple's global certificate trust policy.
    static func verifyDetachedCodeSignatureCMS(
        _ cms: Data,
        codeDirectory: Data,
        expectedCertificateDER: Data,
        path: String
    ) throws {
        let codeDirectoryHashType = codeDirectory.count > 37 ? codeDirectory[37] : 0
        let facts = try verifyDetachedCodeSignatureCMSFacts(
            cms,
            codeDirectory: codeDirectory,
            codeDirectories: [
                CodeDirectoryHashInput(
                    slot: CodeSignatureBuilder.slotCodeDirectory,
                    bytes: codeDirectory,
                    hashType: codeDirectoryHashType)
            ],
            expectedCertificateDER: expectedCertificateDER,
            path: path)
        guard facts.primaryCodeDirectoryBindingVerified else {
            throw VerificationError.cmsSignatureInvalid(path: path)
        }
    }

    private static func verifyDetachedCodeSignatureCMSFacts(
        _ cms: Data,
        codeDirectory: Data,
        codeDirectories: [CodeDirectoryHashInput],
        expectedCertificateDER: Data?,
        path: String
    ) throws -> CMSVerificationFacts {
        #if canImport(Security)
            do {
                var top = DERReader(data: cms)
                guard let contentInfo = try top.next(), contentInfo.isSequence else {
                    throw VerificationError.cmsSignatureInvalid(path: path)
                }
                guard case nil = try top.next() else {
                    throw VerificationError.cmsSignatureInvalid(path: path)
                }
                var ci = DERReader(data: cms).nested(contentInfo)
                let ciFields = try ci.all()
                guard ciFields.count == 2, ciFields[0].isOID,
                    DERReader.oidString(ciFields[0], in: cms) == CMSObjectIdentifier.signedData,
                    ciFields[1].tag == 0xA0
                else { throw VerificationError.cmsSignatureInvalid(path: path) }

                var explicit = DERReader(data: cms).nested(ciFields[1])
                guard let signedData = try explicit.next(), signedData.isSequence else {
                    throw VerificationError.cmsSignatureInvalid(path: path)
                }
                guard case nil = try explicit.next() else {
                    throw VerificationError.cmsSignatureInvalid(path: path)
                }
                var signedReader = DERReader(data: cms).nested(signedData)
                let signedFields = try signedReader.all()
                guard signedFields.count == 5,
                    signedFields[0].isInteger,
                    signedFields[1].isSet,
                    signedFields[2].isSequence,
                    signedFields[3].tag == 0xA0,
                    signedFields[4].isSet
                else { throw VerificationError.cmsSignatureInvalid(path: path) }

                var digestSet = DERReader(data: cms).nested(signedFields[1])
                let digestAlgorithms = try digestSet.all()
                guard digestAlgorithms.count == 1 else {
                    throw VerificationError.cmsSignatureInvalid(path: path)
                }
                guard
                    try algorithmOID(digestAlgorithms[0], in: cms)
                        == "2.16.840.1.101.3.4.2.1"
                else {
                    throw VerificationError.unsupportedSignature(
                        path: path, reason: "Only SHA-256 CMS digests are currently verified.")
                }

                // Code-signature CMS is detached: contentInfo names id-data
                // but does not carry an alternate payload.
                var encap = DERReader(data: cms).nested(signedFields[2])
                let encapFields = try encap.all()
                guard encapFields.count == 1, encapFields[0].isOID,
                    DERReader.oidString(encapFields[0], in: cms) == CMSObjectIdentifier.data
                else { throw VerificationError.cmsSignatureInvalid(path: path) }

                let certificateBag = Data(signedFields[3].content(in: cms))
                var certificatesReader = DERReader(data: certificateBag)
                let certificates = try certificatesReader.all().filter(\.isSequence).map {
                    element -> Data in
                    let start = element.contentRange.lowerBound - element.headerLength
                    return Data(certificateBag[start..<element.end])
                }
                guard !certificates.isEmpty else {
                    throw VerificationError.cmsSignatureInvalid(path: path)
                }

                var signerSet = DERReader(data: cms).nested(signedFields[4])
                let signerInfos = try signerSet.all()
                guard signerInfos.count == 1, signerInfos[0].isSequence else {
                    throw VerificationError.cmsSignatureInvalid(path: path)
                }
                var signerReader = DERReader(data: cms).nested(signerInfos[0])
                let signerFields = try signerReader.all()
                guard signerFields.count == 6,
                    signerFields[0].isInteger,
                    signerFields[1].isSequence,
                    signerFields[2].isSequence,
                    signerFields[3].tag == 0xA0,
                    signerFields[4].isSequence,
                    signerFields[5].isOctetString
                else { throw VerificationError.cmsSignatureInvalid(path: path) }
                guard
                    try algorithmOID(signerFields[2], in: cms)
                        == "2.16.840.1.101.3.4.2.1"
                else {
                    throw VerificationError.unsupportedSignature(
                        path: path, reason: "Only SHA-256 SignerInfo digests are currently verified.")
                }

                // Bind SignerInfo's issuer and serial to the exact selected
                // certificate rather than trusting the certificate bag order.
                var issuerAndSerial = DERReader(data: cms).nested(signerFields[1])
                let issuerFields = try issuerAndSerial.all()
                guard issuerFields.count == 2, issuerFields[0].isSequence,
                    issuerFields[1].isInteger
                else { throw VerificationError.cmsSignerMismatch(path: path) }
                let issuerStart =
                    issuerFields[0].contentRange.lowerBound
                    - issuerFields[0].headerLength
                let issuerDER = Data(cms[issuerStart..<issuerFields[0].end])
                let serial = Self.normalizedInteger(issuerFields[1].content(in: cms))
                guard
                    let signerCertificateDER = certificates.first(where: { der in
                        guard let candidate = try? X509Certificate(der: der) else { return false }
                        return candidate.issuerNameDER == issuerDER && candidate.serial == serial
                    })
                else { throw VerificationError.cmsSignerMismatch(path: path) }
                if let expectedCertificateDER, signerCertificateDER != expectedCertificateDER {
                    throw VerificationError.cmsSignerMismatch(path: path)
                }
                let selectedCertificate = try X509Certificate(der: signerCertificateDER)

                let signatureOID = try algorithmOID(signerFields[4], in: cms)
                let signature: SecKeyAlgorithm
                switch signatureOID {
                case "1.2.840.113549.1.1.1":
                    signature = .rsaSignatureMessagePKCS1v15SHA256
                case "1.2.840.10045.4.3.2":
                    signature = .ecdsaSignatureMessageX962SHA256
                default:
                    throw VerificationError.unsupportedSignature(
                        path: path, reason: "The CMS signature algorithm \(signatureOID) is not supported for verification.")
                }

                let attributeContent = Data(signerFields[3].content(in: cms))
                var attributesReader = DERReader(data: attributeContent)
                let attributes = try attributesReader.all()
                var messageDigest: Data?
                var contentType = false
                var hashAgilityV1Data: Data?
                var hashAgilityV1Seen = false
                var hashAgilityV2Values: [Data]?
                var hashAgilityV2Seen = false
                var hashAgilityV2Malformed = false
                for attribute in attributes {
                    guard attribute.isSequence else {
                        throw VerificationError.cmsSignatureInvalid(path: path)
                    }
                    var attributeReader = DERReader(data: attributeContent).nested(attribute)
                    guard let oid = try attributeReader.next(), oid.isOID,
                        let values = try attributeReader.next(), values.isSet
                    else { throw VerificationError.cmsSignatureInvalid(path: path) }
                    guard case nil = try attributeReader.next() else {
                        throw VerificationError.cmsSignatureInvalid(path: path)
                    }
                    var valuesReader = DERReader(data: attributeContent).nested(values)
                    let valuesList = try valuesReader.all()
                    switch DERReader.oidString(oid, in: attributeContent) {
                    case "1.2.840.113549.1.9.4":
                        guard valuesList.count == 1, valuesList[0].isOctetString,
                            messageDigest == nil
                        else { throw VerificationError.cmsSignatureInvalid(path: path) }
                        messageDigest = valuesList[0].content(in: attributeContent)
                    case "1.2.840.113549.1.9.3":
                        guard valuesList.count == 1, valuesList[0].isOID,
                            DERReader.oidString(valuesList[0], in: attributeContent)
                                == CMSObjectIdentifier.data,
                            !contentType
                        else { throw VerificationError.cmsSignatureInvalid(path: path) }
                        contentType = true
                    case "1.2.840.113635.100.9.1":
                        guard !hashAgilityV1Seen, valuesList.count == 1,
                            valuesList[0].isOctetString
                        else { throw VerificationError.cmsSignatureInvalid(path: path) }
                        hashAgilityV1Seen = true
                        hashAgilityV1Data = valuesList[0].content(in: attributeContent)
                    case "1.2.840.113635.100.9.2":
                        guard !hashAgilityV2Seen else {
                            throw VerificationError.cmsSignatureInvalid(path: path)
                        }
                        hashAgilityV2Seen = true
                        hashAgilityV2Malformed = valuesList.isEmpty || valuesList.contains { !$0.isSequence }
                        hashAgilityV2Values = valuesList.filter(\.isSequence).map { value in
                            let start = value.contentRange.lowerBound - value.headerLength
                            return Data(attributeContent[start..<value.end])
                        }
                    default:
                        continue
                    }
                }
                let messageDigestMatchesCodeDirectory =
                    contentType
                    && messageDigest == SHA256.hash(codeDirectory)

                let signedAttributes = DERBuilder.wrapped(tag: 0x31, content: attributeContent)
                guard
                    let certificate = SecCertificateCreateWithData(
                        nil, signerCertificateDER as CFData),
                    let publicKey = SecCertificateCopyKey(certificate),
                    SecKeyIsAlgorithmSupported(publicKey, .verify, signature)
                else { throw VerificationError.cmsSignerMismatch(path: path) }
                var verificationError: Unmanaged<CFError>?
                guard
                    SecKeyVerifySignature(
                        publicKey, signature,
                        signedAttributes as CFData,
                        signerFields[5].content(in: cms) as CFData,
                        &verificationError)
                else { throw VerificationError.cmsSignatureInvalid(path: path) }

                let hashAgilityV1Verified =
                    hashAgilityV1Seen
                    ? verifyHashAgilityV1(hashAgilityV1Data, directories: codeDirectories)
                    : nil
                let hashAgilityV2Verified =
                    hashAgilityV2Seen
                    ? verifyHashAgilityV2(
                        hashAgilityV2Values,
                        malformed: hashAgilityV2Malformed,
                        directories: codeDirectories)
                    : nil
                let directoryBindings = Self.hashAgilityDirectoryBindings(
                    codeDirectories,
                    primaryBindingVerified: messageDigestMatchesCodeDirectory,
                    v1Present: hashAgilityV1Seen,
                    v1Verified: hashAgilityV1Verified,
                    v2Present: hashAgilityV2Seen,
                    v2Verified: hashAgilityV2Verified)
                let digestName = "SHA-256"
                let signatureName: String
                switch signatureOID {
                case "1.2.840.113549.1.1.1": signatureName = "RSA-PKCS1v1.5 with SHA-256"
                case "1.2.840.10045.4.3.2": signatureName = "ECDSA with SHA-256"
                default: signatureName = "Unknown"
                }
                return CMSVerificationFacts(
                    signerCertificateDER: signerCertificateDER,
                    digestAlgorithm: digestName,
                    signatureAlgorithm: signatureName,
                    signatureVerified: true,
                    primaryCodeDirectoryBindingVerified: messageDigestMatchesCodeDirectory,
                    hashAgilityV1Verified: hashAgilityV1Verified,
                    hashAgilityV2Verified: hashAgilityV2Verified,
                    hashAgilityDirectoryBindings: directoryBindings)
            } catch let error as VerificationError {
                throw error
            } catch {
                throw VerificationError.cmsSignatureInvalid(path: path)
            }
        #else
            _ = cms
            _ = codeDirectory
            _ = expectedCertificateDER
            throw VerificationError.unsupportedSignature(
                path: path, reason: "CMS cryptographic verification requires the Apple Security framework.")
        #endif
    }

    private struct CodeDirectoryDigest {
        let oid: String
        let full: Data
        let cdHash: Data
    }

    private static func codeDirectoryDigest(
        _ hashType: UInt8,
        bytes: Data
    ) -> CodeDirectoryDigest? {
        let oid: String
        let full: Data
        switch hashType {
        case 1:
            oid = "1.3.14.3.2.26"  // SHA-1
            full = Data(CryptoKit.Insecure.SHA1.hash(data: bytes))
        case 2, 3:
            oid = "2.16.840.1.101.3.4.2.1"  // SHA-256 (type 3 truncates page hashes)
            full = Data(CryptoKit.SHA256.hash(data: bytes))
        case 4:
            oid = "2.16.840.1.101.3.4.2.2"  // SHA-384
            full = Data(CryptoKit.SHA384.hash(data: bytes))
        default:
            return nil
        }
        return CodeDirectoryDigest(oid: oid, full: full, cdHash: Data(full.prefix(20)))
    }

    /// Resolves per-directory binding without conflating a missing or
    /// unsupported agility attribute with a failed binding. A valid v1 or v2
    /// attribute can authenticate an alternate directory; a contradictory
    /// present attribute is reported as failure.
    static func hashAgilityDirectoryBindings(
        _ directories: [CodeDirectoryHashInput],
        primaryBindingVerified: Bool,
        v1Present: Bool,
        v1Verified: Bool?,
        v2Present: Bool,
        v2Verified: Bool?
    ) -> [Int: Bool] {
        var states: [Int: Bool] = [:]
        for directory in directories {
            if directory.slot == CodeSignatureBuilder.slotCodeDirectory {
                states[directory.slot] = primaryBindingVerified
                continue
            }
            guard codeDirectoryDigest(directory.hashType, bytes: directory.bytes) != nil else {
                continue
            }
            let presentResults = [
                v1Present ? v1Verified : nil,
                v2Present ? v2Verified : nil,
            ].compactMap { $0 }
            if presentResults.contains(false) {
                states[directory.slot] = false
            } else if presentResults.contains(true) {
                states[directory.slot] = true
            }
        }
        return states
    }

    /// Apple hash-agility v1 is a signed plist containing the exact, sorted
    /// array of truncated CodeDirectory cdhash values.
    static func verifyHashAgilityV1(
        _ data: Data?,
        directories: [CodeDirectoryHashInput]
    ) -> Bool? {
        guard let data else { return false }
        guard
            let plist = try? PropertyListSerialization.propertyList(
                from: data, options: [], format: nil) as? [String: Any],
            let supplied = plist["cdhashes"] as? [Data]
        else { return false }
        guard supplied.count == directories.count else { return false }
        let ordered = directories.sorted { $0.hashType < $1.hashType }
        guard Set(ordered.map(\.hashType)).count == ordered.count else { return false }
        let expected = ordered.compactMap {
            codeDirectoryDigest($0.hashType, bytes: $0.bytes)?.cdHash
        }
        guard expected.count == ordered.count else { return nil }
        return supplied == expected
    }

    /// Apple hash-agility v2 is a SET of AgileHash sequences. It carries
    /// full CodeDirectory digests keyed by the digest-algorithm OID.
    static func verifyHashAgilityV2(
        _ encodedValues: [Data]?,
        malformed: Bool,
        directories: [CodeDirectoryHashInput]
    ) -> Bool? {
        guard !malformed, let encodedValues, !encodedValues.isEmpty else { return false }
        var supplied: [String: Data] = [:]
        for encoded in encodedValues {
            do {
                var outer = DERReader(data: encoded)
                guard let sequence = try outer.next(), sequence.isSequence,
                    case nil = try outer.next()
                else { return false }
                var fieldsReader = DERReader(data: encoded).nested(sequence)
                let fields = try fieldsReader.all()
                guard fields.count == 2, fields[0].isOID, fields[1].isOctetString else {
                    return false
                }
                let oid = DERReader.oidString(fields[0], in: encoded)
                guard supplied[oid] == nil else { return false }
                supplied[oid] = fields[1].content(in: encoded)
            } catch {
                return false
            }
        }
        guard
            directories.allSatisfy({
                codeDirectoryDigest($0.hashType, bytes: $0.bytes) != nil
            })
        else { return nil }
        guard supplied.count == directories.count else { return false }
        let ordered = directories.sorted { $0.hashType < $1.hashType }
        guard Set(ordered.map(\.hashType)).count == ordered.count else { return false }
        var foundPrimary = false
        for directory in ordered {
            guard let digest = codeDirectoryDigest(directory.hashType, bytes: directory.bytes) else {
                continue  // Apple ignores algorithms unknown to this implementation.
            }
            guard supplied[digest.oid] == digest.full else { return false }
            if directory.slot == CodeSignatureBuilder.slotCodeDirectory {
                foundPrimary = true
            }
        }
        return foundPrimary
    }

    private static func algorithmOID(_ element: DERElement, in data: Data) throws -> String {
        guard element.isSequence else { throw VerificationError.cmsSignatureInvalid(path: "CMS") }
        var reader = DERReader(data: data).nested(element)
        guard let oid = try reader.next(), oid.isOID else {
            throw VerificationError.cmsSignatureInvalid(path: "CMS")
        }
        if let parameters = try reader.next() {
            guard parameters.tag == 0x05, parameters.content(in: data).isEmpty else {
                throw VerificationError.cmsSignatureInvalid(path: "CMS")
            }
            guard case nil = try reader.next() else {
                throw VerificationError.cmsSignatureInvalid(path: "CMS")
            }
        }
        return DERReader.oidString(oid, in: data)
    }

    private static func normalizedInteger(_ bytes: Data) -> Data {
        var result = bytes
        while result.count > 1, result.first == 0 { result.removeFirst() }
        return result
    }

    private static func readCSUInt32(_ blob: BlobSlice, at offset: Int) -> UInt32 {
        let base = blob.startIndex + offset
        return UInt32(blob[base]) << 24
            | UInt32(blob[base + 1]) << 16
            | UInt32(blob[base + 2]) << 8
            | UInt32(blob[base + 3])
    }

    private static func readLittleEndianUInt32(_ data: Data, at offset: Int) -> UInt32 {
        let base = data.startIndex + offset
        return UInt32(data[base])
            | UInt32(data[base + 1]) << 8
            | UInt32(data[base + 2]) << 16
            | UInt32(data[base + 3]) << 24
    }
}

private typealias BlobSlice = Data.SubSequence
