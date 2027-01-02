//
//  EntitlementsPresetCatalog.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// A value an entitlement can carry, without erasing it to `Any` first.
public enum PresetValue: Sendable, Equatable, Hashable {
    case bool(Bool)
    case string(String)
    case strings([String])

    /// The value a property list expects.
    public var plistValue: Any {
        switch self {
        case .bool(let value): return value
        case .string(let value): return value
        case .strings(let values): return values
        }
    }

    /// Whether `actual` (read from a profile) says the same thing.
    public func isSatisfied(by actual: Any?) -> Bool {
        switch (self, actual) {
        case (.bool(let expected), let value as Bool): return expected == value
        case (.string(let expected), let value as String): return expected == value
        case (.strings(let expected), let value as [String]):
            return Set(expected).isSubset(of: Set(value))
        case (.strings(let expected), let value as String):
            return expected.contains(value)
        default: return false
        }
    }
}

/// A named set of entitlements a sideloaded app can ask for.
public struct EntitlementsPreset: Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let title: String
    public let summary: String
    /// Entitlements the app declares.
    public let entitlements: [String: PresetValue]
    /// Whether a free (personal team) profile can grant it. A free profile cannot
    /// grant most of these, and saying so before signing is the point.
    public let requiresPaidAccount: Bool

    public init(
        id: String, title: String, summary: String, entitlements: [String: PresetValue],
        requiresPaidAccount: Bool
    ) {
        self.id = id
        self.title = title
        self.summary = summary
        self.entitlements = entitlements
        self.requiresPaidAccount = requiresPaidAccount
    }
}

/// The presets, and whether a given profile actually grants them.
public enum EntitlementsPresetCatalog {
    public static let all: [EntitlementsPreset] = [
        EntitlementsPreset(
            id: "increased-memory-limit",
            title: "Increased Memory Limit",
            summary:
                "Asks the system for a higher jetsam limit. Only useful when the profile grants "
                + "the entitlement; without it the app is killed exactly as before.",
            entitlements: ["com.apple.developer.kernel.increased-memory-limit": .bool(true)],
            requiresPaidAccount: true),
        EntitlementsPreset(
            id: "network-extensions",
            title: "Network Extensions",
            summary: "Declares a packet tunnel provider, as VPN-style apps do.",
            entitlements: [
                "com.apple.developer.networking.networkextension": .strings([
                    "packet-tunnel-provider"
                ])
            ],
            requiresPaidAccount: true),
        EntitlementsPreset(
            id: "debug-jit",
            title: "Debug (JIT)",
            summary:
                "The debug entitlement a JIT runner needs. Development-signed builds carry it; "
                + "an App Store profile never does.",
            entitlements: ["get-task-allow": .bool(true)],
            requiresPaidAccount: false),
        EntitlementsPreset(
            id: "file-provider",
            title: "File Provider",
            summary: "Declares a file provider extension for on-demand file access.",
            entitlements: ["com.apple.developer.fileprovider.testing-mode": .bool(true)],
            requiresPaidAccount: true),
    ]

    public static func preset(id: String) -> EntitlementsPreset? {
        all.first { $0.id == id }
    }

    /// Whether a profile grants every entitlement in a preset.
    public enum Grant: Sendable, Equatable {
        case granted
        /// The profile does not carry the key at all.
        case missing(key: String)
        /// The profile carries the key with a different value.
        case notGranted(key: String)

        public var isGranted: Bool { self == .granted }

        public var message: String {
            switch self {
            case .granted: return "The profile grants this preset."
            case .missing(let key): return "The profile does not carry \(key)."
            case .notGranted(let key): return "The profile carries \(key) with a different value."
            }
        }
    }

    /// Checks a preset against a parsed profile's entitlements.
    public static func grant(
        of preset: EntitlementsPreset, in profile: ProvisioningProfile
    ) -> Grant {
        let entitlements = profile.entitlements
        for key in preset.entitlements.keys.sorted() {
            guard let value = preset.entitlements[key] else { continue }
            guard let actual = entitlements[key] else { return .missing(key: key) }
            guard value.isSatisfied(by: actual) else { return .notGranted(key: key) }
        }
        return .granted
    }

    /// Merges presets into an existing override dictionary, and reports the ones
    /// the profile will not grant.
    public static func apply(
        _ presets: [EntitlementsPreset], to overrides: [String: Any],
        profile: ProvisioningProfile?
    ) -> (overrides: [String: Any], refused: [String: Grant]) {
        var merged = overrides
        var refused: [String: Grant] = [:]
        for preset in presets {
            if let profile {
                let grant = self.grant(of: preset, in: profile)
                guard grant.isGranted else {
                    refused[preset.id] = grant
                    continue
                }
            }
            for (key, value) in preset.entitlements {
                merged[key] = value.plistValue
            }
        }
        return (merged, refused)
    }
}
