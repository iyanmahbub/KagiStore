//
//  ConnectionHealerModel.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import KagiStoreKit
import Network
#if canImport(UIKit)
    import UIKit
#endif

/// Runs the four connection checks in order and performs the fix the user picks.
///
/// Each check reports only the evidence it actually measures: network path availability
/// comes from a path monitor, pairing checks inspect imported records, the tunnel check
/// tests the local loopback listener (not the remote device), and Anisette latency comes
/// from the same timed provider call a sign-in makes. A failure never aborts the
/// run — the remaining checks still report, because "no network" and "no server"
/// have different fixes and a person should see both.
///
/// The probes are stored, not baked in, so the screen can create the model before
/// its environment objects exist and hand it the stores in `.task`. Pairing checks
/// validate stored credentials only; a local loopback listener does not prove an
/// authenticated upstream device session. The default
/// probes answer "waiting": running an unconfigured model reports nothing rather
/// than claiming a check passed.
@MainActor
final class ConnectionHealerModel: ObservableObject {
    /// Probes run on the main actor: they read the stores, and each one only
    /// awaits the measurement itself.
    typealias Probe = @MainActor () async -> ConnectionCheck

    @Published private(set) var checklist = ConnectionChecklist()
    @Published private(set) var isRunning = false
    @Published private(set) var latencies: [AnisetteLatencyRanking.Measurement] = []
    /// The server the wizard switched to, for the confirmation line.
    @Published private(set) var switchedTo: URL?
    @Published private(set) var lastRunFinished = false

    private var box = ProbeBox()
    private var networkProbe: Probe = { ConnectionCheck(kind: .network) }
    private var pairingProbe: Probe = { ConnectionCheck(kind: .pairing) }
    private var tunnelProbe: Probe = { ConnectionCheck(kind: .tunnel) }
    private var anisetteProbe: Probe = { ConnectionCheck(kind: .anisette) }

    init() {}

    /// Wires the model to the app's real stores. Called once, from `.task`.
    func configure(
        pairingStore: PairingStore,
        settingsStore: SettingsStore,
        loopback: LoopbackResponderModel,
        environment: AppEnvironment
    ) {
        let probeBox = ProbeBox()
        box = probeBox
        networkProbe = { await ConnectionProbes.network() }
        pairingProbe = { ConnectionProbes.pairing(pairingStore) }
        tunnelProbe = { await ConnectionProbes.tunnel(loopback: loopback) }
        anisetteProbe = {
            let result = await ConnectionProbes.anisette(
                configured: settingsStore.anisetteServerURL,
                saved: AnisetteEndpointBookmark.saved,
                environment: environment)
            probeBox.latencies = result.measurements
            probeBox.switchedTo = result.shouldSwitch ? result.best?.serverURL : nil
            if let best = result.best, result.shouldSwitch {
                settingsStore.anisetteServerURL = best.serverURL
            }
            return result.check
        }
    }

    /// Walks the checklist from the top, in order.
    func run() async {
        guard !isRunning else { return }
        isRunning = true
        switchedTo = nil
        latencies = []
        box.switchedTo = nil
        box.latencies = []
        checklist.reset()
        FirstPathObserver.shared.invalidate()
        defer {
            isRunning = false
            lastRunFinished = true
        }

        checklist[.network].settle(.running, detail: "Checking the network…")
        checklist[.network] = await networkProbe()

        checklist[.pairing].settle(.running, detail: "Checking pairing records…")
        checklist[.pairing] = await pairingProbe()

        checklist[.tunnel].settle(.running, detail: "Checking 127.0.0.1:51820…")
        checklist[.tunnel] = await tunnelProbe()

        checklist[.anisette].settle(.running, detail: "Measuring the Anisette server…")
        checklist[.anisette] = await anisetteProbe()

        latencies = box.latencies
        switchedTo = box.switchedTo
    }

    /// Re-runs only the network check after the user joins a network.
    func recheckNetwork() async {
        FirstPathObserver.shared.invalidate()
        checklist[.network].settle(.running, detail: "Checking the network…")
        checklist[.network] = await networkProbe()
    }
}

/// What the probes learned that the model should publish.
@MainActor
final class ProbeBox {
    var latencies: [AnisetteLatencyRanking.Measurement] = []
    var switchedTo: URL?
}

