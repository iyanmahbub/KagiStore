// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Signing

/// Extracts the device identifier from Apple's Profile Service property-list POST body.
public enum UDIDEnrollmentPayloadParser {
    public static func udid(from data: Data) -> String? {
        guard !data.isEmpty,
              let propertyList = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let candidate = findUDID(in: propertyList),
              let normalized = UDIDMatcher.normalizeUDID(candidate),
              UDIDMatcher.isSupportedUDID(normalized) else { return nil }
        return normalized
    }

    private static func findUDID(in value: Any) -> String? {
        if let dictionary = value as? [String: Any] {
            for key in ["UDID", "UniqueDeviceID"] {
                if let item = dictionary.first(where: { $0.key.caseInsensitiveCompare(key) == .orderedSame })?.value,
                   let text = item as? String, !text.isEmpty {
                    return text
                }
            }
            for nested in dictionary.values {
                if let found = findUDID(in: nested) { return found }
            }
        } else if let array = value as? [Any] {
            for nested in array {
                if let found = findUDID(in: nested) { return found }
            }
        }
        return nil
    }
}
