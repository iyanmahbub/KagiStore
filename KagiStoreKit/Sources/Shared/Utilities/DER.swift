//
//  DER.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// A decoded DER element: tag, header size, and content bounds.
public struct DERElement: Sendable {
    public let tag: UInt8
    /// Range of the content bytes within the original buffer.
    public let contentRange: Range<Int>
    /// Offset just past this element (header + content + padding).
    public let end: Int

    /// Number of bytes the tag and length occupy before the content.
    public var headerLength: Int { headerSize }
    let headerSize: Int

    public var isSequence: Bool { tag == 0x30 }
    public var isSet: Bool { tag == 0x31 }
    public var isOID: Bool { tag == 0x06 }
    public var isInteger: Bool { tag == 0x02 }
    public var isOctetString: Bool { tag == 0x04 }
    public var isContextSpecific: Bool { tag & 0xE0 == 0xA0 }

    /// Content bytes out of a buffer.
    public func content<D: DataProtocol>(in buffer: D) -> Data {
        let data = Data(buffer)
        return data[contentRange]
    }
}

public enum DERError: Error, Equatable {
    case truncated
    case malformedLength
    case unexpectedTag(expected: UInt8, found: UInt8)
    case notFound(String)
}

/// A minimal DER reader for the structures KagiStore parses: CMS
/// `ContentInfo`, X.509 certificates, and provisioning-profile plists.
///
/// The reader is intentionally strict about bounds — every access is checked
/// so a hostile package or profile cannot read past its buffer.
public struct DERReader {
    private let buffer: [UInt8]
    private var cursor: Int
    private let limit: Int

    public init(data: Data, range: Range<Int>? = nil) {
        let bytes = [UInt8](data)
        self.buffer = bytes
        let bounds = range ?? 0..<bytes.count
        self.cursor = bounds.lowerBound
        self.limit = bounds.upperBound
    }

    private init(buffer: [UInt8], cursor: Int, limit: Int) {
        self.buffer = buffer
        self.cursor = cursor
        self.limit = limit
    }

    /// A reader over just the content of an element.
    public func nested(_ element: DERElement) -> DERReader {
        DERReader(
            buffer: buffer, cursor: element.contentRange.lowerBound,
            limit: element.contentRange.upperBound)
    }

    /// Reads the next element, or `nil` at the end of the region.
    public mutating func next() throws -> DERElement? {
        guard cursor < limit else { return nil }
        guard cursor + 2 <= limit else { throw DERError.truncated }

        let elementStart = cursor
        let tag = buffer[cursor]
        cursor += 1

        var length = Int(buffer[cursor])
        cursor += 1
        if length & 0x80 != 0 {
            let lengthBytes = length & 0x7F
            guard lengthBytes > 0, lengthBytes <= 4, cursor + lengthBytes <= limit else {
                throw DERError.malformedLength
            }
            length = 0
            for _ in 0..<lengthBytes {
                length = (length << 8) | Int(buffer[cursor])
                cursor += 1
            }
        }

        let contentStart = cursor
        let contentEnd = contentStart + length
        guard contentEnd <= limit else { throw DERError.truncated }

        cursor = contentEnd
        return DERElement(
            tag: tag,
            contentRange: contentStart..<contentEnd,
            end: contentEnd,
            headerSize: contentStart - elementStart)
    }

    /// All elements in the region.
    public mutating func all() throws -> [DERElement] {
        var elements: [DERElement] = []
        while let element = try next() {
            elements.append(element)
        }
        return elements
    }

    /// The first element with the given tag.
    public mutating func first(tag: UInt8) throws -> DERElement? {
        while let element = try next() {
            if element.tag == tag { return element }
        }
        return nil
    }

    // MARK: - Typed accessors

    /// Decodes the content of an OID element into dotted form, for example
    /// `1.2.840.113549.1.7.2`.
    public static func oidString(_ element: DERElement, in buffer: Data) -> String {
        let content = element.content(in: buffer)
        guard !content.isEmpty else { return "" }
        var parts: [String] = []
        // Subidentifiers are base-128; the first one packs 40 × arc1 + arc2
        // (X.690 §8.19.4) and may itself span several bytes.
        var value: UInt64 = 0
        var continued = false
        func finish(_ subidentifier: UInt64) {
            if parts.isEmpty {
                let arc1 = min(subidentifier / 40, 2)
                parts.append(String(arc1))
                parts.append(String(subidentifier - 40 * arc1))
            } else {
                parts.append(String(subidentifier))
            }
        }
        for byte in content {
            if continued {
                let lowBits = UInt64(byte & 0x7F)
                guard value <= (UInt64.max >> 7) else { return "" }
                value = (value << 7) | lowBits
                if byte & 0x80 == 0 {
                    continued = false
                    finish(value)
                    value = 0
                }
            } else if byte & 0x80 != 0 {
                let firstBits = byte & 0x7F
                guard firstBits != 0 else { return "" }
                value = UInt64(firstBits)
                continued = true
            } else {
                finish(UInt64(byte))
            }
        }
        guard !continued else { return "" }
        return parts.joined(separator: ".")
    }
}

