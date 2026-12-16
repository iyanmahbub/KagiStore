// Copyright (c) KagiStore. All rights reserved.

import CryptoKit
import Foundation
import Signing

/// A deterministic zsign test double that leaves bundles in a state accepted by the real
/// postcondition and CodeDirectory verifiers. It is deliberately test-only; production signing
/// remains delegated to the configured ZsignExecuting implementation.
enum SigningTestCodeSigner {
    private static let signatureOffset = 96

    static func signBundle(
        at bundleURL: URL,
        provisionData: Data,
        entitlementsData: Data,
        customIdentifier: String,
        customDisplayName: String
    ) throws {
        let infoURL = bundleURL.appendingPathComponent("Info.plist")
        guard var info = try PropertyListSerialization.propertyList(
            from: Data(contentsOf: infoURL),
            options: [.mutableContainersAndLeaves],
            format: nil
        ) as? [String: Any] else {
            throw CocoaError(.propertyListReadCorrupt)
        }
        info["CFBundleIdentifier"] = customIdentifier
        if !customDisplayName.isEmpty { info["CFBundleDisplayName"] = customDisplayName }
        let updatedInfo = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try updatedInfo.write(to: infoURL, options: .atomic)
        try provisionData.write(to: bundleURL.appendingPathComponent("embedded.mobileprovision"), options: .atomic)

        guard let executableName = info["CFBundleExecutable"] as? String,
              !executableName.isEmpty,
              !executableName.contains("/"),
              !executableName.contains("\\") else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        let executableURL = bundleURL.appendingPathComponent(executableName)
        let resourceDirectory = bundleURL.appendingPathComponent("_CodeSignature", isDirectory: true)
        try FileManager.default.createDirectory(at: resourceDirectory, withIntermediateDirectories: true)
        let codeResourcesURL = resourceDirectory.appendingPathComponent("CodeResources")
        let files2 = try resourceEntries(in: bundleURL, excluding: [
            "Info.plist", "PkgInfo", executableName, "_CodeSignature/CodeResources"
        ])
        let codeResources = try PropertyListSerialization.data(
            fromPropertyList: [
                "files": [String: Any](),
                "files2": files2,
                "rules": [String: Any](),
                "rules2": [String: Any]()
            ],
            format: .xml,
            options: 0
        )
        try codeResources.write(to: codeResourcesURL, options: .atomic)

        let entitlementDictionary = try PropertyListSerialization.propertyList(
            from: entitlementsData,
            options: [],
            format: nil
        ) as? [String: Any] ?? [:]
        let encodedEntitlements = try DEREntitlementEncoder.encodePair(entitlementDictionary)
        let xmlBlob = makeBlob(magic: 0xfade7171, payload: encodedEntitlements.xml)
        let derBlob = makeBlob(magic: 0xfade7172, payload: encodedEntitlements.der)
        var executable = try Data(contentsOf: executableURL)
        let (commandOffset, capacity) = try signatureSlot(in: executable)
        let specialSlots = [
            1: updatedInfo,
            3: codeResources,
            5: xmlBlob,
            7: derBlob
        ]
        let provisionalCodeDirectory = makeCodeDirectory(
            executablePrefix: executable.prefix(signatureOffset),
            identifier: customIdentifier,
            specialSlots: specialSlots
        )
        let provisionalSignature = makeSuperBlob(
            codeDirectory: provisionalCodeDirectory,
            xmlEntitlements: xmlBlob,
            derEntitlements: derBlob
        )
        guard provisionalSignature.count <= capacity else { throw CocoaError(.fileWriteOutOfSpace) }
        // LC_CODE_SIGNATURE.datasize is within the hashed prefix, so write its final value
        // before producing the CodeDirectory page hash.
        writeLittleEndian(UInt32(provisionalSignature.count), to: &executable, at: commandOffset + 12)
        let codeDirectory = makeCodeDirectory(
            executablePrefix: executable.prefix(signatureOffset),
            identifier: customIdentifier,
            specialSlots: specialSlots
        )
        let signature = makeSuperBlob(codeDirectory: codeDirectory, xmlEntitlements: xmlBlob, derEntitlements: derBlob)
        guard signature.count == provisionalSignature.count else { throw CocoaError(.fileReadCorruptFile) }
        executable.replaceSubrange(
            signatureOffset..<(signatureOffset + capacity),
            with: signature + Data(repeating: 0, count: capacity - signature.count)
        )
        writeLittleEndian(UInt32(signature.count), to: &executable, at: commandOffset + 12)
        try executable.write(to: executableURL, options: .atomic)
    }

