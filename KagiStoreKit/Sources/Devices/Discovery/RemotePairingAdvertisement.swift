//
//  RemotePairingAdvertisement.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// The authentication tag a nearby device publishes next to its RemotePairing
/// service, and the comparison that decides whether a swept address is the device
/// this phone actually paired with.
///
/// A sweep crosses subnets, so an address that answers on `5353` proves only that
/// something is listening — not that it is ours. The advertised tag is a SipHash-2-4
/// digest under the pairing record's key over the advertisement's identifier; a
/// mismatch is a refusal, and an absent tag means the address is never promoted to
/// "the device we paired with" on the strength of its name alone.
public struct RemotePairingAuthTag: Hashable, Sendable {
    /// How many bytes of the digest the advertisement carries.
    public static let byteCount = 8

    public let bytes: [UInt8]

    /// Bytes exactly as advertised, or `nil` when the length is not the tag length.
    public init?(bytes: [UInt8]) {
        guard bytes.count == Self.byteCount else { return nil }
        self.bytes = bytes
    }

    /// Hex, case-insensitive, no separators. Anything else is refused rather than
    /// padded or truncated: a shortened tag would compare equal to more devices.
    public init?(hex: String) {
        let trimmed = hex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard trimmed.utf8.count == Self.byteCount * 2 else { return nil }
        var parsed: [UInt8] = []
        parsed.reserveCapacity(Self.byteCount)
        var index = trimmed.startIndex
        while index < trimmed.endIndex {
            let next = trimmed.index(index, offsetBy: 2)
            guard let byte = UInt8(trimmed[index..<next], radix: 16) else { return nil }
            parsed.append(byte)
            index = next
        }
        self.init(bytes: parsed)
    }

    public var hex: String {
        bytes.map { byte in
            let text = String(byte, radix: 16)
            return byte < 16 ? "0" + text : text
        }.joined()
    }

    /// Constant-time comparison. A tag is a credential check, so the comparison
    /// must not leak how many leading bytes matched through its running time.
    public func matches(_ other: RemotePairingAuthTag) -> Bool {
        var difference: UInt8 = 0
        for index in 0..<Self.byteCount {
            difference |= bytes[index] ^ other.bytes[index]
        }
        return difference == 0
    }

    /// The tag this phone expects from the device it paired with.
    ///
    /// The key is the pairing record's own key material; it is never sent. The
    /// message is the advertisement identifier, which the device chooses, so the
    /// same identifier advertised by a different device cannot produce this tag.
    public static func digest(identifier: String, key: [UInt8]) -> RemotePairingAuthTag? {
        guard key.count == SipHash24.keyLength,
            let hasher = try? SipHash24(key: key)
        else { return nil }
        let digest = hasher.hash(Array(identifier.utf8))
        let full = SipHash24.bytes(of: digest)
        return RemotePairingAuthTag(bytes: Array(full.prefix(Self.byteCount)))
    }
}

/// One RemotePairing advertisement, as the TXT record describes it.
///
/// Discovery metadata is untrusted input: every field is bounded and stripped of
/// control characters before it reaches a screen or a log, and the type is
/// deliberately free of any "trusted" state that a caller could mistake for a
/// successful pairing.
public struct RemotePairingAdvertisement: Equatable, Sendable {
    /// What the advertised tag proved about the device we paired with.
    public enum Match: Equatable, Sendable {
        /// The tag equals the one the pairing key produces for this identifier.
        case matched
        /// The tag is present and different: this is not the paired device.
        case mismatched
        /// The device published no tag, so it cannot be promoted to paired.
        case absent
    }

    public let identifier: String
    public let authTag: RemotePairingAuthTag?
    public let protocolVersion: String?
    public let model: String?

    public init(identifier: String, txtRecord: [String: String]) {
        self.identifier = Self.sanitized(identifier, limit: 100)
        // TXT keys are matched case-insensitively: the advertisement is written by
        // the device, and its capitalisation is not part of the contract.
        let fields = Dictionary(
            txtRecord.map { ($0.key.lowercased(), $0.value) },
            uniquingKeysWith: { first, _ in first })
        self.authTag = fields["authtag"].flatMap { RemotePairingAuthTag(hex: $0) }
        self.protocolVersion = fields["ver"].map { Self.sanitized($0, limit: 24) }
        self.model = fields["model"].map { Self.sanitized($0, limit: 64) }
    }

    /// Whether this advertisement belongs to the device behind `key`.
    public func match(against key: [UInt8]) -> Match {
        guard let authTag else { return .absent }
        guard let expected = RemotePairingAuthTag.digest(identifier: identifier, key: key)
        else { return .mismatched }
        return authTag.matches(expected) ? .matched : .mismatched
    }

    /// The sentence a screen may show. It never says a device is paired: only the
    /// tag comparison says that, and only for this advertisement.
    public var statusText: String {
        switch authTag {
        case .none:
            return "Nearby device. It published no authentication tag, so it cannot be "
                + "used until a pairing record says which device it is."
        case .some:
            return "Nearby device that published an authentication tag. KagiStore checks "
                + "the tag against your pairing record before it connects."
        }
    }

    private static func sanitized(_ text: String, limit: Int) -> String {
        let stripped = String(
            text.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.prefix(limit))
        return stripped.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
