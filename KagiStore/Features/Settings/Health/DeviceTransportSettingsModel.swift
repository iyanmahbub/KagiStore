//
//  DeviceTransportSettingsModel.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Combine
import Foundation
import KagiStoreKit

/// Settings › Device connection and Wi-Fi transfer.
///
/// The two settings share a question: which paths off this phone are open? The
/// loopback bridge is a file the user hands to a tunnel client; the file server
/// is a listener with a password. Neither is started here — the model decides
/// what is offered, and every exportable file comes from the backend that will
/// use it, so the text a user copies is the text the app relies on.
@MainActor
final class DeviceTransportSettingsModel: ObservableObject {
    /// A configuration file the user can export or copy.
    struct ExportedProfile: Identifiable, Equatable {
        let name: String
        let text: String

        var id: String { name }
    }

    /// What the local file server is doing.
    enum FileServerState: Equatable {
        case stopped
        case running(port: UInt16, requiresPassword: Bool)

        var isRunning: Bool {
            if case .running = self { return true }
            return false
        }

        var summary: String {
            switch self {
            case .stopped: return "Off — nothing is listening."
            case .running(let port, let requiresPassword):
                return "Listening on \(port)"
                    + (requiresPassword ? " with a password." : " with no password.")
            }
        }
    }

    @Published var fileServerEnabled = false
    @Published private(set) var fileServerState: FileServerState = .stopped
    /// Whether a password has been set for the server. A server with no password
    /// is only offered on loopback.
    @Published private(set) var fileServerHasPassword = false
    @Published private(set) var lastDiscoverySummary: String?

    /// The loopback configuration files, generated from `LoopbackProxy`.
    var loopbackProfiles: [ExportedProfile] {
        LoopbackProxy.Flavor.allCases.map { flavour in
            let proxy = LoopbackProxy.standard(flavour)
            return ExportedProfile(name: proxy.fileName, text: proxy.configurationText())
        }
    }

    /// The two clients the profiles are written for, and what each file is.
    var loopbackExplanation: String {
        let proxy = LoopbackProxy.standard(.clash)
        return
            "The bridge listens on \(proxy.endpoint) and forwards to "
            + "\(proxy.upstreamHost):\(proxy.upstreamPort). \(LoopbackProxy.Flavor.clash.fileName) "
            + "is for Clash Mi/Meta clients; \(LoopbackProxy.Flavor.wireguard.fileName) carries the "
            + "same forwarding table for WireGuard clients."
    }

    /// What the toggle would start, or why it will not.
    enum ServerConfiguration: Equatable {
        case ready(LocalFileTransferServer)
        case refused(reason: String)
    }

    /// The server configuration the toggle would start.
    ///
    /// A password is required for anything but loopback, because a listener on
    /// the local network with no credential is an open door.
    func serverConfiguration(port: UInt16 = 8_080) -> ServerConfiguration {
        guard fileServerHasPassword else {
            return .refused(
                reason:
                    "Set a password first: the server is reachable from the network, and an "
                    + "unauthenticated upload endpoint accepts anything.")
        }
        return .ready(LocalFileTransferServer(port: port))
    }

    func update(fileServerState: FileServerState, hasPassword: Bool) {
        self.fileServerState = fileServerState
        self.fileServerHasPassword = hasPassword
        if !fileServerState.isRunning { fileServerEnabled = false }
    }

    /// The routes the router would try, with the reasons for the rest.
    func transportDecision(_ evidence: DeviceTransportRouter.Evidence) -> DeviceTransportRouter.Decision {
        DeviceTransportRouter.route(evidence)
    }

    /// Records what a subnet sweep found.
    func record(discovery hosts: [String]) {
        guard !hosts.isEmpty else {
            lastDiscoverySummary =
                "No device answered on the swept addresses. Join the same network, or use the "
                + "loopback bridge."
            return
        }
        lastDiscoverySummary =
            "\(hosts.count) device(s) answered: " + hosts.joined(separator: ", ")
    }

    /// What the row says about the file server's URL, when it is running.
    var fileServerURLText: String? {
        guard case .running(let port, _) = fileServerState else { return nil }
        return "http://<this phone's address>:\(port)/"
    }
}
