//
//  PairingKeySetAudit.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// What a pairing record's key set is made of, and what is wrong with it.
///
/// `PairingRecord.importPlist` answers "is this a pairing record at all"; it returns
/// the identity and keeps the payload byte for byte. This audit answers the next
/// question, which a transport has to ask before it hands the record to anything:
/// *are the fields shaped like the material they claim to be?*
///
/// It is deliberately separate from import. Import has to stay permissive enough to
/// hold records that were valid when they were written and whose only fault is age;
/// the audit is where a record is judged before use. Nothing here decides that a
/// device still trusts anything — a verified session is the only thing that can.
///
/// Format facts used below (lockdown record key names, the two identity shapes, and
/// that certificates and private keys are DER) come from public documentation of the
/// pairing format; no code from any audited project was used.
public enum PairingKeySetAudit {

    /// A problem that makes a record unusable, or one worth telling the user about.
    public enum Issue: Error, Equatable, Sendable {
        /// Two entries with the same key. A plist reader keeps one silently; which
        /// one is unspecified, so the record cannot be trusted to say what it says.
        case duplicateKey(String)
        /// Text where DER was expected — a PEM block pasted into a plist field.
        case textEncodedMaterial(String)
        /// A field that should hold DER does not begin with a DER SEQUENCE.
        case notDERSequence(String)
        /// A DER length field that runs past the end of its value.
        case truncatedDER(String)
        /// A field larger than any real one.
        case fieldTooLarge(String, limit: Int)
        /// A field is present but empty.
        case emptyField(String)
        /// A key set that no transport can use, however well formed the fields are.
        case missingRequiredKey(String)
        /// The two halves of a key pair are the same bytes, so one of them is not a
        /// private key.
        case identicalKeyPair(String)

        public var isFatal: Bool {
            switch self {
            case .duplicateKey, .textEncodedMaterial, .notDERSequence, .truncatedDER,
                .fieldTooLarge, .emptyField, .missingRequiredKey, .identicalKeyPair:
                return true
            }
        }

        public var description: String {
            switch self {
            case .duplicateKey(let key):
                return "the record declares \(key) more than once"
            case .textEncodedMaterial(let key):
                return "\(key) holds text, not DER data"
            case .notDERSequence(let key):
                return "\(key) is not a DER SEQUENCE"
            case .truncatedDER(let key):
                return "\(key) has a DER length that runs past its own bytes"
            case .fieldTooLarge(let key, let limit):
                return "\(key) is larger than \(limit) bytes"
            case .emptyField(let key):
                return "\(key) is empty"
            case .missingRequiredKey(let key):
                return "the record has no \(key)"
            case .identicalKeyPair(let key):
                return "\(key) has the same bytes in both halves"
            }
        }
    }

    /// The result of looking at a record's fields.
    public struct Report: Equatable, Sendable {
        /// The shape the record was read as.
        public let format: PairingRecord.Format
        /// Keys that carry data a transport could use.
        public let presentKeys: [String]
        /// Optional keys this record does not carry, named so the UI can say why an
        /// optional feature will not be offered.
        public let absentOptionalKeys: [String]
        /// Everything wrong with it. Any `.isFatal` issue means: do not use.
        public let issues: [Issue]

        public var isUsable: Bool { !issues.contains { $0.isFatal } }

        public var summary: String {
            if issues.isEmpty {
                return "The record's fields are shaped as advertised."
            }
            return issues.map(\.description).joined(separator: "; ") + "."
        }
    }

    /// The largest sensible size for one certificate or key blob. Real ones are a
    /// few kilobytes; the cap exists so a hostile record cannot make the signer
    /// parse megabytes.
    public static let maximumFieldBytes = 16 * 1024

    /// Keys every classic lockdown record must carry to be usable.
    public static let requiredLockdownKeys = [
        "DeviceCertificate", "DeviceID", "HostCertificate", "HostID",
        "HostPrivateKey", "RootCertificate", "RootPrivateKey", "SystemBUID",
    ]

    /// Keys a RemotePairing host identity must carry.
    public static let requiredRemotePairingKeys = ["identifier", "public_key", "private_key"]

    /// Keys that are useful but not required; their absence is reported, not fatal.
    public static let optionalLockdownKeys = ["DeviceName", "EscrowBag", "WiFiMACAddress"]
    public static let optionalRemotePairingKeys = ["peer_udid", "peer_name", "alt_irk"]

    /// Which fields of each shape must be DER.
    private static let derKeys: Set<String> = [
        "DeviceCertificate", "HostCertificate", "RootCertificate",
        "HostPrivateKey", "RootPrivateKey",
    ]

