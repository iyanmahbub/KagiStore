//
//  PKCS12ArchiveFormat.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// What encryption a `.p12` (or `.bscert`) actually carries, read from its own
/// DER rather than from its extension.
///
/// Apple's tooling still hands out AES-256 archives, older exporters (and most
/// Android-era toolkits) hand out 3DES, and a store that imports one but not the
/// other silently fails on half of the certificates people bring. Reading the
/// algorithm OIDs answers "which one is this" before the password is even
/// tried, which is what makes a useful error possible: a 3DES archive and a
/// mistyped password fail the same way inside Security, and they are not the
/// same problem.
///
/// The reader here is a plain DER walker over object identifiers: it does not
/// decrypt, verify or repair anything, and it never claims an archive is valid.
public enum PKCS12ArchiveFormat {
    /// The scheme an archive's encrypted bags use.
    public enum Scheme: String, Sendable, Equatable, CaseIterable {
        /// PBES2 with PBKDF2 and AES-256-CBC, SHA-256 integrity.
        case pbes2AES256
        /// PBES2 with PBKDF2 and AES-128-CBC.
        case pbes2AES128
        /// PBES2 with some other encryption algorithm.
        case pbes2Other
        /// The pre-PBES2 `pbeWithSHA1And3-KeyTripleDES-CBC` scheme.
        case legacyTripleDES
        /// The pre-PBES2 40-bit RC2 scheme still emitted by some exporters.
        case legacyRC2
        /// A PKCS#12 whose encryption algorithm was not recognised.
        case unknown

        /// Whether this scheme needs the in-module fallback reader rather than
        /// the platform's PKCS#12 importer.
        public var requiresFallbackReader: Bool {
            switch self {
            case .pbes2AES256, .pbes2AES128, .pbes2Other: return true
            case .legacyTripleDES, .legacyRC2, .unknown: return false
            }
        }

        public var displayName: String {
            switch self {
            case .pbes2AES256: return "PBES2 / AES-256-CBC"
            case .pbes2AES128: return "PBES2 / AES-128-CBC"
            case .pbes2Other: return "PBES2"
            case .legacyTripleDES: return "3DES (legacy PBE)"
            case .legacyRC2: return "RC2-40 (legacy PBE)"
            case .unknown: return "Unrecognised PKCS#12 encryption"
            }
        }
    }

    /// What the file claims to be, checked against its bytes.
    public enum Container: String, Sendable, Equatable, CaseIterable {
        /// `application/x-pkcs12`, the ordinary archive.
        case pkcs12
        /// The `.bscert` export some stores emit. Accepted only when its payload
        /// is still a PKCS#12 `SEQUENCE`: the extension is a naming convention,
        /// not a wrapper format this code can invent a parser for.
        case bscertAlias

        public var isAlias: Bool { self == .bscertAlias }
    }

    /// The result of reading an archive's algorithms.
    public struct Inspection: Sendable, Equatable {
        public let container: Container
        public let scheme: Scheme
        /// True when the bytes parse as a DER SEQUENCE at all.
        public let hasDERSequence: Bool
        /// Object identifier dotted strings found, sorted, for diagnostics.
        public let objectIdentifiers: [String]

        public var isReadable: Bool {
            hasDERSequence && scheme != .unknown
        }

        public var summary: String {
            container.isAlias
                ? "\(container.rawValue) containing \(scheme.displayName)"
                : scheme.displayName
        }
    }

    /// Why an archive could not be read as an archive.
    public enum ReadError: Error, LocalizedError, Equatable {
        case empty
        case tooLarge(Int)
        case notASequence
        case aliasWithoutPKCS12

        public var errorDescription: String? {
            switch self {
            case .empty:
                return "The certificate archive is empty."
            case .tooLarge(let limit):
                return "The certificate archive exceeds the \(limit)-byte import limit."
            case .notASequence:
                return "The file is not a DER SEQUENCE, so it is not a PKCS#12 archive."
            case .aliasWithoutPKCS12:
                return
                    "This .bscert file does not contain a PKCS#12 archive, so it was not imported."
            }
        }
    }

    /// The largest archive this reader will walk.
    public static let maximumSize = 4 * 1024 * 1024

    /// Reads the encryption scheme and container from an archive's bytes.
    ///
    /// - Parameter fileNameExtension: the extension the user's file carried,
    ///   used only to recognise the `.bscert` alias. The bytes decide the
    ///   scheme, and the bytes decide whether the alias is honoured.
    public static func inspect(
        _ data: Data, fileNameExtension: String? = nil
    ) throws -> Inspection {
        guard !data.isEmpty else { throw ReadError.empty }
        guard data.count <= maximumSize else { throw ReadError.tooLarge(maximumSize) }
        let bytes = [UInt8](data)
        guard bytes.first == 0x30 else {
            throw (fileNameExtension?.lowercased() == "bscert")
                ? ReadError.aliasWithoutPKCS12 : ReadError.notASequence
        }
        let identifiers = objectIdentifiers(in: bytes)
        let scheme = classify(identifiers)
        let container: Container =
            fileNameExtension?.lowercased() == "bscert" ? .bscertAlias : .pkcs12
        return Inspection(
            container: container,
            scheme: scheme,
            hasDERSequence: true,
            objectIdentifiers: identifiers.sorted())
    }

