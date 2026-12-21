//
//  GrandSlamSRPCrypto.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CSRP
import Foundation

/// One SRP client transcript. Its opaque C handle retains the private
/// exponent until `finish` or deinitialization; Swift never handles a BIGNUM.
final class GrandSlamSRPCryptoSession {
    let clientPublic: Data
    private var context: OpaquePointer?

    init(modulus: Data) throws {
        guard (128...1024).contains(modulus.count) else {
            throw GrandSlamSRPCryptoError.invalidParameters
        }
        var nativeContext: OpaquePointer?
        var publicPointer: UnsafeMutablePointer<UInt8>?
        var publicLength = 0
        let status = modulus.withUnsafeBytes { bytes in
            kagi_srp_begin(
                bytes.bindMemory(to: UInt8.self).baseAddress,
                modulus.count,
                &nativeContext,
                &publicPointer,
                &publicLength)
        }
        guard status == 0,
            let nativeContext,
            let publicPointer,
            publicLength == modulus.count
        else {
            if let nativeContext { kagi_srp_context_free(nativeContext) }
            if let publicPointer { kagi_srp_data_free(publicPointer, publicLength) }
            throw status == -1
                ? GrandSlamSRPCryptoError.invalidParameters
                : GrandSlamSRPCryptoError.computationFailed
        }
        context = nativeContext
        clientPublic = Data(bytes: publicPointer, count: publicLength)
        kagi_srp_data_free(publicPointer, publicLength)
    }

    deinit {
        if let context { kagi_srp_context_free(context) }
    }

    func finish(
        serverPublic: Data,
        verifierExponent: Data,
        multiplier: Data,
        scramblingParameter: Data
    ) throws -> Data {
        guard let context else { throw GrandSlamSRPCryptoError.alreadyFinished }
        var keyBuffer = [UInt8](repeating: 0, count: 32)
        var keyLength = 0
        let status = serverPublic.withUnsafeBytes { serverBytes in
            verifierExponent.withUnsafeBytes { exponentBytes in
                multiplier.withUnsafeBytes { multiplierBytes in
                    scramblingParameter.withUnsafeBytes { scramblingBytes in
                        keyBuffer.withUnsafeMutableBufferPointer { keyBytes in
                            kagi_srp_finish(
                                context,
                                serverBytes.bindMemory(to: UInt8.self).baseAddress,
                                serverPublic.count,
                                exponentBytes.bindMemory(to: UInt8.self).baseAddress,
                                verifierExponent.count,
                                multiplierBytes.bindMemory(to: UInt8.self).baseAddress,
                                multiplier.count,
                                scramblingBytes.bindMemory(to: UInt8.self).baseAddress,
                                scramblingParameter.count,
                                keyBytes.baseAddress,
                                keyBytes.count,
                                &keyLength)
                        }
                    }
                }
            }
        }
        guard status == 0, keyLength == 32 else {
            keyBuffer.withUnsafeMutableBufferPointer { buffer in
                if let base = buffer.baseAddress { kagi_srp_secure_clear(base, buffer.count) }
            }
            throw status == -1
                ? GrandSlamSRPCryptoError.invalidParameters
                : GrandSlamSRPCryptoError.computationFailed
        }
        self.context = nil
        kagi_srp_context_free(context)
        let result = Data(keyBuffer)
        keyBuffer.withUnsafeMutableBufferPointer { buffer in
            if let base = buffer.baseAddress { kagi_srp_secure_clear(base, buffer.count) }
        }
        return result
    }
}

enum GrandSlamSRPCryptoError: Error, Equatable {
    case invalidParameters
    case computationFailed
    case alreadyFinished
}
