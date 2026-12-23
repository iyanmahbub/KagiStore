//
//  BundleModifier.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Edits an extracted bundle's Info.plist in place: display name,
/// version, and identifier overrides used before signing rewrites
/// the seal.
public struct BundleModifier: Sendable {
    public enum ModifyError: Error, Equatable {
        case missingInfoPlist(String)
        case unreadableInfoPlist(String)
    }

    public init() {}

    /// Sets `key` to `value` in `<bundle>/Info.plist` and writes it
    /// back as XML. Returns the previous value when there was one.
    @discardableResult
    public func set(
        _ key: String, to value: String,
        in bundleDirectory: URL
    ) throws -> String? {
        let plistURL = bundleDirectory.appendingPathComponent("Info.plist")
        guard FileManager.default.fileExists(atPath: plistURL.path) else {
            throw ModifyError.missingInfoPlist(plistURL.path)
        }
        guard let data = try? Data(contentsOf: plistURL),
            var plist = try? PropertyListSerialization.propertyList(
                from: data, options: [], format: nil) as? [String: Any]
        else {
            throw ModifyError.unreadableInfoPlist(plistURL.path)
        }
        let previous = plist[key] as? String
        plist[key] = value
        let updated = try PropertyListSerialization.data(
            fromPropertyList: plist, format: .xml, options: 0)
        try updated.write(to: plistURL, options: .atomic)
        return previous
    }

    public func setDisplayName(
        _ name: String,
        in bundleDirectory: URL
    ) throws {
        try set(
            "CFBundleDisplayName", to: name,
            in: bundleDirectory)
    }

    public func setBundleIdentifier(
        _ identifier: String,
        in bundleDirectory: URL
    ) throws {
        try set(
            "CFBundleIdentifier", to: identifier,
            in: bundleDirectory)
    }
}
