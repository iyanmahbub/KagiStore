//
//  DeviceDiscovery.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
#if canImport(Network)
    @preconcurrency import Network
#endif

/// A nearby RemotePairing advertisement. Discovery metadata is untrusted and
/// never proves device identity, pairing, or an authenticated session.
public struct DiscoveredDevice: Hashable, Sendable, Identifiable {
    public enum Trust: String, Hashable, Sendable {
        case unverified
    }

    public let id: String
    public let serviceName: String
    public let serviceType: String
    public let domain: String
    public let trust: Trust
    /// The authentication tag the advertisement published, when it published one.
    /// Carrying it here lets a screen compare it with the pairing record before any
    /// connection is attempted; the tag itself proves nothing on its own.
    public let authTag: RemotePairingAuthTag?
    /// Opaque identifier published in the Bonjour TXT record. It is not the
    /// RemotePairing account identifier received in Pair-Setup M5.
    public let advertisementIdentifier: String?
    /// Raw base64 TXT authTag, retained for comparison against the paired peer's altIRK.
    public let advertisementAuthTag: String?
    /// Legacy display hint. Never use this value as an authentication decision.
    public let peerIdentifier: String?

    public init(
        id: String, serviceName: String, serviceType: String, domain: String,
        authTag: RemotePairingAuthTag? = nil, peerIdentifier: String? = nil,
        advertisementIdentifier: String? = nil, advertisementAuthTag: String? = nil
    ) {
        self.id = id
        self.serviceName = serviceName
        self.serviceType = serviceType
        self.domain = domain
        self.authTag = authTag
        self.advertisementIdentifier = advertisementIdentifier.map { String($0.prefix(160)) }
        self.advertisementAuthTag = advertisementAuthTag.map { String($0.prefix(64)) }
        self.peerIdentifier = peerIdentifier.map { String($0.prefix(160)) }
        self.trust = .unverified
    }
}

enum DeviceDiscoverySnapshot {
    static func matchingPeerIdentifier(
        _ expectedIdentifier: String,
        in devices: [DiscoveredDevice]
    ) -> [DiscoveredDevice] {
        guard let expected = UUID(uuidString: expectedIdentifier) else { return [] }
        return devices.filter { device in
            guard let candidate = device.peerIdentifier,
                let candidateUUID = UUID(uuidString: candidate)
            else { return false }
            return candidateUUID == expected
        }
    }

    /// Matches a paired peer by its authenticated altIRK, not by the opaque
    /// identifier in its Bonjour TXT record. The expected six-byte SipHash tag
    /// is compared in constant time.
    static func matchingPeerAuthTag(
        altIRK: Data,
        in devices: [DiscoveredDevice]
    ) -> [DiscoveredDevice] {
        guard altIRK.count == 16,
            let hasher = try? SipHash24(key: Array(altIRK))
        else { return [] }

        return devices.filter { device in
            guard let identifier = device.advertisementIdentifier,
                !identifier.isEmpty,
                let advertisedTag = device.advertisementAuthTag,
                let supplied = Data(base64Encoded: advertisedTag),
                supplied.count == 6
            else { return false }

            let digest = SipHash24.bytes(of: hasher.hash(Array(identifier.utf8)))
            let expected = Data(digest.prefix(6).reversed())
            return zip(supplied, expected).reduce(UInt8(0)) {
                $0 | ($1.0 ^ $1.1)
            } == 0
        }
    }

    static func replacing(
        _ current: [String: DiscoveredDevice], with results: [DiscoveredDevice]
    ) -> [String: DiscoveredDevice] {
        Dictionary(results.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
    }
}

public enum DeviceDiscoveryError: Error, LocalizedError, Sendable {
    case alreadyScanning
    case unavailable
    case failed
    case peerNotFound
    case ambiguousPeer
    case invalidPeerIdentifier
    case missingPeerAuthenticationTag

