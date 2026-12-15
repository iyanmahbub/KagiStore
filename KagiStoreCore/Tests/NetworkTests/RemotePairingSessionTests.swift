// Copyright (c) KagiStore. All rights reserved.

import CryptoKit
import Foundation
import XCTest
@testable import KagiStoreNetwork

final class RemotePairingSessionTests: XCTestCase {
    func testRemotePairingRecordParsingAndDeviceMetadata() throws {
        let key = Curve25519.Signing.PrivateKey()
        let source: [String: Any] = [
            "RPPairing": [
                "identifier": "host-identifier",
                "public_key": key.publicKey.rawRepresentation,
                "private_key": key.rawRepresentation,
                "peer_udid": "device-identifier",
                "DeviceName": "Test Device",
                "ProductType": "DeviceModel,1",
                "ProductVersion": "26.0"
            ]
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: source, format: .binary, options: 0)
        let record = try PairingFileValidator.validate(data)
        let identity = try PairingFileValidator.remotePairingIdentity(from: record)

        XCTAssertEqual(record.format, .remotePairing)
        XCTAssertEqual(record.deviceIdentifier, "device-identifier")
        XCTAssertEqual(record.deviceMetadata?.name, "Test Device")
        XCTAssertEqual(record.deviceMetadata?.model, "DeviceModel,1")
        XCTAssertEqual(record.deviceMetadata?.operatingSystemVersion, "26.0")
        XCTAssertEqual(identity.identifier, "host-identifier")
        XCTAssertEqual(identity.publicKey, key.publicKey.rawRepresentation)
    }

    func testTransportSelectionUsesPairingFormatAndMinimumTargetVersion() throws {
        let classic = try makeRecord(format: .lockdown, version: "17.0")
        let remote = try makeRecord(format: .remotePairing, version: "17.4")

        XCTAssertEqual(try PairingTransportSelector.select(for: classic, targetOSVersion: "26.0"), .classicLockdown)
        XCTAssertEqual(try PairingTransportSelector.select(for: remote, targetOSVersion: "17.4"), .remotePairing)
        XCTAssertEqual(try PairingTransportSelector.select(for: remote, targetOSVersion: "26.1"), .remotePairing)
        XCTAssertThrowsError(try PairingTransportSelector.select(for: remote, targetOSVersion: "17.3")) { error in
            XCTAssertEqual(error as? PairingTransportSelectionError, .remotePairingRequiresIOS174)
        }
        XCTAssertThrowsError(try PairingTransportSelector.select(for: remote, targetOSVersion: "unknown")) { error in
            XCTAssertEqual(error as? PairingTransportSelectionError, .unsupportedVersion("unknown"))
        }
    }

    func testPairingWorkflowModesFollowTargetOSVersionBoundaries() throws {
        XCTAssertEqual(PairingWorkflowSelector.select(forOSVersion: "17.3"), .unsupportedVersion)
        XCTAssertEqual(PairingWorkflowSelector.select(forOSVersion: "17.4"), .pairingFileImport)
        XCTAssertEqual(PairingWorkflowSelector.select(forOSVersion: "26.3"), .pairingFileImport)
        XCTAssertEqual(PairingWorkflowSelector.select(forOSVersion: "26.4"), .remotePairingRequired)
        XCTAssertEqual(PairingWorkflowSelector.select(forOSVersion: "26.9"), .remotePairingRequired)
        XCTAssertEqual(PairingWorkflowSelector.select(forOSVersion: "27.0"), .onDevicePairing)
        XCTAssertEqual(PairingWorkflowSelector.select(forOSVersion: "not-an-os"), .unsupportedVersion)

        let legacy = try makeRecord(format: .lockdown, version: "26.3")
        XCTAssertEqual(try PairingTransportSelector.select(for: legacy), .classicLockdown)
        let unsupportedLegacy = try makeRecord(format: .lockdown, version: "26.4")
        XCTAssertThrowsError(try PairingTransportSelector.select(for: unsupportedLegacy)) { error in
            XCTAssertEqual(error as? PairingTransportSelectionError, .remotePairingRequired)
        }
    }

