//
//  RemotePairingPairSetupSRPServer.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CSRP
import Foundation

/// Accessory-side Apple Pair-Setup SRP-6a server (3072-bit / SHA-512).
///
/// Private SRP values and the raw premaster secret remain inside the native
/// OpenSSL boundary. The transient setup code is consumed during init and is
/// not retained by this type.
public final class RemotePairingPairSetupSRPServer {
    public struct Challenge: Equatable, Sendable {
        public let salt: Data
        public let serverPublicKey: Data
    }

    public struct VerifiedExchange: Equatable, Sendable {
        public let sessionKey: Data
        public let serverProof: Data
    }

    public enum ServerError: Error, Equatable, Sendable {
        case invalidInput
        case nativeInitializationFailed
        case invalidClientProof
        case nativeExchangeFailed
        case alreadyFinished
    }

    public let challenge: Challenge
    private var context: OpaquePointer?

    public init(setupCode: String) throws {
        var code = Data(setupCode.utf8)
        guard (1...64).contains(code.count),
            !setupCode.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { throw ServerError.invalidInput }

        var generator = SystemRandomNumberGenerator()
        defer {
            code.withUnsafeMutableBytes { bytes in
                if let base = bytes.baseAddress?.assumingMemoryBound(to: UInt8.self) {
                    kagi_srp_secure_clear(base, bytes.count)
                }
            }
        }
        let salt = Data((0..<16).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
        var nativeContext: OpaquePointer?
        var publicPointer: UnsafeMutablePointer<UInt8>?
        var publicLength = 0
        let status = salt.withUnsafeBytes { saltBytes in
            code.withUnsafeBytes { codeBytes in
                kagi_pair_setup_begin(
                    saltBytes.bindMemory(to: UInt8.self).baseAddress,
                    salt.count,
                    codeBytes.bindMemory(to: UInt8.self).baseAddress,
                    code.count,
                    &nativeContext,
                    &publicPointer,
                    &publicLength)
            }
        }
        guard status == 0, let nativeContext, let publicPointer, publicLength == 384 else {
            if let nativeContext { kagi_pair_setup_context_free(nativeContext) }
            if let publicPointer { kagi_srp_data_free(publicPointer, publicLength) }
            throw status == -1 ? ServerError.invalidInput : ServerError.nativeInitializationFailed
        }
        context = nativeContext
        challenge = Challenge(
            salt: salt,
            serverPublicKey: Data(bytes: publicPointer, count: publicLength))
        kagi_srp_data_free(publicPointer, publicLength)
    }

    deinit {
        if let context { kagi_pair_setup_context_free(context) }
    }

    /// Verifies M3 and produces the M4 proof. A wrong controller proof
    /// permanently destroys this SRP context; it cannot be retried in-place.
    public func verify(clientPublicKey: Data, clientProof: Data) throws -> VerifiedExchange {
        guard let context else { throw ServerError.alreadyFinished }
        var sessionKey = [UInt8](repeating: 0, count: 64)
        var serverProof = [UInt8](repeating: 0, count: 64)
        var proofLength = 0
        let status = clientPublicKey.withUnsafeBytes { publicBytes in
            clientProof.withUnsafeBytes { proofBytes in
                sessionKey.withUnsafeMutableBufferPointer { keyBuffer in
                    serverProof.withUnsafeMutableBufferPointer { proofBuffer in
                        kagi_pair_setup_finish(
                            context,
                            publicBytes.bindMemory(to: UInt8.self).baseAddress,
                            clientPublicKey.count,
                            proofBytes.bindMemory(to: UInt8.self).baseAddress,
                            clientProof.count,
                            keyBuffer.baseAddress,
                            keyBuffer.count,
                            proofBuffer.baseAddress,
                            proofBuffer.count,
                            &proofLength)
                    }
                }
            }
        }
        guard status == 0, proofLength == 64 else {
            sessionKey.withUnsafeMutableBufferPointer {
                if let base = $0.baseAddress { kagi_srp_secure_clear(base, $0.count) }
            }
            serverProof.withUnsafeMutableBufferPointer {
                if let base = $0.baseAddress { kagi_srp_secure_clear(base, $0.count) }
            }
            self.context = nil
            kagi_pair_setup_context_free(context)
            if status == -3 { throw ServerError.invalidClientProof }
            throw status == -1 ? ServerError.invalidInput : ServerError.nativeExchangeFailed
        }
        self.context = nil
        kagi_pair_setup_context_free(context)
        let result = VerifiedExchange(
            sessionKey: Data(sessionKey),
            serverProof: Data(serverProof))
        sessionKey.withUnsafeMutableBufferPointer {
            if let base = $0.baseAddress { kagi_srp_secure_clear(base, $0.count) }
        }
        serverProof.withUnsafeMutableBufferPointer {
            if let base = $0.baseAddress { kagi_srp_secure_clear(base, $0.count) }
        }
        return result
    }
}
