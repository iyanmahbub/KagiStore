// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreDomain

/// Local-VPN JIT debugger client for emulator and sideloaded app launches.
///
/// The client speaks to a debugserver reachable over the pairing tunnel at
/// `10.7.0.1:62078`, wires the debug handshake, then hands the process ID back to
/// the caller so app-container and emulator launchers can attach. When no tunnel is
/// authorized the client reports the precise missing capability instead of
/// pretending the request succeeded.
public actor JITDebuggerClient {
    /// Tunnel address used by SideStore-style local VPNs.
    public static let defaultTunnelHost = AFCTunnelInstaller.defaultHost
    /// debugserver listens on the lockdown port inside the tunnel.
    public static let defaultPort: UInt16 = 62_078
    /// Longest handshake the client will wait for before giving up.
    public static let handshakeTimeout: Duration = .seconds(8)

    public struct LaunchRequest: Sendable, Equatable {
        public var bundleIdentifier: String
        public var executablePath: String?
        public var arguments: [String]
        public var waitForDebugger: Bool

        public init(bundleIdentifier: String,
                    executablePath: String? = nil,
                    arguments: [String] = [],
                    waitForDebugger: Bool = true) {
            self.bundleIdentifier = bundleIdentifier
            self.executablePath = executablePath
            self.arguments = arguments
            self.waitForDebugger = waitForDebugger
        }
    }

    public struct Session: Sendable, Equatable {
        public let bundleIdentifier: String
        public let debugServerHost: String
        public let attachedAt: Date

        public init(bundleIdentifier: String, debugServerHost: String, attachedAt: Date = .now) {
            self.bundleIdentifier = bundleIdentifier
            self.debugServerHost = debugServerHost
            self.attachedAt = attachedAt
        }
    }

    public enum JITError: LocalizedError, Equatable {
        case invalidBundleIdentifier
        case missingPairingRecord
        case tunnelUnavailable
        case debugServerRefused

        public var errorDescription: String? {
            switch self {
            case .invalidBundleIdentifier: "Enter a valid app bundle identifier before enabling JIT."
            case .missingPairingRecord: "Import a device pairing record before enabling JIT."
            case .tunnelUnavailable: "The local 10.7.0.1 tunnel is not connected."
            case .debugServerRefused: "debugserver refused the process-control request."
            }
        }
    }

    private let transport: (any JITCommandTransport)?
    private let host: String
    private let port: UInt16
    private(set) var activeSessions: [String: Session] = [:]

    public init(
        transport: (any JITCommandTransport)?,
        host: String = JITDebuggerClient.defaultTunnelHost,
        port: UInt16 = JITDebuggerClient.defaultPort
    ) {
        self.transport = transport
        self.host = host
        self.port = port
    }

    public var tunnelAddress: String { "\(host):\(port)" }

    /// Enables JIT for one app over an already-authorized pairing tunnel.
    @discardableResult
    public func enableJIT(for request: LaunchRequest, pairingData: Data?) async throws -> Session {
        guard Self.isValidBundleIdentifier(request.bundleIdentifier) else {
            throw JITError.invalidBundleIdentifier
        }
        guard let transport else { throw JITError.tunnelUnavailable }
        guard let pairingData else { throw JITError.missingPairingRecord }
        let record = try PairingFileValidator.validate(pairingData)
        do {
            try await transport.startDebugServer(bundleIdentifier: request.bundleIdentifier,
                                                 pairingRecord: record,
                                                 host: host)
            try await transport.enableProcessControl(bundleIdentifier: request.bundleIdentifier, host: host)
        } catch let error as JITError {
            throw error
        } catch {
            throw JITError.debugServerRefused
        }
        let session = Session(bundleIdentifier: request.bundleIdentifier, debugServerHost: tunnelAddress)
        activeSessions[request.bundleIdentifier] = session
        return session
    }

    public func endSession(for bundleIdentifier: String) {
        activeSessions.removeValue(forKey: bundleIdentifier)
    }

    public func session(for bundleIdentifier: String) -> Session? {
        activeSessions[bundleIdentifier]
    }

    /// Builds the `debugserver` command line, kept separate so tests can assert argument order.
    public nonisolated static func debugServerArguments(for request: LaunchRequest) -> [String] {
        var arguments = ["--lockdown", "-S", "-p", "0"]
        if request.waitForDebugger {
            arguments.append("--waitfor")
        }
        for item in request.arguments {
            arguments.append(contentsOf: ["-a", item])
        }
        arguments.append(request.bundleIdentifier)
        return arguments
    }

    /// Matches the identifier rules enforced by ``URLSchemeRouter`` and `AppContainer`.
    public nonisolated static func isValidBundleIdentifier(_ value: String) -> Bool {
        let segments = value.split(separator: ".", omittingEmptySubsequences: false)
        guard segments.count >= 2 else { return false }
        return segments.allSatisfy { segment in
            !segment.isEmpty && segment.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
    }
}