    public var errorDescription: String? {
        switch self {
        case .alreadyScanning: return "A device discovery scan is already running."
        case .unavailable: return "Local-network device discovery is unavailable on this platform."
        case .failed: return "The local-network discovery scan failed. Check Local Network permission and Wi-Fi, then retry."
        case .peerNotFound: return "The paired device is not advertising its RemotePairing service on the local network."
        case .ambiguousPeer: return "More than one RemotePairing service claims the paired peer identifier; connection was refused."
        case .invalidPeerIdentifier: return "The saved peer identifier is invalid; device discovery was not started."
        case .missingPeerAuthenticationTag: return "This pairing record does not contain the peer's 16-byte altIRK. Its Bonjour service cannot be matched safely; pair again or import a complete RemotePairing record."
        }
    }
}

/// One-shot Bonjour discovery for Apple's RemotePairing service. It only
/// reports advertisements; a returned target must never be treated as trusted
/// until a supported pairing/session protocol authenticates it.
public final class DeviceDiscoveryService: @unchecked Sendable {
    public static let remotePairingServiceType = "_remotepairing._tcp"

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "com.kagistore.device-discovery")
    #if canImport(Network)
        private var browser: NWBrowser?
    #endif
    private var continuation: CheckedContinuation<[DiscoveredDevice], Error>?
    private var found: [String: DiscoveredDevice] = [:]
    private var finished = false
    private var generation: UInt64 = 0

    public init() {}

