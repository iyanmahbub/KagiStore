// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Encodes and decodes Codable property lists.
public enum PlistCoder {
    public static func encode<T: Encodable>(_ value: T,
                                            format: PropertyListSerialization.PropertyListFormat =
                                                .binary) throws -> Data {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = format
        return try encoder.encode(value)
    }

    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try PropertyListDecoder().decode(type, from: data)
    }
}
