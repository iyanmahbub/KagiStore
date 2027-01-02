//
//  LoopbackResponderModel.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import KagiStoreKit

/// Settings › Loopback responder.
///
/// The responder is a real UDP socket with a real handshake, so this model owns
/// its lifecycle rather than describing it: starting it here is what makes
/// `127.0.0.1:51820` answer, and the status line is the responder's own words.
/// Nothing here reads the Keychain or the disk in `init` — the identity is only
/// touched when the user asks for a profile.
@MainActor
final class LoopbackResponderModel: ObservableObject {
    /// One listener shared by Settings, onboarding and connection diagnostics.
    static let shared = LoopbackResponderModel()
    /// The responder's state, plus the two exported profile files.
    @Published private(set) var status: LoopbackTunnelServer.Status = .stopped
    @Published private(set) var standardProfileURL: URL?
    @Published private(set) var yamlProfileURL: URL?
    @Published private(set) var brandName = "KagiStore"
    @Published var isEnabled = false
    @Published private(set) var isBusy = false

    private let server: LoopbackTunnelServer

    init(server: LoopbackTunnelServer = LoopbackTunnelServer()) {
        self.server = server
    }

    /// The current status, read from the actor.
    func refresh() async {
        status = await server.status()
        isEnabled = status.isRunning
    }

    /// Starts or stops the responder, keeping the toggle honest either way.
    func setEnabled(_ enabled: Bool) async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        isEnabled = enabled
        if enabled {
            do {
                // `start()` suspends until the socket is ready, so the status
                // below is the listener's own answer, not an assumption.
                try await server.start()
            } catch {
                // A bind conflict is not an exception the user can act on, it is
                // a port to free; the responder names it and the toggle goes back.
                let current = await server.status()
                status = current == .stopped ? .failed(error.localizedDescription) : current
                isEnabled = false
                return
            }
        } else {
            await server.stop()
        }
        status = await server.status()
        isEnabled = status.isRunning
    }

    /// Writes the WireGuard-format profile beside the responder's identity.
    func exportStandardProfile() async {
        isBusy = true
        defer { isBusy = false }
        do {
            let identity = try await server.identity()
            standardProfileURL = try identity.exportStandardConfiguration(brandName: brandName)
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    /// Writes the Clash-format profile for clients that read rules.
    func exportYAMLProfile() {
        isBusy = true
        defer { isBusy = false }
        do {
            yamlProfileURL = try LoopbackYAMLProfile.export(brandName: brandName)
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    /// The name the exported files carry. Read once, off the main actor's body.
    func loadBrandName() async {
        let name = await Task.detached { () -> String in
            (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String)
                ?? "KagiStore"
        }.value
        brandName = name
    }
}
