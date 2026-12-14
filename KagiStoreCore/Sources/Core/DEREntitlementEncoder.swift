// Copyright (c) KagiStore. All rights reserved.

import CoreFoundation
import Foundation

/// Encodes property-list entitlement values as a deterministic ASN.1 DER tree.
/// Dictionaries are encoded as SEQUENCEs of key/value SEQUENCEs, arrays as SEQUENCEs,
/// and values use the universal DER types corresponding to plist scalar types.
public enum DEREntitlementEncoder {
    public static let xmlEntitlementsSlot = -5
    public static let derEntitlementsSlot = -7

    public struct EncodedPair: Sendable, Equatable {
        public let xml: Data
        public let der: Data
        public let xmlSlot: Int
        public let derSlot: Int

        public init(
            xml: Data,
            der: Data,
            xmlSlot: Int = DEREntitlementEncoder.xmlEntitlementsSlot,
            derSlot: Int = DEREntitlementEncoder.derEntitlementsSlot
        ) {
            self.xml = xml
            self.der = der
            self.xmlSlot = xmlSlot
            self.derSlot = derSlot
        }
    }

    public enum EncodingError: Error, Equatable {
        case unsupportedValue(String)
        case integerOutOfRange
        case nonFiniteReal
    }

    public static func encode(_ entitlements: [String: Any]) throws -> Data {
        try encodeDictionary(entitlements)
    }

    /// Produces both wire formats from the exact same resolved entitlement dictionary.
    public static func encodePair(_ entitlements: [String: Any]) throws -> EncodedPair {
        let xml: Data
        do {
            xml = try PropertyListSerialization.data(
                fromPropertyList: entitlements,
                format: .xml,
                options: 0
            )
        } catch {
            throw EncodingError.unsupportedValue("The entitlement dictionary is not a valid property list.")
        }
        return EncodedPair(xml: xml, der: try encode(entitlements))
    }

    private static func encodeDictionary(_ value: [String: Any]) throws -> Data {
        let keys = value.keys.sorted {
            Array($0.utf8).lexicographicallyPrecedes(Array($1.utf8))
        }
        var contents = Data()
        for key in keys {
            guard let item = value[key] else {
                throw EncodingError.unsupportedValue("Missing value for entitlement key \(key)")
            }
            var pair = encodeTLV(tag: 0x0C, contents: Data(key.utf8))
            pair.append(try encodeValue(item))
            contents.append(encodeTLV(tag: 0x30, contents: pair))
        }
        return encodeTLV(tag: 0x30, contents: contents)
    }

    private static func encodeValue(_ value: Any) throws -> Data {
        if let string = value as? String {
            return encodeTLV(tag: 0x0C, contents: Data(string.utf8))
        }
        if let data = value as? Data {
            return encodeTLV(tag: 0x04, contents: data)
        }
        if let date = value as? Date {
            let formatter = ISO8601DateFormatter()
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let encodedDate = formatter.string(from: date)
                .replacingOccurrences(of: "-", with: "")
                .replacingOccurrences(of: ":", with: "")
                .replacingOccurrences(of: "T", with: "")
            return encodeTLV(tag: 0x18, contents: Data(encodedDate.utf8))
        }
        if let array = value as? [Any] {
            var contents = Data()
            for item in array { contents.append(try encodeValue(item)) }
            return encodeTLV(tag: 0x30, contents: contents)
        }
        if let dictionary = value as? [String: Any] {
            return try encodeDictionary(dictionary)
        }
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return encodeTLV(tag: 0x01, contents: Data([number.boolValue ? 0xFF : 0x00]))
            }
            let type = String(cString: number.objCType)
            if ["f", "d"].contains(type) {
                let real = number.doubleValue
                guard real.isFinite else { throw EncodingError.nonFiniteReal }
                let decimal = String(
                    format: "%.17E",
                    locale: Locale(identifier: "en_US_POSIX"),
                    arguments: [real]
                )
                var contents = Data([0x03])
                contents.append(contentsOf: decimal.utf8)
                return encodeTLV(tag: 0x09, contents: contents)
            }
            return encodeTLV(tag: 0x02, contents: try integerContents(number))
        }
        throw EncodingError.unsupportedValue(String(reflecting: type(of: value)))
    }

    private static func integerContents(_ number: NSNumber) throws -> Data {
        let type = String(cString: number.objCType)
        if type == "Q", number.uint64Value > UInt64(Int64.max) {
            throw EncodingError.integerOutOfRange
        }
        var value = number.int64Value.bigEndian
        var bytes = withUnsafeBytes(of: &value) { Array($0) }
        while bytes.count > 1 {
            if bytes[0] == 0x00, bytes[1] & 0x80 == 0 {
                bytes.removeFirst()
            } else if bytes[0] == 0xFF, bytes[1] & 0x80 != 0 {
                bytes.removeFirst()
            } else {
                break
            }
        }
        return Data(bytes)
    }

    private static func encodeTLV(tag: UInt8, contents: Data) -> Data {
        var output = Data([tag])
        let length = contents.count
        if length < 0x80 {
            output.append(UInt8(length))
        } else {
            var value = length
            var encodedLength: [UInt8] = []
            while value > 0 {
                encodedLength.insert(UInt8(value & 0xFF), at: 0)
                value >>= 8
            }
            output.append(0x80 | UInt8(encodedLength.count))
            output.append(contentsOf: encodedLength)
        }
        output.append(contentsOf: contents)
        return output
    }
}