    /// Audits a pairing payload. Throws only when the bytes are not a property list
    /// at all; everything else comes back as a report.
    public static func audit(_ data: Data) throws -> Report {
        guard data.count <= PairingRecord.maximumImportSize else {
            throw PairingRecord.PairingError.tooLarge
        }
        // A duplicated key is the one fault a plist reader hides: it keeps one of
        // the two and says nothing. Read the text first, so that a record which is
        // both duplicated and unparseable is reported as duplicated rather than as
        // merely unreadable — the two need different fixes.
        let duplicates = duplicateKeys(in: data) ?? []
        guard
            let plist = try? PropertyListSerialization.propertyList(
                from: data, options: [], format: nil),
            let root = plist as? [String: Any]
        else {
            if duplicates.isEmpty {
                throw PairingRecord.PairingError.unreadable("not a property list")
            }
            return Report(
                format: .lockdown,
                presentKeys: [],
                absentOptionalKeys: optionalLockdownKeys.sorted(),
                issues: duplicates.map(Issue.duplicateKey))
        }

        let format: PairingRecord.Format =
            root["identifier"] != nil || root["Identifier"] != nil ? .remotePairing : .lockdown
        let required = format == .lockdown ? requiredLockdownKeys : requiredRemotePairingKeys
        let optional = format == .lockdown ? optionalLockdownKeys : optionalRemotePairingKeys

        var issues: [Issue] = duplicates.map(Issue.duplicateKey)

        for key in required where root[key] == nil {
            // A lockdown record may name its device as DeviceID or the older UDID.
            let alternative = key == "DeviceID" ? root["UDID"] : nil
            if alternative == nil && (key != "identifier" || root["Identifier"] == nil) {
                issues.append(.missingRequiredKey(key))
            }
        }

        // Sorted so that two audits of the same bytes report in the same order.
        for key in root.keys.sorted() where required.contains(key) || optional.contains(key) {
            let value = root[key]
            if let bytes = value as? Data {
                if bytes.isEmpty { issues.append(.emptyField(key)) }
                if bytes.count > maximumFieldBytes {
                    issues.append(.fieldTooLarge(key, limit: maximumFieldBytes))
                }
                if derKeys.contains(key) {
                    issues.append(contentsOf: derIssues(key: key, bytes: bytes))
                }
            } else if let text = value as? String {
                if text.isEmpty { issues.append(.emptyField(key)) }
                if derKeys.contains(key) { issues.append(.textEncodedMaterial(key)) }
            }
        }

        // The two Ed25519 halves must be the halves of one key. Import already
        // checks the pair when it can; the audit repeats it so a caller that only
        // has the bytes gets the same answer.
        if format == .remotePairing,
            let publicKey = root["public_key"] as? Data,
            let privateKey = root["private_key"] as? Data,
            publicKey == privateKey
        {
            issues.append(.identicalKeyPair("public_key/private_key"))
        }

        let present = required.filter { root[$0] != nil } + optional.filter { root[$0] != nil }
        return Report(
            format: format,
            presentKeys: present.sorted(),
            absentOptionalKeys: optional.filter { root[$0] == nil }.sorted(),
            issues: issues
        )
    }

    // MARK: - Plist structure

    /// Finds keys declared twice in an XML plist.
    ///
    /// A plist dictionary cannot hold a duplicate after parsing — the reader picks
    /// one — so the only way to see the ambiguity is to read the source text. Binary
    /// plists are skipped: they are written by a serialiser that cannot produce the
    /// ambiguity, and scanning them as text would produce nonsense.
    static func duplicateKeys(in data: Data) -> [String]? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        let head = text.prefix(64)
        guard head.contains("<?xml") || head.contains("<plist") || head.contains("<!DOCTYPE") else {
            return nil
        }
        var counts: [String: Int] = [:]
        var searchRange = text.startIndex..<text.endIndex
        while let open = text.range(of: "<key>", range: searchRange),
            let close = text.range(of: "</key>", range: open.upperBound..<text.endIndex)
        {
            let name = String(text[open.upperBound..<close.lowerBound])
            counts[name, default: 0] += 1
            searchRange = close.upperBound..<text.endIndex
        }
        return counts.filter { $0.value > 1 }.keys.sorted()
    }

    // MARK: - DER

    /// The checks that can be made without parsing X.509: the value is a DER
    /// SEQUENCE, and its length field describes bytes that are actually present.
    static func derIssues(key: String, bytes: Data) -> [Issue] {
        if let text = String(data: bytes.prefix(32), encoding: .utf8),
            text.contains("-----BEGIN")
        {
            return [.textEncodedMaterial(key)]
        }
        let raw = [UInt8](bytes)
        guard raw.count >= 2, raw[0] == 0x30 else { return [.notDERSequence(key)] }
        guard let bodyLength = derBodyLength(raw) else { return [.truncatedDER(key)] }
        guard bodyLength == raw.count - headerLength(raw) else { return [.truncatedDER(key)] }
        return []
    }

    /// Bytes a DER header occupies: the tag, and a short or long length field.
    private static func headerLength(_ raw: [UInt8]) -> Int {
        guard raw.count >= 2 else { return raw.count }
        let first = raw[1]
        guard first & 0x80 != 0 else { return 2 }
        let count = Int(first & 0x7F)
        return 2 + count
    }

    /// The length a DER SEQUENCE header declares, or `nil` when it is malformed.
    static func derBodyLength(_ raw: [UInt8]) -> Int? {
        guard raw.count >= 2, raw[0] == 0x30 else { return nil }
        let first = raw[1]
        if first & 0x80 == 0 { return Int(first) }
        let count = Int(first & 0x7F)
        guard count > 0, count <= 4, raw.count >= 2 + count else { return nil }
        var length = 0
        for offset in 0..<count {
            length = (length << 8) | Int(raw[2 + offset])
        }
        return length
    }
}
