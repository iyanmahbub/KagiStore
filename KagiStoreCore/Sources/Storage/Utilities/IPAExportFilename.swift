// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Produces a filesystem-safe, stable filename for an exported Library IPA.
public enum IPAExportFilename {
    public static func make(name: String, version: String) -> String {
        let cleanName = clean(name)
        let cleanVersion = clean(version)
        return "\(cleanName.isEmpty ? "App" : cleanName) \(cleanVersion.isEmpty ? "Unknown" : cleanVersion).ipa"
    }

    private static func clean(_ value: String) -> String {
        value
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: "\u{0}", with: "-")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }
}