    private static func resourceEntries(in bundleURL: URL, excluding excluded: Set<String>) throws -> [String: Any] {
        var entries: [String: Any] = [:]
        guard let enumerator = FileManager.default.enumerator(
            at: bundleURL,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey],
            options: []
        ) else { return entries }
        while let url = enumerator.nextObject() as? URL {
            let relative = String(url.path.dropFirst(bundleURL.path.count + 1))
            let components = relative.split(separator: "/")
            if components.contains(where: { ["app", "appex", "framework", "xpc"].contains(URL(fileURLWithPath: String($0)).pathExtension.lowercased()) }) {
                enumerator.skipDescendants()
                continue
            }
            if excluded.contains(relative) || relative.hasPrefix("_CodeSignature/") { continue }
            let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
            guard values.isSymbolicLink != true, values.isRegularFile == true else { continue }
            let data = try Data(contentsOf: url, options: [.mappedIfSafe])
            entries[relative] = [
                "hash": "data:\(Data(Insecure.SHA1.hash(data: data)).base64EncodedString())",
                "hash2": "data:\(Data(SHA256.hash(data: data)).base64EncodedString())"
            ]
        }
        return entries
    }

    private static func signatureSlot(in data: Data) throws -> (commandOffset: Int, capacity: Int) {
        guard data.count >= signatureOffset,
              data.prefix(4).elementsEqual([0xcf, 0xfa, 0xed, 0xfe]) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let commandCount = Int(readLittleEndian(data, at: 16))
        var offset = 32
        for _ in 0..<commandCount {
            let command = readLittleEndian(data, at: offset)
            let size = Int(readLittleEndian(data, at: offset + 4))
            guard size >= 8, offset + size <= data.count else { throw CocoaError(.fileReadCorruptFile) }
            if command == 0x1d, size >= 16 {
                let dataOffset = Int(readLittleEndian(data, at: offset + 8))
                let capacity = Int(readLittleEndian(data, at: offset + 12))
                guard dataOffset == signatureOffset,
                      capacity > 0,
                      dataOffset + capacity <= data.count else { throw CocoaError(.fileReadCorruptFile) }
                return (offset, capacity)
            }
            offset += size
        }
        throw CocoaError(.fileReadCorruptFile)
    }

    private static func makeCodeDirectory(
        executablePrefix: Data.SubSequence,
        identifier: String,
        specialSlots: [Int: Data]
    ) -> Data {
        let specialCount = specialSlots.keys.max() ?? 0
        let codeLimit = executablePrefix.count
        let codeSlots = (codeLimit + 4_095) / 4_096
        var identifierBytes = Data(identifier.utf8)
        identifierBytes.append(0)
        let headerSize = 44
        let hashOffset = headerSize + identifierBytes.count + specialCount * 32
        let length = hashOffset + codeSlots * 32
        var result = Data()
        appendBigEndian(0xfade0c02, to: &result)
        appendBigEndian(UInt32(length), to: &result)
        appendBigEndian(0x20000, to: &result)
        appendBigEndian(0, to: &result)
        appendBigEndian(UInt32(hashOffset), to: &result)
        appendBigEndian(UInt32(headerSize), to: &result)
        appendBigEndian(UInt32(specialCount), to: &result)
        appendBigEndian(UInt32(codeSlots), to: &result)
        appendBigEndian(UInt32(codeLimit), to: &result)
        result.append(contentsOf: [32, 2, 0, 12])
        appendBigEndian(0, to: &result)
        result.append(identifierBytes)
        var hashes = [Data](repeating: Data(repeating: 0, count: 32), count: specialCount)
        for (slot, contents) in specialSlots {
            hashes[specialCount - slot] = Data(SHA256.hash(data: contents))
        }
        for hash in hashes { result.append(hash) }
        if codeSlots > 0 {
            result.append(Data(SHA256.hash(data: Data(executablePrefix))))
        }
        return result
    }

    private static func makeSuperBlob(codeDirectory: Data, xmlEntitlements: Data, derEntitlements: Data) -> Data {
        let entries: [(UInt32, Data)] = [(0, codeDirectory), (5, xmlEntitlements), (7, derEntitlements)]
        let headerSize = 12 + entries.count * 8
        let totalLength = headerSize + entries.reduce(0) { $0 + $1.1.count }
        var result = Data()
        appendBigEndian(0xfade0cc0, to: &result)
        appendBigEndian(UInt32(totalLength), to: &result)
        appendBigEndian(UInt32(entries.count), to: &result)
        var offset = headerSize
        for (slot, blob) in entries {
            appendBigEndian(slot, to: &result)
            appendBigEndian(UInt32(offset), to: &result)
            offset += blob.count
        }
        for (_, blob) in entries { result.append(blob) }
        return result
    }

    private static func makeBlob(magic: UInt32, payload: Data) -> Data {
        var result = Data()
        appendBigEndian(magic, to: &result)
        appendBigEndian(UInt32(payload.count + 8), to: &result)
        result.append(payload)
        return result
    }

    private static func readLittleEndian(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset]) | UInt32(data[offset + 1]) << 8
            | UInt32(data[offset + 2]) << 16 | UInt32(data[offset + 3]) << 24
    }

    private static func writeLittleEndian(_ value: UInt32, to data: inout Data, at offset: Int) {
        for index in 0..<4 { data[offset + index] = UInt8(truncatingIfNeeded: value >> (index * 8)) }
    }

    private static func appendBigEndian(_ value: UInt32, to data: inout Data) {
        data.append(contentsOf: [
            UInt8(truncatingIfNeeded: value >> 24),
            UInt8(truncatingIfNeeded: value >> 16),
            UInt8(truncatingIfNeeded: value >> 8),
            UInt8(truncatingIfNeeded: value)
        ])
    }
}
