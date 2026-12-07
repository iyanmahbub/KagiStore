// Copyright (c) KagiStore. All rights reserved.

import CoreDomain
import Foundation
import InstallerEngine

/// Sequences debugserver startup and process-control entitlement over an authorized pairing tunnel.
struct JITEnablerService: Sendable {
    private let transport: any JITCommandTransport
    private let host: String

    init(transport: any JITCommandTransport, host: String = AFCTunnelInstaller.defaultHost) {
        self.transport = transport
        self.host = host
    }

    func enableJIT(bundleIdentifier: String, pairingData: Data) async throws {
        guard Self.isValidBundleIdentifier(bundleIdentifier) else {
            throw KagiError.invalidInput("Enter a valid app bundle identifier before enabling JIT.")
        }
        let pairingRecord = try PairingFileValidator.validate(pairingData)
        try await transport.startDebugServer(
            bundleIdentifier: bundleIdentifier,
            pairingRecord: pairingRecord,
            host: host
        )
        try await transport.enableProcessControl(bundleIdentifier: bundleIdentifier, host: host)
    }

    private static func isValidBundleIdentifier(_ value: String) -> Bool {
        let components = value.split(separator: ".", omittingEmptySubsequences: false)
        guard components.count >= 2 else { return false }
        return components.allSatisfy { component in
            !component.isEmpty && component.allSatisfy { character in
                character.isASCII && (character.isLetter || character.isNumber || character == "-")
            }
        }
    }
}

/// Default transport reports the missing device-service bridge instead of claiming JIT succeeded.
struct UnavailableJITCommandTransport: JITCommandTransport {
    func startDebugServer(bundleIdentifier: String, pairingRecord: PairingFileRecord, host: String) async throws {
        throw KagiError.unavailable("A debugserver pairing-tunnel provider is not configured for this build.")
    }

    func enableProcessControl(bundleIdentifier: String, host: String) async throws {
        throw KagiError.unavailable("A process-control pairing-tunnel provider is not configured for this build.")
    }
}
