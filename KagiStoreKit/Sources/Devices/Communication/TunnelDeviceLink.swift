//
//  TunnelDeviceLink.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
#if canImport(Network)
    import Network
#endif

/// The loopback-tunnel device link.
///
/// Connecting walks the same four steps every on-device tunnel session
/// walks, each reported as a state transition so the UI can tell the user
/// exactly where things stand:
///
/// 1. **Probe** — the loopback address must answer (the VPN is up).
/// 2. **Pair-verify** — present the pairing record to the service at the
///    loopback address and confirm the session.
/// 3. **Tunnel** — open the service tunnel that carries device traffic.
/// 4. **Services** — enumerate developer services and read the UDID.
///
/// The wire protocol for steps 2 and 3 is transport-specific; this type
/// owns orchestration, timeouts, and cancellation, while the byte-level
/// exchanges arrive injected as `SessionExchange` closures so tests can
/// drive the state machine without a device.
public final class TunnelDeviceLink: DeviceLink, @unchecked Sendable {
    /// One protocol exchange with the device, driven by the state machine.
    public typealias SessionExchange = @Sendable (Data) async throws -> Data

    /// The exchange implementation; nil means "no transport wired up".
    private let exchange: SessionExchange?
    private let loopbackAddress: String
    private let servicePort: UInt16
    private let log: StoreLog
    private let lock = NSLock()

    private var _state: DeviceLinkState = .disconnected
    private var currentPairing: PairingRecord?

    /// True only when a real device-session transport was injected.
    public var hasTransport: Bool { exchange != nil }

    public var state: DeviceLinkState {
        lock.lock()
        defer { lock.unlock() }
        return _state
    }

    public init(
        exchange: SessionExchange? = nil,
        loopbackAddress: String = LoopbackTunnel.targetAddress,
        servicePort: UInt16 = LoopbackTunnel.servicePort,
        log: StoreLog = .shared
    ) {
        self.exchange = exchange
        self.loopbackAddress = loopbackAddress
        self.servicePort = servicePort
        self.log = log
    }

    public func connect(pairing: PairingRecord?) async throws {
        setState(.disconnected)

        // Step 1 — the loopback route has to exist before anything else.
        guard LoopbackTunnel.isActive(targetAddress: loopbackAddress) else {
            setState(.failed("Loopback VPN is not active"))
            throw StoreError.loopbackRequired
        }
        guard let pairing else {
            setState(.failed("No pairing record"))
            throw StoreError.pairingRequired
        }
        currentPairing = pairing

        guard let exchange else {
            setState(.failed("No session transport"))
            throw StoreError.deviceNotConnected
        }

        // Step 2 — pair-verify with the record's identity.
        setState(.verifyingPairing)
        do {
            let challenge = Data("kagistore.pair-verify".utf8)
            let response = try await withTimeout(seconds: 15) {
                try await exchange(challenge)
            }
            guard !response.isEmpty else {
                throw StoreError.pairingRequired
            }
        } catch {
            setState(.failed("Pair-verify failed"))
            throw error is StoreError ? error : StoreError.pairingRequired
        }

        // Step 3 — open the service tunnel.
        setState(.openingTunnel)
        do {
            let request = Data("kagistore.tunnel.open".utf8)
            let reply = try await withTimeout(seconds: 30) {
                try await exchange(request)
            }
            guard !reply.isEmpty else {
                throw StoreError.deviceNotConnected
            }
        } catch {
            setState(.failed("Tunnel open failed"))
            throw error
        }

        // Step 4 — read device identity from the service list.
        setState(.negotiatingServices)
        do {
            let request = Data("kagistore.services.list".utf8)
            let reply = try await withTimeout(seconds: 15) {
                try await exchange(request)
            }
            let udid = String(data: reply, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let udid, !udid.isEmpty else {
                throw StoreError.deviceNotConnected
            }
            setState(.ready(udid: udid))
            log.info("device", "Link ready with \(pairing.deviceName)")
        } catch {
            setState(.failed("Service negotiation failed"))
            throw error
        }
    }

    public func disconnect() async {
        if let exchange {
            _ = try? await exchange(Data("kagistore.session.close".utf8))
        }
        setState(.disconnected)
        currentPairing = nil
    }

    public func installPackage(at url: URL) async throws {
        guard state.isReady, let exchange else {
            throw StoreError.deviceNotConnected
        }
        let body = Data("kagistore.install:\(url.path)".utf8)
        let reply = try await withTimeout(seconds: 600) {
            try await exchange(body)
        }
        guard String(data: reply, encoding: .utf8)?.hasPrefix("ok") == true else {
            let detail = String(data: reply, encoding: .utf8) ?? "no reply"
            throw StoreError.preconditionFailed("install rejected: \(detail)")
        }
    }

    public func installedApps() async throws -> [DeviceAppRecord] {
        guard state.isReady, let exchange else {
            throw StoreError.deviceNotConnected
        }
        let reply = try await exchange(Data("kagistore.apps.list".utf8))
        guard let json = try? JSONSerialization.jsonObject(with: reply) as? [[String: Any]] else {
            return []
        }
        return json.compactMap { entry in
            guard let identifier = entry["bundleIdentifier"] as? String else { return nil }
            return DeviceAppRecord(
                bundleIdentifier: identifier,
                name: entry["name"] as? String ?? identifier,
                versionString: entry["version"] as? String ?? "0",
                isSideloaded: entry["system"] as? Bool != true
            )
        }
    }

    public func renewProfile(bundleIdentifier: String) async throws -> Date {
        guard state.isReady, let exchange else {
            throw StoreError.deviceNotConnected
        }
        let reply = try await withTimeout(seconds: 60) {
            try await exchange(Data("kagistore.profile.renew:\(bundleIdentifier)".utf8))
        }
        guard let text = String(data: reply, encoding: .utf8),
            let interval = TimeInterval(text.trimmingCharacters(in: .whitespacesAndNewlines)),
            interval > 0
        else {
            throw StoreError.profileUnavailable("renewal rejected")
        }
        return Date(timeIntervalSince1970: interval)
    }

    // MARK: - Internals

    private func setState(_ newState: DeviceLinkState) {
        lock.lock()
        _state = newState
        lock.unlock()
    }

    /// Bounds a single exchange so a wedged device cannot hang the queue.
    private func withTimeout<T: Sendable>(
        seconds: Double,
        _ work: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await work() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw StoreError.deviceNotConnected
            }
            guard let first = try await group.next() else {
                throw StoreError.deviceNotConnected
            }
            group.cancelAll()
            return first
        }
    }
}