/// Canonical CMS content-type identifiers shared by profile parsing,
/// authenticity verification, and CMS signing.
enum CMSObjectIdentifier {
    static let data = "1.2.840.113549.1.7.1"
    static let signedData = "1.2.840.113549.1.7.2"
}

/// Builds DER-encoded structures — requirements, entitlements, CMS.
public struct DERBuilder {
    private var storage = Data()

    public init() {}

    public var data: Data { storage }

    /// Appends bytes that are already DER-encoded.
    public mutating func append(_ data: Data) {
        storage.append(data)
    }

    /// Appends a tag-length-value with the given tag byte.
    public mutating func appendTLV(tag: UInt8, content: Data) {
        storage.append(tag)
        appendLength(content.count)
        storage.append(content)
    }

    /// Appends an OID from dotted components.
    public mutating func appendOID(_ oid: String) {
        let components = oid.split(separator: ".", omittingEmptySubsequences: false)
        guard components.count >= 2 else { return }
        var arcs: [UInt64] = []
        arcs.reserveCapacity(components.count)
        for component in components {
            guard let arc = UInt64(component) else { return }
            arcs.append(arc)
        }
        guard arcs[0] <= 2, (arcs[0] == 2 || arcs[1] < 40) else { return }
        let (firstPair, multiplyOverflow) = arcs[0].multipliedReportingOverflow(by: 40)
        let (firstValue, addOverflow) = firstPair.addingReportingOverflow(arcs[1])
        guard !multiplyOverflow, !addOverflow else { return }

        var content = Data()
        Self.appendBase128(firstValue, to: &content)
        for arc in arcs.dropFirst(2) {
            Self.appendBase128(arc, to: &content)
        }
        appendTLV(tag: 0x06, content: content)
    }

    /// DER OID subidentifiers use base-128 groups; even the combined first
    /// pair may span several bytes (for example, the `2.840` prefix).
    private static func appendBase128(_ value: UInt64, to data: inout Data) {
        var remaining = value
        var bytes: [UInt8] = [UInt8(remaining & 0x7F)]
        remaining >>= 7
        while remaining > 0 {
            bytes.insert(UInt8(0x80 | (remaining & 0x7F)), at: 0)
            remaining >>= 7
        }
        data.append(contentsOf: bytes)
    }

    /// Appends an unsigned integer from big-endian bytes.
    public mutating func appendInteger(_ bytes: Data) {
        var trimmed = bytes
        while trimmed.count > 1 && trimmed.first == 0x00 {
            trimmed.removeFirst()
        }
        // Integers are signed: prepend 0x00 when the high bit is set.
        if let first = trimmed.first, first & 0x80 != 0 {
            trimmed.insert(0x00, at: 0)
        }
        appendTLV(tag: 0x02, content: trimmed)
    }

    /// Appends an unsigned integer from a plain value.
    public mutating func appendInteger(_ value: UInt64) {
        var bytes = Data()
        var shifted = value
        repeat {
            bytes.insert(UInt8(truncatingIfNeeded: shifted), at: 0)
            shifted >>= 8
        } while shifted > 0
        appendInteger(bytes)
    }

    /// Wraps already-encoded content in a container tag.
    public static func wrapped(tag: UInt8, content: Data) -> Data {
        var builder = DERBuilder()
        builder.appendTLV(tag: tag, content: content)
        return builder.data
    }

    private mutating func appendLength(_ length: Int) {
        if length < 0x80 {
            storage.append(UInt8(length))
        } else if length <= 0xFF {
            storage.append(0x81)
            storage.append(UInt8(length))
        } else if length <= 0xFFFF {
            storage.append(0x82)
            storage.append(UInt8((length >> 8) & 0xFF))
            storage.append(UInt8(length & 0xFF))
        } else if length <= 0xFFFF_FF {
            storage.append(0x83)
            storage.append(UInt8((length >> 16) & 0xFF))
            storage.append(UInt8((length >> 8) & 0xFF))
            storage.append(UInt8(length & 0xFF))
        } else if length <= 0xFFFF_FFFF {
            storage.append(0x84)
            storage.append(UInt8((length >> 24) & 0xFF))
            storage.append(UInt8((length >> 16) & 0xFF))
            storage.append(UInt8((length >> 8) & 0xFF))
            storage.append(UInt8(length & 0xFF))
        } else {
            storage.append(0x85)
            storage.append(UInt8((length >> 32) & 0xFF))
            storage.append(UInt8((length >> 24) & 0xFF))
            storage.append(UInt8((length >> 16) & 0xFF))
            storage.append(UInt8((length >> 8) & 0xFF))
            storage.append(UInt8(length & 0xFF))
        }
    }
}