    func testRemotePairingControlFrameRoundTripsAndRejectsBadMagic() throws {
        let envelope: [String: Any] = [
            "message": ["plain": ["_0": ["request": "handshake"]]],
            "originatedBy": "host",
            "sequenceNumber": 7
        ]
        let encoded = try RemotePairingFrameCodec.encode(envelope)
        let header = Data(encoded.prefix(11))
        let bodyLength = try RemotePairingFrameCodec.decodeHeader(header)
        let decoded = try RemotePairingFrameCodec.decodeBody(Data(encoded.suffix(bodyLength)))

        XCTAssertEqual(decoded["sequenceNumber"] as? Int, 7)
        XCTAssertEqual(decoded["originatedBy"] as? String, "host")
        XCTAssertThrowsError(try RemotePairingFrameCodec.decodeHeader(Data(repeating: 0, count: 11)))
    }

    func testTLV8SupportsFragmentedValuesAndRejectsTruncation() throws {
        let largeValue = Data((0..<600).map { UInt8($0 % 251) })
        let encoded = RemotePairingTLV8.encode([.init(type: 0x03, value: largeValue)])
        let decoded = try RemotePairingTLV8.decode(encoded)

        XCTAssertEqual(decoded[0x03], largeValue)
        XCTAssertThrowsError(try RemotePairingTLV8.decode(Data([0x03, 0x05, 0x01])))
    }

    func testTLV8EncodingAcceptsDataSliceWithNonzeroStartIndex() throws {
        let backing = Data([0xFF] + (0..<600).map { UInt8($0 % 251) } + [0xEE])
        let payload = backing[1..<(backing.endIndex - 1)]
        XCTAssertEqual(payload.startIndex, 1)

        let encoded = RemotePairingTLV8.encode([.init(type: 0x03, value: payload)])
        let decoded = try RemotePairingTLV8.decode(encoded)

        XCTAssertEqual(decoded[0x03], Data(payload))
    }