/// A small saved list of Anisette endpoints, read from the same defaults key the
/// server sheet writes so the wizard ranks what the user actually saved.
enum AnisetteEndpointBookmark {
    static let defaultsKey = "anisetteSavedServerURLs"

    static var saved: [URL] {
        let raw = UserDefaults.standard.string(forKey: defaultsKey) ?? ""
        return raw
            .split(separator: "\n")
            .compactMap { AnisetteServerURL.validatedServerURL(String($0)) }
    }
}

/// The measurements behind each check. Kept apart from the model so the model has
/// no sockets in it and the probes can be read in one place.
@MainActor
@MainActor
enum ConnectionProbes {
    /// Reachability with an interface name.
    static func network() async -> ConnectionCheck {
        let path = await FirstPathObserver.shared.currentPath(timeout: 3)
        guard let path, path.isSatisfied else {
            return ConnectionCheck(
                kind: .network,
                verdict: .failed,
                detail: "No usable network path is available on this device.",
                remedy: "Join a Wi-Fi network or turn on Personal Hotspot.")
        }
        if path.isExpensive {
            return ConnectionCheck(
                kind: .network,
                verdict: .warning,
                detail:
                    "Connected over an expensive network path. Signing downloads may use metered data."
            )
        }
        if path.isWiFi {
            return ConnectionCheck(kind: .network, verdict: .passed, detail: "A Wi-Fi network path is available.")
        }
        return ConnectionCheck(
            kind: .network, verdict: .passed, detail: "A network path is available.")
    }

    /// Checks whether imported pairing records are structurally usable; it cannot authenticate a session.
    static func pairing(_ store: PairingStore) -> ConnectionCheck {
        guard !store.records.isEmpty else {
            return ConnectionCheck(
                kind: .pairing,
                verdict: .failed,
                detail: "No pairing record has been imported.",
                remedy: "Import a pairing file.")
        }
        let usable = store.records.filter { !store.isUnusable($0) }
        guard !usable.isEmpty else {
            return ConnectionCheck(
                kind: .pairing,
                verdict: .failed,
                detail: "Every pairing record has expired or lost its identity.",
                remedy: "Import a fresh pairing file.")
        }
        return ConnectionCheck(
            kind: .pairing,
            verdict: .warning,
            detail: "\(usable.count) pairing record(s) are stored and structurally usable, but no live device session has been authenticated.",
            remedy: "A pairing record alone cannot connect or install. Wait for the live device transport to be available.")
    }

    /// Checks the local UDP responder and the Noise engine self-test.
    /// This is a local diagnostic only, not a remote device connection.
    static func tunnel(loopback: LoopbackResponderModel) async -> ConnectionCheck {
        await loopback.refresh()
        guard loopback.status.isRunning else {
            return ConnectionCheck(
                kind: .tunnel,
                verdict: .failed,
                detail: "The local UDP responder is not listening on 127.0.0.1:51820.",
                remedy: "Start the local loopback responder, then run the check again.")
        }
        guard LoopbackTunnelProbe.handshakeRoundTrips else {
            return ConnectionCheck(
                kind: .tunnel,
                verdict: .failed,
                detail: "The local Noise handshake self-test failed.",
                remedy: "Restart the local responder and inspect its diagnostic log.")
        }
        return ConnectionCheck(
            kind: .tunnel,
            verdict: .warning,
            detail: "The local UDP responder is listening and its in-process Noise self-test passes. It does not connect to a remote device.",
            remedy: "A separate authenticated RemotePairing/RSD transport is still required for device operations.")
    }


    struct AnisetteResult {
        let check: ConnectionCheck
        let best: AnisetteLatencyRanking.Measurement?
        let shouldSwitch: Bool
        let measurements: [AnisetteLatencyRanking.Measurement]
    }