/// Certificate field extraction used by identity import and CMS signing.
public enum CertificateFields {
    /// Well-known attribute OIDs.
    static let commonNameOID = "2.5.4.3"
    static let organizationalUnitOID = "2.5.4.11"

    /// Walks an X.509 certificate DER and returns the pieces KagiStore
    /// needs: serial number, issuer DN, subject common name, and the first
    /// subject organizational unit that looks like a team identifier.
    public struct Info: Sendable {
        public let serialNumber: Data
        /// The issuer `Name` element including its tag, ready to embed in a
        /// CMS `SignerInfo`.
        public let issuerDER: Data
        public let commonName: String?
        public let teamIdentifier: String?
        public let notBefore: Date?
        public let notAfter: Date?
    }

    public static func parse(_ certificateDER: Data) throws -> Info {
        var root = DERReader(data: certificateDER)
        let certificateNode = try root.next()
        guard let certificate = certificateNode, certificate.isSequence else {
            throw DERError.unexpectedTag(expected: 0x30, found: certificateNode?.tag ?? 0)
        }
        var certReader = root.nested(certificate)
        let certElements = try certReader.all()
        guard let tbs = certElements.first, tbs.isSequence else {
            throw DERError.notFound("tbsCertificate")
        }

        var tbsReader = certReader.nested(tbs)
        var tbsElements = try tbsReader.all()
        // Optional [0] version element comes first when present.
        if let first = tbsElements.first, first.isContextSpecific {
            tbsElements.removeFirst()
        }
        guard tbsElements.count >= 6 else { throw DERError.truncated }
        let serialElement = tbsElements[0]
        guard serialElement.isInteger else {
            throw DERError.unexpectedTag(expected: 0x02, found: serialElement.tag)
        }
        let issuerElement = tbsElements[2]
        let validityElement = tbsElements[3]
        let subjectElement = tbsElements[4]

        let serial = serialElement.content(in: certificateDER)

        // Issuer DER must include its outer tag for CMS embedding; copy the
        // original bytes so the encoding is byte-identical to the source.
        let issuerStart = issuerElement.contentRange.lowerBound - issuerElement.headerSize
        let issuerDER = Data(certificateDER[issuerStart..<issuerElement.end])

        var commonName: String?
        var teamIdentifier: String?
        var subjectReader = DERReader(data: certificateDER)
            .nested(subjectElement)
        for rdn in (try? subjectReader.all()) ?? [] {
            guard rdn.isSet else { continue }
            var setReader = DERReader(data: certificateDER).nested(rdn)
            for attribute in (try? setReader.all()) ?? [] where attribute.isSequence {
                var pair = DERReader(data: certificateDER).nested(attribute)
                let parts = (try? pair.all()) ?? []
                guard parts.count >= 2, parts[0].isOID else { continue }
                let oid = DERReader.oidString(parts[0], in: certificateDER)
                let valueElement = parts[1]
                let valueData = valueElement.content(in: certificateDER)
                let value =
                    String(data: valueData, encoding: .utf8)
                    ?? String(data: valueData, encoding: .isoLatin1)
                if oid == commonNameOID, commonName == nil {
                    commonName = value
                }
                if oid == organizationalUnitOID, teamIdentifier == nil, let value,
                    value.range(of: "^[A-Z0-9]{10}$", options: .regularExpression) != nil
                {
                    teamIdentifier = value
                }
            }
        }

        var notBefore: Date?
        var notAfter: Date?
        var validityReader = DERReader(data: certificateDER).nested(validityElement)
        let validityParts = (try? validityReader.all()) ?? []
        if validityParts.count >= 2 {
            // UTCTime: yyMMddHHmmss'Z'; GeneralizedTime: yyyyMMddHHmmss'Z'.
            notBefore = parseASN1Time(
                String(data: validityParts[0].content(in: certificateDER), encoding: .ascii) ?? "")
            notAfter = parseASN1Time(
                String(data: validityParts[1].content(in: certificateDER), encoding: .ascii) ?? "")
        }

        return Info(
            serialNumber: serial, issuerDER: issuerDER,
            commonName: commonName, teamIdentifier: teamIdentifier,
            notBefore: notBefore, notAfter: notAfter)
    }

    static func parseASN1Time(_ text: String) -> Date? {
        var stamp = text
        if stamp.hasSuffix("Z") { stamp.removeLast() }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        // UTCTime is 12 digits (yyMMddHHmmss), GeneralizedTime 14
        // (yyyyMMddHHmmss), both after the trailing Z is removed.
        if stamp.count == 12 {
            formatter.dateFormat = "yyMMddHHmmss"
        } else if stamp.count == 14 {
            formatter.dateFormat = "yyyyMMddHHmmss"
        } else {
            return nil
        }
        return formatter.date(from: stamp)
    }
}
