// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Network
import Observation

@MainActor @Observable
final class CellularDownloadMonitor {
    private(set) var isUsingCellular = false
    private(set) var isUsingWiFi = false
    private(set) var isConnected = false
    private(set) var hasResolvedPath = false
    private(set) var networkRevision = 0
    @ObservationIgnored private var lastPathSignature: String?
    @ObservationIgnored private let monitor = NWPathMonitor()
    @ObservationIgnored private let queue = DispatchQueue(label: "discover.network-path")
    @ObservationIgnored private var isStarted = false

    func start() {
        guard !isStarted else { return }
        isStarted = true
        monitor.pathUpdateHandler = { [weak self] path in
            let usesCellular = path.status == .satisfied && path.usesInterfaceType(.cellular)
            let usesWiFi = path.status == .satisfied && path.usesInterfaceType(.wifi)
            let isConnected = path.status == .satisfied
            let signature = "\(path.status == .satisfied):\(usesCellular):\(usesWiFi)"
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let lastPathSignature, lastPathSignature != signature {
                    networkRevision += 1
                }
                lastPathSignature = signature
                isUsingCellular = usesCellular
                isUsingWiFi = usesWiFi
                self.isConnected = isConnected
                hasResolvedPath = true
            }
        }
        monitor.start(queue: queue)
    }

    func stop() {
        guard isStarted else { return }
        isStarted = false
        monitor.cancel()
    }
}
