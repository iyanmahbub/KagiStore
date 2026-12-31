//
//  RemoteXPCHTTP2ResponseHeaders.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Validates HTTP/2 response header semantics after HPACK decoding.
/// This parser does not authorize a service or infer that a response body is
/// a valid RemoteXPC message; those checks belong to the next protocol layers.
public struct RemoteXPCHTTP2ResponseHeaders: Sendable, Equatable {
    public enum HeaderError: Error, Equatable, Sendable {
        case emptyName
        case uppercaseName
        case invalidName
        case invalidValue
        case pseudoHeaderAfterRegularHeader
        case duplicatePseudoHeader(String)
        case unknownPseudoHeader(String)
        case missingStatus
        case invalidStatus
        case forbiddenConnectionHeader(String)
        case invalidTransferEncoding
        case conflictingContentLength
        case invalidContentLength
    }

    public let statusCode: Int
    public let fields: [RemoteXPCHPACKDecoder.HeaderField]
    public let contentLength: UInt64?
    public let contentType: String?

    public static func decode(
        _ fields: [RemoteXPCHPACKDecoder.HeaderField],
        maximumFieldCount: Int = 256,
        maximumAggregateBytes: Int = 64 * 1_024
    ) throws -> Self {
        guard fields.count <= maximumFieldCount else {
            throw HeaderError.invalidName
        }
        var pseudo: [String: String] = [:]
        var regularSeen = false
        var aggregate = 0
        var lengths: [UInt64] = []
        var contentType: String?

        for field in fields {
            let name = field.name
            let value = field.value
            aggregate += name.utf8.count + value.utf8.count
            guard aggregate <= maximumAggregateBytes else {
                throw HeaderError.invalidValue
            }
            guard !name.isEmpty else { throw HeaderError.emptyName }
            guard name == name.lowercased() else { throw HeaderError.uppercaseName }
            guard (name.first == ":" ? name == ":status" : name.utf8.allSatisfy(Self.isValidNameByte)) else {
                throw HeaderError.invalidName
            }
            guard
                !value.unicodeScalars.contains(where: {
                    $0.value == 0 || $0.value == 10 || $0.value == 13
                })
            else {
                throw HeaderError.invalidValue
            }

            if name.first == ":" {
                guard !regularSeen else { throw HeaderError.pseudoHeaderAfterRegularHeader }
                guard name == ":status" else { throw HeaderError.unknownPseudoHeader(name) }
                guard pseudo[name] == nil else { throw HeaderError.duplicatePseudoHeader(name) }
                pseudo[name] = value
                continue
            }

            regularSeen = true
            switch name {
            case "connection", "proxy-connection", "keep-alive", "transfer-encoding", "upgrade":
                throw HeaderError.forbiddenConnectionHeader(name)
            case "te":
                guard value.trimmingCharacters(in: .whitespaces).lowercased() == "trailers" else {
                    throw HeaderError.invalidTransferEncoding
                }
            case "content-length":
                let trimmed = value.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty, trimmed.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }),
                    let parsed = UInt64(trimmed)
                else { throw HeaderError.invalidContentLength }
                lengths.append(parsed)
            case "content-type":
                guard contentType == nil else { throw HeaderError.invalidValue }
                contentType = value
            default:
                break
            }
        }

        guard let rawStatus = pseudo[":status"] else { throw HeaderError.missingStatus }
        guard rawStatus.utf8.count == 3,
            rawStatus.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }),
            let status = Int(rawStatus), (100...599).contains(status)
        else { throw HeaderError.invalidStatus }

        let uniqueLengths = Set(lengths)
        guard uniqueLengths.count <= 1 else { throw HeaderError.conflictingContentLength }
        return Self(
            statusCode: status,
            fields: fields,
            contentLength: lengths.first,
            contentType: contentType
        )
    }

    private static func isValidNameByte(_ byte: UInt8) -> Bool {
        if byte == 58 { return true }  // colon, validated by pseudo-header handling
        if (97...122).contains(byte) || (48...57).contains(byte) { return true }
        return [33, 35, 36, 37, 38, 39, 42, 43, 45, 46, 94, 95, 96, 124, 126].contains(byte)
    }
}
