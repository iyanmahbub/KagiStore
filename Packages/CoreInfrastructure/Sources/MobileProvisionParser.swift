// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Extracts the property list embedded in a provisioning profile without validating its signature.
public enum MobileProvisionParser {
    public enum ParseError: LocalizedError {
        case missingPropertyList
        case invalidPropertyList

        public var errorDescription: String? {
            switch self {
            case .missingPropertyList: "The provisioning profile does not contain an XML property list."
            case .invalidPropertyList: "The provisioning profile contains an invalid property list."
            }
        }

        public var recoverySuggestion: String? {
            "Import a valid provisioning profile downloaded from your developer account."
        }
    }

    public static func propertyList(from data: Data) throws -> [String: Any] {
        let xmlDeclaration = Data("<?xml".utf8)
        let plistOpening = Data("<plist".utf8)
        let plistClosing = Data("</plist>".utf8)

        guard let opening = data.range(of: plistOpening),
              let closing = data.range(of: plistClosing, in: opening.lowerBound..<data.endIndex) else {
            throw ParseError.missingPropertyList
        }

        let prefix = data.startIndex..<opening.lowerBound
        let start = data.range(of: xmlDeclaration, options: .backwards, in: prefix)?.lowerBound ?? opening.lowerBound
        let xml = data.subdata(in: start..<closing.upperBound)
        guard let value = try? PropertyListSerialization.propertyList(from: xml, options: [], format: nil),
              let dictionary = value as? [String: Any] else {
            throw ParseError.invalidPropertyList
        }
        return dictionary
    }
}
