// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreMachO
@preconcurrency import Network

import KagiStoreMachO
import Foundation
@preconcurrency import Network

/// Performs a short TCP reachability check for the local device tunnel endpoint.
public actor TunnelHeartbeatChecker {
    private let queue = DispatchQueue(label: "com.kagistore.device-tunnel-heartbeat")
    private let host = NWEndpoint.Host("10.7.1.1")
    private let portValue: UInt16 = 62_078

    public init() {}

    public func isAvailable(timeout: TimeInterval = 1.5) async -> Bool {
        guard let port = NWEndpoint.Port(rawValue: portValue) else { return false }
        let connection = NWConnection(host: host, port: port, using: .tcp)
        return await withCheckedContinuation { continuation in
            let completion = TunnelProbeCompletion(continuation)
            connection.stateUpdateHandler = TunnelHeartbeatNetworkCallbacks.stateUpdate(
                for: connection,
                box: completion
            )
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + max(0.1, timeout)) {
                completion.finish(false)
                connection.cancel()
            }
        }
    }
}

private final class TunnelProbeCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Bool, Never>?

    init(_ continuation: CheckedContinuation<Bool, Never>) {
        self.continuation = continuation
    }

    func finish(_ isAvailable: Bool) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(returning: isAvailable)
    }
}

private enum TunnelHeartbeatNetworkCallbacks {
    nonisolated static func stateUpdate(
        for connection: NWConnection,
        box: TunnelProbeCompletion
    ) -> @Sendable (NWConnection.State) -> Void {
        { state in
            switch state {
            case .ready:
                box.finish(true)
                connection.cancel()
            case .failed, .cancelled:
                box.finish(false)
            default:
                break
            }
        }
    }
}