    /// Scans the local Bonjour domain for a bounded interval. The default is
    /// deliberately short; callers must explicitly request discovery.
    public func discover(timeout: TimeInterval = 8) async throws -> [DiscoveredDevice] {
        #if canImport(Network)
            let boundedTimeout = min(max(timeout, 1), 30)
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    begin(timeout: boundedTimeout, continuation: continuation)
                }
            } onCancel: {
                self.finish(.failure(CancellationError()))
            }
        #else
            throw DeviceDiscoveryError.unavailable
        #endif
    }

    /// Resolves the one live advertisement whose TXT identifier matches the saved,
    /// authenticated peer identifier. Names and service instance labels are never used
    /// as identity. Multiple matches fail closed rather than selecting an arbitrary host.
    public func discover(
        peerIdentifier: String,
        timeout: TimeInterval = 8
    ) async throws -> DiscoveredDevice {
        guard let expected = UUID(uuidString: peerIdentifier) else {
            throw DeviceDiscoveryError.invalidPeerIdentifier
        }
        let discovered = try await discover(timeout: timeout)
        let results = DeviceDiscoverySnapshot.matchingPeerIdentifier(
            expected.uuidString, in: discovered)
        guard let first = results.first else { throw DeviceDiscoveryError.peerNotFound }
        guard results.count == 1 else { throw DeviceDiscoveryError.ambiguousPeer }
        return first
    }

    /// Finds the exact paired device by verifying its Bonjour authTag with
    /// the peer altIRK retained from Pair-Setup M5. TXT identifiers are opaque
    /// and are never equated with the RemotePairing account identifier.
    public func discover(
        pairingRecord: PairingRecord,
        timeout: TimeInterval = 8
    ) async throws -> DiscoveredDevice {
        guard pairingRecord.format == .remotePairing,
            pairingRecord.identityKind == .deviceIdentifier
        else { throw DeviceDiscoveryError.invalidPeerIdentifier }
        guard let peerAltIRK = pairingRecord.remotePairingPeerAltIRK else {
            throw DeviceDiscoveryError.missingPeerAuthenticationTag
        }
        let discovered = try await discover(timeout: timeout)
        let matches = DeviceDiscoverySnapshot.matchingPeerAuthTag(
            altIRK: peerAltIRK,
            in: discovered)
        guard let first = matches.first else { throw DeviceDiscoveryError.peerNotFound }
        guard matches.count == 1 else { throw DeviceDiscoveryError.ambiguousPeer }
        return first
    }

    public func cancel() {
        finish(.failure(CancellationError()))
    }

    #if canImport(Network)
        private func begin(
            timeout: TimeInterval,
            continuation: CheckedContinuation<[DiscoveredDevice], Error>
        ) {
            lock.lock()
            guard self.continuation == nil else {
                lock.unlock()
                continuation.resume(throwing: DeviceDiscoveryError.alreadyScanning)
                return
            }
            generation &+= 1
            let scanGeneration = generation
            self.continuation = continuation
            found = [:]
            finished = false
            let browser = NWBrowser(
                for: .bonjour(type: Self.remotePairingServiceType, domain: "local."),
                using: NWParameters.tcp)
            self.browser = browser
            lock.unlock()

            browser.stateUpdateHandler = { [weak self] state in
                if case .failed = state {
                    self?.finish(
                        .failure(DeviceDiscoveryError.failed),
                        generation: scanGeneration)
                }
            }
            browser.browseResultsChangedHandler = { [weak self] results, _ in
                let devices = results.compactMap(Self.makeDevice)
                self?.merge(devices, generation: scanGeneration)
            }
            browser.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
                guard let self else { return }
                self.finish(.success(self.snapshot()), generation: scanGeneration)
            }
        }

        private static func makeDevice(_ result: NWBrowser.Result) -> DiscoveredDevice? {
            guard case .service(let name, let type, let domain, _) = result.endpoint else {
                return nil
            }
            let safeName = String(
                name.unicodeScalars.filter {
                    !CharacterSet.controlCharacters.contains($0)
                }.prefix(100)
            ).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !safeName.isEmpty else { return nil }
            let safeDomain = String(domain.prefix(120))
            let safeType = String(type.prefix(80))
            let id = "\(safeName)|\(safeType)|\(safeDomain)"
            // The TXT record is read for the three fields the pairing check needs
            // and nothing else. A device that publishes no tag still appears, with
            // `authTag` nil, so it can be listed without being promoted.
            var txt: [String: String] = [:]
            if case let .bonjour(record) = result.metadata {
                for key in ["identifier", "authTag", "ver", "model"] {
                    if let value = record[key] { txt[key] = value }
                }
            }
            let advertisement = RemotePairingAdvertisement(
                identifier: txt["identifier"] ?? safeName, txtRecord: txt)
            return DiscoveredDevice(
                id: id, serviceName: safeName,
                serviceType: safeType, domain: safeDomain,
                authTag: advertisement.authTag,
                peerIdentifier: txt["identifier"],
                advertisementIdentifier: txt["identifier"],
                advertisementAuthTag: txt["authTag"])
        }

        private func merge(_ devices: [DiscoveredDevice], generation: UInt64) {
            lock.lock()
            guard self.generation == generation, continuation != nil, !finished else {
                lock.unlock()
                return
            }
            // NWBrowser supplies the current result set; replace the snapshot
            // so removals do not leave stale, apparently-nearby entries.
            found = DeviceDiscoverySnapshot.replacing(found, with: devices)
            lock.unlock()
        }

        private func snapshot() -> [DiscoveredDevice] {
            lock.lock()
            defer { lock.unlock() }
            return found.values.sorted {
                $0.serviceName.localizedCaseInsensitiveCompare($1.serviceName) == .orderedAscending
            }
        }
    #endif

    private func finish(
        _ result: Result<[DiscoveredDevice], Error>,
        generation expectedGeneration: UInt64? = nil
    ) {
        lock.lock()
        guard (expectedGeneration.map { $0 == generation } ?? true),
            let continuation, !finished
        else {
            lock.unlock()
            return
        }
        finished = true
        self.continuation = nil
        #if canImport(Network)
            let browser = self.browser
            self.browser = nil
        #endif
        lock.unlock()
        #if canImport(Network)
            browser?.cancel()
        #endif
        continuation.resume(with: result)
    }
}

#if canImport(Network)
    public extension DiscoveredDevice {
        /// Reconstructs the Bonjour service endpoint for the live control channel.
        /// This is a locator only; Pair-Verify must still authenticate the peer.
        var remotePairingEndpoint: NWEndpoint {
            .service(
                name: serviceName,
                type: serviceType,
                domain: domain,
                interface: nil
            )
        }
    }
#endif