    /// Classifies the OID set. PBES2 is checked before the legacy schemes: a
    /// PBES2 archive legitimately contains neither 3DES nor RC2, and a legacy
    /// archive contains no PBES2 identifier, so the two cannot be confused.
    public static func classify(_ objectIdentifiers: [String]) -> Scheme {
        let set = Set(objectIdentifiers)
        if set.contains(OID.pbes2) {
            if set.contains(OID.aes256CBC) { return .pbes2AES256 }
            if set.contains(OID.aes128CBC) { return .pbes2AES128 }
            return .pbes2Other
        }
        if set.contains(OID.pbeSHA1TripleDES) { return .legacyTripleDES }
        if set.contains(OID.pbeSHA1RC2) { return .legacyRC2 }
        return .unknown
    }

    /// The scheme a new export should use. AES-256 unless the caller must match
    /// an older importer, and never a legacy scheme by default.
    public static let defaultExportScheme: Scheme = .pbes2AES256

    /// Whether an export in this scheme can be produced by this build.
    public static func canExport(_ scheme: Scheme) -> Bool {
        switch scheme {
        case .pbes2AES256: return true
        // The re-protection path only writes PBES2/AES-256; claiming other
        // exports would mean writing a PKCS#12 encoder that has never run.
        case .pbes2AES128, .pbes2Other, .legacyTripleDES, .legacyRC2, .unknown: return false
        }
    }

    /// The export scheme to use for a requested one, or the refusal to show.
    public enum ExportDecision: Sendable, Equatable {
        case export(Scheme)
        case refuse(Scheme, reason: String)

        public var scheme: Scheme? {
            if case .export(let scheme) = self { return scheme }
            return nil
        }
    }

    public static func exportDecision(
        requested: Scheme = PKCS12ArchiveFormat.defaultExportScheme
    ) -> ExportDecision {
        guard canExport(requested) else {
            return .refuse(
                requested,
                reason:
                    "This build can only write \(Scheme.pbes2AES256.displayName) archives; "
                    + "importing \(requested.displayName) is supported, exporting it is not.")
        }
        return .export(requested)
    }

    // MARK: - DER

    /// The object identifiers this reader looks for, as dotted strings.
    enum OID {
        static let pbes2 = "1.2.840.113549.1.5.13"
        static let pbkdf2 = "1.2.840.113549.1.5.12"
        static let pbeSHA1TripleDES = "1.2.840.113549.1.12.1.3"
        static let pbeSHA1RC2 = "1.2.840.113549.1.12.1.6"
        static let aes128CBC = "2.16.840.1.101.3.4.1.2"
        static let aes256CBC = "2.16.840.1.101.3.4.1.42"
    }

    /// Collects every `OBJECT IDENTIFIER` in a DER blob.
    ///
    /// The walker is deliberately forgiving about lengths it does not
    /// understand — it stops descending rather than throwing — because its only
    /// job is to report which algorithms appear.
    static func objectIdentifiers(in bytes: [UInt8]) -> [String] {
        var found: [String] = []
        var index = 0
        while index < bytes.count {
            guard let (tag, headerLength, length) = readTLV(at: index, in: bytes) else { break }
            let valueStart = index + headerLength
            let valueEnd = valueStart + length
            guard valueEnd <= bytes.count else { break }
            if tag == 0x06 {
                let dotted = dottedOID(Array(bytes[valueStart..<valueEnd]))
                if !dotted.isEmpty { found.append(dotted) }
            } else if tag & 0x20 != 0 {
                // Constructed: descend into the value.
                found.append(
                    contentsOf: objectIdentifiers(in: Array(bytes[valueStart..<valueEnd])))
            }
            index = valueEnd
        }
        return found
    }

    /// Returns (tag, header length, value length) for the TLV at `index`.
    static func readTLV(at index: Int, in bytes: [UInt8]) -> (UInt8, Int, Int)? {
        guard index + 1 < bytes.count else { return nil }
        let tag = bytes[index]
        let first = Int(bytes[index + 1])
        if first & 0x80 == 0 {
            return (tag, 2, first)
        }
        let lengthBytes = first & 0x7F
        // Indefinite lengths and absurd lengths are not DER; stop.
        guard lengthBytes >= 1, lengthBytes <= 3, index + 2 + lengthBytes <= bytes.count else {
            return nil
        }
        var length = 0
        for offset in 0..<lengthBytes {
            length = (length << 8) | Int(bytes[index + 2 + offset])
        }
        return (tag, 2 + lengthBytes, length)
    }

    /// Encodes a DER OID value (first byte packs the first two arcs).
    static func dottedOID(_ value: [UInt8]) -> String {
        guard let first = value.first else { return "" }
        var arcs = [Int(first) / 40, Int(first) % 40]
        var current = 0
        for byte in value.dropFirst() {
            current = (current << 7) | Int(byte & 0x7F)
            if byte & 0x80 == 0 {
                arcs.append(current)
                current = 0
            }
        }
        return arcs.map(String.init).joined(separator: ".")
    }
}