    func testPairVerifierBuildsAuthenticatedStateThreeMessage() throws {
        let hostKey = Curve25519.Signing.PrivateKey()
        let identity = RemotePairingIdentity(
            identifier: "host-identity",
            publicKey: hostKey.publicKey.rawRepresentation,
            privateKey: hostKey.rawRepresentation,
            altIRK: nil,
            peerUDID: nil
        )
        let peerPrivate = Curve25519.KeyAgreement.PrivateKey()
        var verifier = RemotePairingPairVerifier(identity: identity)
        let m1 = try RemotePairingTLV8.decode(verifier.initialTLV)
        XCTAssertEqual(m1[0x06], Data([0x01]))
        let m2 = RemotePairingTLV8.encode([
            .init(type: 0x06, value: Data([0x02])),
            .init(type: 0x03, value: peerPrivate.publicKey.rawRepresentation)
        ])

        let m3 = try RemotePairingTLV8.decode(verifier.makeVerificationTLV(from: m2))
        XCTAssertEqual(m3[0x06], Data([0x03]))
        let sealed = try XCTUnwrap(m3[0x05])
        let peerPublicBytes = try XCTUnwrap(m1[0x03])
        let peerPublic = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: peerPublicBytes)
        let shared = try peerPrivate.sharedSecretFromKeyAgreement(with: peerPublic)
        let ikm = shared.withUnsafeBytes { SymmetricKey(data: $0) }
        let key = HKDF<SHA512>.deriveKey(
            inputKeyMaterial: ikm,
            salt: Data("Pair-Verify-Encrypt-Salt".utf8),
            info: Data("Pair-Verify-Encrypt-Info".utf8),
            outputByteCount: 32
        )
        let box = try ChaChaPoly.SealedBox(
            nonce: ChaChaPoly.Nonce(data: Data([0, 0, 0, 0]) + Data("PV-Msg03".utf8)),
            ciphertext: Data(sealed.dropLast(16)),
            tag: Data(sealed.suffix(16))
        )
        let signed = try ChaChaPoly.open(box, using: key, authenticating: Data())
        let signedFields = try RemotePairingTLV8.decode(signed)
        var signedMessage = try XCTUnwrap(m1[0x03])
        signedMessage.append(contentsOf: "host-identity".utf8)
        signedMessage.append(peerPrivate.publicKey.rawRepresentation)
        let signature: Data = try XCTUnwrap(signedFields[0x0a])
        XCTAssertTrue(hostKey.publicKey.isValidSignature(signature, for: signedMessage))
        XCTAssertEqual(signedFields[0x01], Data("host-identity".utf8))
    }

    func testEncryptedControlMessageAndCDTunnelFraming() throws {
        let sharedSecret = Data(repeating: 0x52, count: 32)
        var codec = try RemotePairingEncryptedMessageCodec(sharedSecret: sharedSecret)
        let request: [String: Any] = ["request": ["_0": ["createListener": ["transportProtocolType": "tcp"]]]]
        let envelope = try codec.encodeRequest(request, sequenceNumber: 4)
        let encodedCiphertext = try XCTUnwrap(
            ((envelope["message"] as? [String: Any])?["streamEncrypted"] as? [String: Any])?["_0"] as? String
        )
        let ciphertext = try XCTUnwrap(Data(base64Encoded: encodedCiphertext))
        let clientKey = HKDF<SHA512>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: sharedSecret),
            salt: Data(repeating: 0, count: 64),
            info: Data("ClientEncrypt-main".utf8),
            outputByteCount: 32
        )
        let requestBox = try ChaChaPoly.SealedBox(
            nonce: ChaChaPoly.Nonce(data: Data(repeating: 0, count: 12)),
            ciphertext: Data(ciphertext.dropLast(16)),
            tag: Data(ciphertext.suffix(16))
        )
        let clearRequest = try ChaChaPoly.open(requestBox, using: clientKey, authenticating: Data())
        XCTAssertTrue(String(decoding: clearRequest, as: UTF8.self).contains("createListener"))

        let serverKey = HKDF<SHA512>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: sharedSecret),
            salt: Data(repeating: 0, count: 64),
            info: Data("ServerEncrypt-main".utf8),
            outputByteCount: 32
        )
        let response = try JSONSerialization.data(withJSONObject: ["response": ["_1": ["port": 50_000]]])
        let responseBox = try ChaChaPoly.seal(response, using: serverKey, nonce: ChaChaPoly.Nonce(data: Data(repeating: 0, count: 12)))
        let responseEnvelope: [String: Any] = [
            "message": ["streamEncrypted": ["_0": (responseBox.ciphertext + responseBox.tag).base64EncodedString()]]
        ]
        XCTAssertEqual(try codec.decodeResponse(responseEnvelope)["response"] as? [String: Any] != nil, true)

        let tunnelRequest = try CDTunnelFrameCodec.encodeHandshakeRequest()
        XCTAssertEqual(Data(tunnelRequest.prefix(8)), Data("CDTunnel".utf8))
        XCTAssertEqual(try CDTunnelFrameCodec.decodeFrameHeader(Data(tunnelRequest.prefix(10))), tunnelRequest.count - 10)
        let params = try CDTunnelFrameCodec.decodeHandshakeResponse(Data("""
        {"clientParameters":{"address":"fd00::2","mtu":1280},"serverAddress":"fd00::1","serverRSDPort":58783}
        """.utf8))
        XCTAssertEqual(params.serverDiscoveryPort, 58_783)
        XCTAssertEqual(params.mtu, 1_280)
    }

    private func makeRecord(format: PairingFileFormat, version: String) throws -> PairingFileRecord {
        if format == .lockdown {
            let source: [String: Any] = [
                "HostID": "host",
                "SystemBUID": "system",
                "HostCertificate": Data([1]),
                "HostPrivateKey": Data([2]),
                "ProductVersion": version
            ]
            let data = try PropertyListSerialization.data(fromPropertyList: source, format: .xml, options: 0)
            return try PairingFileValidator.validate(data)
        }
        let key = Curve25519.Signing.PrivateKey()
        let source: [String: Any] = [
            "public_key": key.publicKey.rawRepresentation,
            "private_key": key.rawRepresentation,
            "identifier": "host",
            "ProductVersion": version
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: source, format: .xml, options: 0)
        return try PairingFileValidator.validate(data)
    }
}
