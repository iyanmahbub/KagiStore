// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreNetwork
import Storage

/// Sequences debugserver startup and process-control entitlement over an authorized pairing tunnel.
struct JITEnablerService: Sendable {
    private let client: JITDebuggerClient

    init(client: JITDebuggerClient) {
        self.client = client
    }

    init(transport: any JITCommandTransport, host: String = AFCTunnelInstaller.defaultHost) {
        self.client = JITDebuggerClient(transport: transport, host: host)
    }

    /// Requests JIT for one bundle identifier using a validated pairing record.
    func enableJIT(bundleIdentifier: String, pairingData: Data) async throws {
        guard JITDebuggerClient.isValidBundleIdentifier(bundleIdentifier) else {
            throw KagiError.invalidInput("Enter a valid app bundle identifier before enabling JIT.")
        }
        // Validating here keeps the user-facing error specific to the pairing file.
        _ = try PairingFileValidator.validate(pairingData)
        _ = try await client.enableJIT(
            for: JITDebuggerClient.LaunchRequest(bundleIdentifier: bundleIdentifier),
            pairingData: pairingData
        )
    }

    /// Copies and validates a local JITProbe JSON result before it enters diagnostics storage.
    /// The report remains on-device and is scoped to the network revision it observed.
    static func importProbeReport(from sourceURL: URL, to directory: URL) throws -> URL {
        let staged = try SecurityScopedFileCopier.copy(from: sourceURL, to: directory)
        do {
            let data = try Data(contentsOf: staged, options: [.mappedIfSafe])
            guard JITProbeReportParser.parse(data) != nil else {
                throw KagiError.invalidInput("The selected file is not a valid JITProbe JSON report.")
            }
            return staged
        } catch {
            try? FileManager.default.removeItem(at: staged)
            throw error
        }
    }

    /// Builds the app-container launch URL that carries the `jit` flag once a session exists.
    func launchURL(
        bundleIdentifier: String,
        scriptSource: String? = nil,
        variant: AppContainerHost = .primary
    ) throws -> URL {
        try AppContainerBridge.jitLaunchURL(
            bundleIdentifier: bundleIdentifier,
            scriptSource: scriptSource,
            variant: variant
        )
    }
}
