//
//  RepositoryEnvelopeAndCompatibility.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// A repository document that is not the feed itself, but a wrapper around it.
///
/// The encrypted eSign feed is a string that contains `source[<base64>]`; the
/// bytes inside are the JSON feed XOR-ed with a key the publishing app ships.
/// Several storefronts in the wild publish in that shape, and a reader that
/// reports "not valid JSON" for one sends a person hunting a network problem
/// that does not exist. Detection is free; the key is not ours to ship, so the
/// wrapper is named and the encryption is described rather than guessed at.
public struct EncryptedRepositoryEnvelope: Sendable, Equatable {
    public enum Kind: String, Sendable, Equatable {
        /// `source[...]` — the eSign wrapper.
        case esignSourceWrapper
        /// A JSON object whose only field is `source`, holding the same payload.
        case esignJSONWrapper
    }

    public let kind: Kind
    /// Roughly how many bytes the wrapped payload occupies, so a log line can
    /// say "there was a document in there".
    public let payloadBytes: Int

    /// The sentence every surface shows for a wrapped repository.
    public var message: String {
        switch kind {
        case .esignSourceWrapper, .esignJSONWrapper:
            return
                "This repository is an eSign encrypted feed: its apps are inside a "
                + "\(payloadBytes)-byte payload that only the publishing app's key can open. "
                + "Add the plain AltStore/esign repository URL instead, or paste this source's "
                + "unencrypted mirror."
        }
    }

    /// Recognises a wrapped document. `nil` means the bytes are the feed.
    public static func detect(in data: Data) -> EncryptedRepositoryEnvelope? {
        // Only an envelope's first few kilobytes matter; a feed this large is
        // already a feed.
        let prefix = data.prefix(64 * 1_024)
        guard let text = String(data: prefix, encoding: .utf8) else { return nil }
        if let range = text.range(of: "source[") {
            let rest = text[range.upperBound...]
            if let close = rest.firstIndex(of: "]") {
                return EncryptedRepositoryEnvelope(
                    kind: .esignSourceWrapper,
                    payloadBytes: decodedLength(String(rest[..<close])))
            }
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("{"), trimmed.contains("\"source\""),
            !trimmed.contains("\"apps\""), !trimmed.contains("\"identifier\"")
        {
            return EncryptedRepositoryEnvelope(
                kind: .esignJSONWrapper,
                payloadBytes: decodedLength(trimmed))
        }
        return nil
    }

    private static func decodedLength(_ text: String) -> Int {
        // Base64 expands by four thirds; the estimate is for a log line, not for
        // an allocation.
        max(0, text.count * 3 / 4)
    }
}

/// Whether a feed entry can run on the device asking.
///
/// `minOSVersion` is the publisher's floor and Apple enforces it at install.
/// `maxOSVersion` is the ceiling a publisher declares when a build is known to
/// stop working on newer releases — Apple does not enforce it, so a storefront
/// that ignores it happily offers an app that will crash on first launch. Both
/// comparisons are numeric per component, because `1.10` is newer than `1.9`.
public struct StoreCompatibility: Sendable, Equatable {
    public enum Verdict: Sendable, Equatable {
        /// Inside the publisher's window, or the feed declared no window.
        case compatible
        /// The app needs a newer iOS than this device runs.
        case needsNewerOS(minimum: String, device: String)
        /// The publisher says the build is for an older iOS than this device runs.
        case builtForOlderOS(maximum: String, device: String)

        /// `nil` when there is nothing to say.
        public var warning: String? {
            switch self {
            case .compatible: return nil
            case .needsNewerOS(let minimum, let device):
                return "This app needs iOS \(minimum) or later; this device runs iOS \(device)."
            case .builtForOlderOS(let maximum, let device):
                return
                    "This build is published for iOS \(maximum) and earlier. It installs on "
                    + "iOS \(device), but the developer does not claim it works there."
            }
        }

        public var blocksInstall: Bool {
            if case .needsNewerOS = self { return true }
            return false
        }
    }

    /// Compares one device against the window a feed declared.
    public static func evaluate(
        minimumOSVersion: String?,
        maximumOSVersion: String?,
        deviceVersion: String
    ) -> Verdict {
        guard let device = components(of: deviceVersion) else { return .compatible }
        if let minimumOSVersion, let minimum = components(of: minimumOSVersion),
            compare(device, minimum) == .orderedAscending
        {
            return .needsNewerOS(minimum: minimumOSVersion, device: deviceVersion)
        }
        if let maximumOSVersion, let maximum = components(of: maximumOSVersion),
            compare(device, maximum) == .orderedDescending
        {
            return .builtForOlderOS(maximum: maximumOSVersion, device: deviceVersion)
        }
        return .compatible
    }

    /// Dotted numeric components. A trailing letter or build suffix is dropped;
    /// `17.0.1` and `17.0` compare as 17.0.1 and 17.0.
    static func components(of value: String) -> [Int]? {
        let parts = value.split(separator: ".")
        guard !parts.isEmpty else { return nil }
        var numbers: [Int] = []
        for part in parts {
            let digits = part.prefix { $0.isNumber }
            guard !digits.isEmpty, let number = Int(digits) else { return nil }
            numbers.append(number)
        }
        return numbers.isEmpty ? nil : numbers
    }

    static func compare(_ lhs: [Int], _ rhs: [Int]) -> ComparisonResult {
        let count = max(lhs.count, rhs.count)
        for index in 0..<count {
            let left = index < lhs.count ? lhs[index] : 0
            let right = index < rhs.count ? rhs[index] : 0
            if left < right { return .orderedAscending }
            if left > right { return .orderedDescending }
        }
        return .orderedSame
    }
}

extension RepositoryApp {
    /// The OS verdict for this offer on the device that is asking.
    public func compatibility(deviceVersion: String) -> StoreCompatibility.Verdict {
        StoreCompatibility.evaluate(
            minimumOSVersion: minimumOSVersion,
            maximumOSVersion: maximumOSVersion,
            deviceVersion: deviceVersion)
    }

    /// Entitlement keys declared by AltSource's `appPermissions` array.
    ///
    /// The published shape is `[{"entitlements": {...}, "privacy": {...}}]`;
    /// the keys are what a preview can name without pretending to know values.
    static func entitlementKeys(in value: Any?) -> [String] {
        guard let entries = value as? [Any] else { return [] }
        var keys: Set<String> = []
        for case let entry as [String: Any] in entries {
            if let entitlements = entry["entitlements"] as? [String: Any] {
                keys.formUnion(entitlements.keys)
            }
            if let nested = entry["appPermissions"] as? [String: Any] {
                keys.formUnion(nested.keys)
            }
        }
        return keys.sorted()
    }
}