    /// Times every configured server and reports the fastest.
    static func anisette(
        configured: URL?,
        saved: [URL],
        environment: AppEnvironment
    ) async -> AnisetteResult {
        var candidates: [URL] = []
        if let configured { candidates.append(configured) }
        for url in saved where !candidates.contains(url) { candidates.append(url) }
        guard !candidates.isEmpty else {
            return AnisetteResult(
                check: ConnectionCheck(
                    kind: .anisette,
                    verdict: .failed,
                    detail: "No Anisette server is configured.",
                    remedy: "Choose an Anisette server."),
                best: nil,
                shouldSwitch: false,
                measurements: [])
        }

        var measurements: [AnisetteLatencyRanking.Measurement] = []
        for url in candidates.prefix(6) {
            let milliseconds = await measureAnisette(url: url, environment: environment)
            measurements.append(.init(serverURL: url, milliseconds: milliseconds))
        }

        let best = AnisetteLatencyRanking.fastest(among: measurements, current: configured)
        let shouldSwitch = AnisetteLatencyRanking.shouldSwitch(
            among: measurements, current: configured)

        guard let best, let bestMilliseconds = best.milliseconds else {
            return AnisetteResult(
                check: ConnectionCheck(
                    kind: .anisette,
                    verdict: .failed,
                    detail: "No configured Anisette server responded.",
                    remedy: "Choose a different Anisette server."),
                best: nil,
                shouldSwitch: false,
                measurements: measurements)
        }

        let verdict: ConnectionCheck.Verdict = bestMilliseconds > 1_500 ? .warning : .passed
        let host = best.serverURL.host ?? "the configured server"
        let base =
            bestMilliseconds > 1_500
            ? "\(host) answers in \(bestMilliseconds) ms, which is slow enough to time out mid-sign-in."
            : "\(host) answers in \(bestMilliseconds) ms."
        // A switch only happens when there is something better than what is set,
        // and the detail says so: an unexplained setting change is a bug report.
        let detail = shouldSwitch ? base + " Switched to it." : base
        return AnisetteResult(
            check: ConnectionCheck(
                kind: .anisette,
                verdict: verdict,
                detail: detail,
                remedy: bestMilliseconds > 1_500 ? "Switch Anisette server." : nil),
            best: best,
            shouldSwitch: shouldSwitch,
            measurements: measurements)
    }

    /// One timed provider call. A failure is recorded as "no response" rather
    /// than propagated: the ranking only cares that it did not answer.
    static func measureAnisette(url: URL, environment: AppEnvironment) async -> Int? {
        let started = Date.now
        do {
            let provider = ProvisionedAnisetteProvider(
                serverURL: url,
                vault: environment.credentialVault,
                deviceName: UIDeviceName.current)
            _ = try await provider.headers()
            return max(0, Int(Date.now.timeIntervalSince(started) * 1_000))
        } catch {
            return nil
        }
    }
}

/// What a path snapshot has to answer, as plain values.
///
/// `NWPath` is a live object owned by the monitor; the three facts below are what
/// the checks need, so they cross the continuation as values and the monitor is
/// cancelled before anything reads them.
struct PathFacts: Sendable, Equatable {
    let isSatisfied: Bool
    let isExpensive: Bool
    let isWiFi: Bool
}

/// One path-monitor snapshot, shared so a burst of checks does not build a
/// monitor per row.
@MainActor
final class FirstPathObserver {
    static let shared = FirstPathObserver()
    private var cached: PathFacts?

    func currentPath(timeout: TimeInterval) async -> PathFacts? {
        if let cached { return cached }
        let monitor = NWPathMonitor()
        let queue = DispatchQueue(label: "com.kagistore.connectionprobe.path")
        monitor.start(queue: queue)
        defer { monitor.cancel() }
        let path: PathFacts? = await withCheckedContinuation { continuation in
            let once = PathOnce(continuation: continuation)
            monitor.pathUpdateHandler = { path in
                once.resume(
                    PathFacts(
                        isSatisfied: path.status == .satisfied,
                        isExpensive: path.isExpensive,
                        isWiFi: path.usesInterfaceType(.wifi)))
            }
            queue.asyncAfter(deadline: .now() + timeout) { once.resume(nil) }
        }
        cached = path
        return path
    }

    /// A network change invalidates the snapshot.
    func invalidate() {
        cached = nil
    }
}

/// Resolves a path update once, whichever arrives first.
private final class PathOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<PathFacts?, Never>?

    init(continuation: CheckedContinuation<PathFacts?, Never>) {
        self.continuation = continuation
    }

    func resume(_ path: PathFacts?) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(returning: path)
    }
}

/// The device name without importing UIKit at every call site.
enum UIDeviceName {
    @MainActor static var current: String {
        #if canImport(UIKit)
            return UIDevice.current.name
        #else
            return "KagiStore"
        #endif
    }
}

