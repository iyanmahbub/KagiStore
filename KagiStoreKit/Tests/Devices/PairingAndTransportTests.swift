//
//  PairingAndTransportTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CryptoKit
import XCTest

@testable import KagiStoreKit

/// Two containers for one record, and a store that drops what cannot work.
final class PairingFileCodecTests: XCTestCase {
    func testTheFormatComesFromTheExtension() {
        XCTAssertEqual(
            PairingFileCodec.Format.inferred(fromFileName: "a.plist"), .plist)
        XCTAssertEqual(
            PairingFileCodec.Format.inferred(fromFileName: "a.PLIST"), .plist)
        XCTAssertEqual(
            PairingFileCodec.Format.inferred(fromFileName: "a.mobiledevicepairing"),
            .mobiledevicepairing)
        XCTAssertEqual(
            PairingFileCodec.Format.inferred(fromFileName: "a.txt"), .mobiledevicepairing)
        XCTAssertEqual(PairingFileCodec.Format.inferred(fromFileName: nil), .mobiledevicepairing)
    }

    func testEmptyAndOversizedFilesAreRefusedBeforeParsing() {
        XCTAssertThrowsError(try PairingFileCodec.decode(Data())) { error in
            XCTAssertEqual(error as? PairingFileCodec.Failure, .empty)
        }
        let oversized = Data(repeating: 0x3C, count: PairingRecord.maximumImportSize + 1)
        XCTAssertThrowsError(try PairingFileCodec.decode(oversized)) { error in
            XCTAssertEqual(
                error as? PairingFileCodec.Failure,
                .tooLarge(PairingRecord.maximumImportSize))
        }
    }

    func testSomethingThatIsNotAPlistIsNotAPairingFile() {
        // A DER certificate would otherwise parse as an old-style plist.
        XCTAssertThrowsError(try PairingFileCodec.decode(Data([0x30, 0x82, 0x01, 0x00]))) {
            error in
            guard let failure = error as? PairingFileCodec.Failure,
                case .notAPlist = failure
            else {
                return XCTFail("expected a notAPlist failure, got \(error)")
            }
        }
        let notADictionary = Data(
            """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" \
            "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0"><array/></plist>
            """.utf8)
        XCTAssertThrowsError(try PairingFileCodec.decode(notADictionary)) { error in
            XCTAssertEqual(error as? PairingFileCodec.Failure, .notADictionary)
        }
    }

    func testAnIncompleteRecordNamesWhatIsMissing() {
        let missingKeys = Data(
            """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" \
            "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0"><dict><key>HostID</key><string>HOST</string></dict></plist>
            """.utf8)
        XCTAssertThrowsError(try PairingFileCodec.decode(missingKeys)) { error in
            guard let failure = error as? PairingFileCodec.Failure,
                case .invalidRecord(let detail) = failure
            else {
                return XCTFail("expected an invalidRecord failure, got \(error)")
            }
            XCTAssertFalse(detail.isEmpty)
        }
    }

    func testStoredFilesAreNamedAfterTheDeviceAndKeptInsideTheDirectory() {
        let store = PairingFileStore(directory: URL(fileURLWithPath: "/tmp/pairings"))
        XCTAssertEqual(
            store.fileURL(forUDID: "00008120-001A2C3D4E5F6A7B").lastPathComponent,
            "00008120-001A2C3D4E5F6A7B.mobiledevicepairing")
        let escaping = store.fileURL(forUDID: "../../etc/passwd").lastPathComponent
        XCTAssertFalse(escaping.contains("/"), escaping)
        XCTAssertTrue(escaping.hasSuffix(".mobiledevicepairing"), escaping)
    }

    func testAnEmptyDirectoryLoadsNothingRatherThanFailing() {
        let store = PairingFileStore(
            directory: URL(fileURLWithPath: "/tmp/kagistore-missing-\(UUID().uuidString)"))
        let result = store.load()
        XCTAssertTrue(result.records.isEmpty)
        XCTAssertTrue(result.dropped.isEmpty)
    }

    func testADroppedRecordExplainsItself() {
        let dropped = PairingFileStore.Dropped(
            udid: "00008120-001A2C3D4E5F6A7B", fileName: "device.mobiledevicepairing",
            reason: .invalidHostID(found: "NEW", expected: "OLD"))
        XCTAssertTrue(dropped.reason.summary.contains("OLD"), dropped.reason.summary)
        XCTAssertTrue(
            PairingFileStore.Dropped.Reason.unreadable("bad").summary.hasPrefix("unreadable"))
    }
}

/// A code that expires, a device that answers, and no way to get out of order.
final class SelfPairingSessionTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let udid = "00008120-001A2C3D4E5F6A7B"

    private func awaiting() -> SelfPairingSession {
        var session = SelfPairingSession()
        _ = session.planSweep(localAddress: "192.168.1.20", prefixLength: 24)
        session.reduce(.discovered(udid: udid), now: now)
        return session
    }

    func testTheSweepUsesTheRemotePairingService() {
        var session = SelfPairingSession()
        let decision = session.planSweep(localAddress: "192.168.1.20", prefixLength: 24)
        guard case .sweep(let plan) = decision else {
            return XCTFail("a /24 is sweepable: \(decision)")
        }
        XCTAssertEqual(plan.serviceType, SelfPairingSession.serviceType)
        XCTAssertEqual(plan.targets.count, 254)
        XCTAssertEqual(session.phase, .searching(targets: 254))
    }

    func testARefusedSweepIsATypedFailure() {
        var session = SelfPairingSession()
        _ = session.planSweep(localAddress: "kitchen", prefixLength: 24)
        guard case .failed(.sweepRefused(let refusal)) = session.phase else {
            return XCTFail("a bad address must fail: \(session.phase)")
        }
        XCTAssertEqual(refusal, .notAnAddress("kitchen"))
        XCTAssertFalse(session.statusText.isEmpty)
    }

    func testDiscoveryAsksForTheCodeAndStartsTheClock() {
        let session = awaiting()
        XCTAssertEqual(session.phase, .awaitingCode(udid: udid))
        XCTAssertEqual(session.coordinator.currentStep, .exchange)
        XCTAssertEqual(session.remainingCodeTime(at: now), SelfPairingSession.codeLifetime)
    }

    func testOnlySixDigitsAreACode() {
        for good in ["000000", "123456", "999999"] {
            XCTAssertTrue(SelfPairingSession.isWellFormedCode(good), good)
        }
        for bad in ["", "12345", "1234567", "12345a", "12 34 56", "１２３４５６"] {
            XCTAssertFalse(SelfPairingSession.isWellFormedCode(bad), bad)
        }
        var session = awaiting()
        session.reduce(.codeEntered("12345"), now: now)
        XCTAssertEqual(session.phase, .failed(.malformedCode("12345")))
    }

    func testAnExpiredCodeCannotBeAccepted() {
        var session = awaiting()
        let late = now.addingTimeInterval(SelfPairingSession.codeLifetime + 1)
        session.reduce(.codeEntered("123456"), now: late)
        XCTAssertEqual(session.phase, .failed(.codeExpired))
    }

    func testATickAfterTheWindowExpiresTheCode() {
        var session = awaiting()
        session.reduce(.tick(now.addingTimeInterval(30)), now: now.addingTimeInterval(30))
        guard case .awaitingCode = session.phase else {
            return XCTFail("the code is still valid at 30s: \(session.phase)")
        }
        session.reduce(.tick(now.addingTimeInterval(121)), now: now.addingTimeInterval(121))
        XCTAssertEqual(session.phase, .failed(.codeExpired))
    }

    func testAnAcceptedCodePairsAndPersists() {
        var session = awaiting()
        session.reduce(.codeEntered("123456"), now: now)
        XCTAssertEqual(session.phase, .verifying(udid: udid))
        XCTAssertEqual(session.coordinator.currentStep, .verify)
        session.reduce(.codeAccepted(udid: udid), now: now)
        XCTAssertEqual(session.phase, .paired(udid: udid))
        XCTAssertEqual(session.coordinator.currentStep, .persist)
        session.reduce(.recordPersisted(udid: udid), now: now)
        XCTAssertTrue(session.coordinator.isFinished)
    }
    func testAnAcceptanceFromAnotherDeviceIsIgnored() {
        var session = awaiting()
        session.reduce(.codeEntered("123456"), now: now)
        session.reduce(.codeAccepted(udid: "00008120-OTHERDEVICE"), now: now)
        XCTAssertEqual(session.phase, .verifying(udid: udid))
        XCTAssertEqual(session.pendingCode, "123456")
        XCTAssertEqual(session.coordinator.currentStep, .verify)
    }

    func testCodeAcceptanceAtTheExpiryBoundaryFailsClosed() {
        var session = awaiting()
        session.reduce(.codeEntered("123456"), now: now)
        session.reduce(
            .codeAccepted(udid: udid),
            now: now.addingTimeInterval(SelfPairingSession.codeLifetime))
        XCTAssertEqual(session.phase, .failed(.codeExpired))
        XCTAssertNil(session.pendingCode)
        XCTAssertEqual(session.coordinator.currentStep, .verify)
    }

    func testARejectionCannotRewriteAnIdleSession() {
        var session = SelfPairingSession()
        session.reduce(.deviceRejected("late response"), now: now)
        XCTAssertEqual(session.phase, .idle)
    }

    func testALateTransportFailureCannotRewriteAPairedSession() {
        var session = awaiting()
        session.reduce(.codeEntered("123456"), now: now)
        session.reduce(.codeAccepted(udid: udid), now: now)
        session.reduce(.linkFailed(.timedOut), now: now)
        XCTAssertEqual(session.phase, .paired(udid: udid))
    }

    func testEventsAfterTheEndAreIgnoredUntilCancel() {
        var session = awaiting()
        session.reduce(.deviceRejected("code rejected"), now: now)
        XCTAssertEqual(session.phase, .failed(.deviceRejected("code rejected")))
        session.reduce(.discovered(udid: "other"), now: now)
        XCTAssertEqual(session.phase, .failed(.deviceRejected("code rejected")))
        session.reduce(.cancel, now: now)
        XCTAssertEqual(session.phase, .cancelled)
    }

    func testATransportFailureKeepsItsOwnMeaning() {
        var session = awaiting()
        session.reduce(.linkFailed(.timedOut), now: now)
        XCTAssertEqual(session.phase, .failed(.timedOut))
        XCTAssertEqual(
            SelfPairingSession.failure(for: .deviceRejected("nope")), .deviceRejected("nope"))
        XCTAssertEqual(
            SelfPairingSession.failure(for: .pairingRequired), .transportUnavailable)
        XCTAssertEqual(SelfPairingSession.failure(for: .cancelled), .timedOut)
    }

    func testThePresentationCarriesTheCountdownAndLink() {
        let session = awaiting()
        guard let presentation = session.presentation(at: now.addingTimeInterval(38)) else {
            return XCTFail("a pending code has a presentation")
        }
        XCTAssertEqual(presentation.udid, udid)
        XCTAssertEqual(presentation.countdown, "1:22")
        XCTAssertEqual(presentation.deepLink, "kagistore://pair?udid=\(udid.lowercased())")
        XCTAssertFalse(presentation.hasExpired(at: now))
        XCTAssertTrue(
            presentation.hasExpired(at: now.addingTimeInterval(SelfPairingSession.codeLifetime + 1)))
        XCTAssertEqual(presentation.progress, 38 / SelfPairingSession.codeLifetime, accuracy: 0.001)
        XCTAssertNil(SelfPairingSession().presentation(at: now))
    }
}

/// Direct first, loopback second, HTTPS last and only when it can work.
final class DeviceTransportRouterTests: XCTestCase {
    func testAReadySessionIsUsedDirectly() {
        let decision = DeviceTransportRouter.route(
            .init(linkState: .ready(udid: "device")))
        XCTAssertEqual(decision.primary, .directWiFi)
        XCTAssertTrue(decision.fallbacks.isEmpty)
        XCTAssertFalse(decision.isEmpty)
        XCTAssertTrue(decision.summary.contains("Direct Wi-Fi"), decision.summary)
    }

    func testAHotspotSessionIsNamedAsSuch() {
        let decision = DeviceTransportRouter.route(
            .init(linkState: .ready(udid: "device"), isPersonalHotspot: true))
        XCTAssertEqual(decision.primary, .personalHotspot)
    }

    func testLocalLoopbackResponderIsNeverOfferedAsDeviceTransport() {
        let decision = DeviceTransportRouter.route(
            .init(linkState: .ready(udid: "device"), loopbackProxyRunning: true))
        XCTAssertEqual(decision.ordered, [.directWiFi])
        XCTAssertTrue(decision.refusals.contains(.loopbackProxyNotAuthenticated))
        XCTAssertFalse(decision.ordered.contains(.loopbackProxy(.clash)))
    }

    func testWithoutASessionALocalResponderDoesNotBecomeAnInstallRoute() {
        let decision = DeviceTransportRouter.route(
            .init(linkState: .disconnected, loopbackProxyRunning: true))
        XCTAssertNil(decision.primary)
        XCTAssertTrue(decision.isEmpty)
        XCTAssertTrue(decision.refusals.contains(.noAuthenticatedSession))
        XCTAssertTrue(decision.refusals.contains(.loopbackProxyNotAuthenticated))
    }

    func testALocalServerIsOnlyOfferedForACertificateOnlyInstall() {
        let refusing = DeviceTransportRouter.route(
            .init(
                linkState: .disconnected, localHTTPSServerPort: 8_080,
                localServerTrusted: true, permitsLocalHTTPSOnly: false))
        XCTAssertTrue(refusing.isEmpty)
        XCTAssertTrue(refusing.refusals.contains(.installRequiresAuthenticatedSession))

        let offering = DeviceTransportRouter.route(
            .init(
                linkState: .disconnected, localHTTPSServerPort: 8_080,
                localServerTrusted: true, permitsLocalHTTPSOnly: true))
        XCTAssertEqual(offering.primary, .localHTTPS(port: 8_080))
        XCTAssertFalse(offering.primary?.canInstallSignedPackage ?? true)
    }

    func testAnUntrustedServerIsRefusedEvenWhenItIsListening() {
        let decision = DeviceTransportRouter.route(
            .init(
                linkState: .disconnected, localHTTPSServerPort: 8_080,
                localServerTrusted: false, permitsLocalHTTPSOnly: true))
        XCTAssertTrue(decision.isEmpty)
        XCTAssertTrue(decision.refusals.contains(.localServerUntrusted))
        XCTAssertFalse(decision.refusals.contains(.localServerNotRunning))
    }

    func testAFailedLinkKeepsItsReason() {
        let decision = DeviceTransportRouter.route(.init(linkState: .failed("tunnel closed")))
        XCTAssertTrue(decision.refusals.contains(.linkReported("tunnel closed")))
    }

    func testEveryRefusalExplainsAndRecovers() {
        for refusal in [
            DeviceTransportRouter.Refusal.noAuthenticatedSession,
            .linkReported("x"),
            .loopbackProxyNotRunning,
            .loopbackProxyNotAuthenticated,
            .localServerNotRunning,
            .localServerUntrusted,
            .installRequiresAuthenticatedSession,
        ] {
            XCTAssertFalse(refusal.title.isEmpty)
            XCTAssertFalse(refusal.recovery.isEmpty)
        }
    }

    func testTheLocalProfileTemplateBindsToLoopbackOnly() {
        for flavor in LoopbackProxy.Flavor.allCases {
            let proxy = LoopbackProxy.standard(flavor)
            XCTAssertTrue(proxy.isLoopbackOnly)
            XCTAssertEqual(proxy.endpoint, "127.0.0.1:51820")
            XCTAssertEqual(proxy.fileName, flavor.fileName)
            let text = proxy.configurationText()
            XCTAssertTrue(text.contains("127.0.0.1"), text)
            XCTAssertTrue(text.contains("51820"), text)
            XCTAssertTrue(text.contains(LoopbackTunnel.targetAddress), text)
            XCTAssertTrue(text.contains("Do not edit"), text)
        }
    }

    func testTheWireGuardShapedFileDoesNotPretendToBeATunnel() {
        let text = LoopbackProxy.standard(.wireguard).configurationText()
        XCTAssertTrue(text.contains("This is not a WireGuard tunnel"), text)
        XCTAssertFalse(text.contains("PrivateKey ="), text)
        XCTAssertTrue(text.contains("ListenPort = 51820"), text)
    }

    func testTheClashFileIsATemplateForAnUnimplementedUpstream() {
        let text = LoopbackProxy.standard(.clash).configurationText()
        XCTAssertTrue(text.contains("mixed-port: 51820"), text)
        XCTAssertTrue(text.contains("bind-address: 127.0.0.1"), text)
        XCTAssertTrue(text.contains("allow-lan: false"), text)
        XCTAssertTrue(
            text.contains("server: \(LoopbackTunnel.targetAddress)"), text)
        XCTAssertTrue(text.contains("port: \(LoopbackTunnel.servicePort)"), text)
        XCTAssertFalse(DeviceTransportRouter.Route.loopbackProxy(.clash).canInstallSignedPackage)
    }

    func testTheHandoffURLIsAnItmsServicesManifest() {
        guard let url = DeviceTransportRouter.manifestURL(host: "192.168.1.20", port: 8_080)
        else {
            return XCTFail("a host and port produce a URL")
        }
        XCTAssertEqual(url.scheme, "itms-services")
        XCTAssertTrue(url.absoluteString.hasPrefix("itms-services://?"), url.absoluteString)
        XCTAssertTrue(url.absoluteString.contains("action=download-manifest"), url.absoluteString)
        XCTAssertTrue(
            url.absoluteString.contains("url=https://192.168.1.20:8080/manifest.plist"),
            url.absoluteString)
        XCTAssertNil(DeviceTransportRouter.manifestURL(host: "", port: 8_080))
    }
}

/// Persisted peer pins must remain canonical before they can authorize Pair-Verify.
final class RemotePairingPeerTrustPinTests: XCTestCase {
    private func makePin() throws -> RemotePairingPeerTrustPin {
        let key = Curve25519.Signing.PrivateKey()
        let publicKey = key.publicKey.rawRepresentation
        return try RemotePairingPeerTrustPin.confirm(
            deviceUDID: "00008120-001A2C3D4E5F6A7B",
            peerIdentifier: "trusted-device-identifier",
            publicKey: publicKey,
            typedFingerprint: try RemotePairingPeerTrustPin.fingerprint(for: publicKey))
    }

    func testConfirmedPinPassesStoredCredentialValidation() throws {
        let pin = try makePin()
        XCTAssertNoThrow(try pin.validate())
    }

    func testStoredPinRejectsWhitespaceOnlyIdentity() throws {
        let pin = try makePin()
        let encoded = try JSONEncoder().encode(pin)
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object["peerIdentifier"] = "   "
        let corruptData = try JSONSerialization.data(withJSONObject: object)
        let corrupt = try JSONDecoder().decode(RemotePairingPeerTrustPin.self, from: corruptData)

        XCTAssertThrowsError(try corrupt.validate()) { error in
            XCTAssertEqual(error as? RemotePairingPeerTrustPin.TrustError, .corruptStoredPin)
        }
    }

    func testStoredPinRejectsControlCharactersInIdentity() throws {
        let pin = try makePin()
        let encoded = try JSONEncoder().encode(pin)
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object["deviceUDID"] = "DEVICE\\nINJECTED"
        let corruptData = try JSONSerialization.data(withJSONObject: object)
        let corrupt = try JSONDecoder().decode(RemotePairingPeerTrustPin.self, from: corruptData)

        XCTAssertThrowsError(try corrupt.validate()) { error in
            XCTAssertEqual(error as? RemotePairingPeerTrustPin.TrustError, .corruptStoredPin)
        }
    }

    func testStoredPinMapsMalformedPublicKeyToCorruptCredential() throws {
        let pin = try makePin()
        let encoded = try JSONEncoder().encode(pin)
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object["publicKey"] = Data([0x01, 0x02, 0x03]).base64EncodedString()
        let corruptData = try JSONSerialization.data(withJSONObject: object)
        let corrupt = try JSONDecoder().decode(RemotePairingPeerTrustPin.self, from: corruptData)

        XCTAssertThrowsError(try corrupt.validate()) { error in
            XCTAssertEqual(error as? RemotePairingPeerTrustPin.TrustError, .corruptStoredPin)
        }
    }
}

final class RemotePairingPairSetupSRPServerTests: XCTestCase {
    func testPairSetupServerCreatesRFC5054WidthChallenge() throws {
        let server = try RemotePairingPairSetupSRPServer(setupCode: "482731")
        XCTAssertEqual(server.challenge.salt.count, 16)
        XCTAssertEqual(server.challenge.serverPublicKey.count, 384)
        XCTAssertNotEqual(server.challenge.serverPublicKey, Data(repeating: 0, count: 384))
    }

    func testPairSetupServerRejectsMalformedClientProofAndInvalidatesContext() throws {
        let server = try RemotePairingPairSetupSRPServer(setupCode: "482731")
        let clientPublic = Data(repeating: 0x01, count: 384)
        let invalidProof = Data(repeating: 0, count: 64)

        XCTAssertThrowsError(
            try server.verify(clientPublicKey: clientPublic, clientProof: invalidProof)
        ) { error in
            XCTAssertEqual(
                error as? RemotePairingPairSetupSRPServer.ServerError,
                .invalidClientProof)
        }

        XCTAssertThrowsError(
            try server.verify(clientPublicKey: clientPublic, clientProof: invalidProof)
        ) { error in
            XCTAssertEqual(
                error as? RemotePairingPairSetupSRPServer.ServerError,
                .alreadyFinished)
        }
    }

    func testPairSetupServerRejectsInvalidSetupCode() {
        XCTAssertThrowsError(try RemotePairingPairSetupSRPServer(setupCode: ""))
        XCTAssertThrowsError(try RemotePairingPairSetupSRPServer(setupCode: "123\\n456"))
    }
}

final class RemotePairingPairSetupSessionTests: XCTestCase {
    func testM1ProducesM2AndAdvancesToM3() throws {
        let identity = try RemotePairingPairSetupHostIdentity(
            name: "KagiStore", model: "iPhone")
        let session = try RemotePairingPairSetupSession(
            setupCode: "482731", hostIdentity: identity)
        let m1 = Data(
            TLV8.encode([
                TLV8.Item(type: 0x00, value: [0x00]),
                TLV8.Item(type: 0x06, value: [0x01]),
            ]))

        let m2 = try session.receive(m1)
        let fields = try TLV8.decode(Array(m2))

        XCTAssertEqual(session.state, .awaitingM3)
        XCTAssertEqual(TLV8.value(of: 0x06, in: fields), [0x02])
        XCTAssertEqual(TLV8.value(of: 0x02, in: fields)?.count, 16)
        XCTAssertEqual(TLV8.value(of: 0x03, in: fields)?.count, 384)
    }

    func testPairSetupRejectsWrongInitialMethodAndFailsClosed() throws {
        let identity = try RemotePairingPairSetupHostIdentity(
            name: "KagiStore", model: "iPhone")
        let session = try RemotePairingPairSetupSession(
            setupCode: "482731", hostIdentity: identity)
        let invalidM1 = Data(
            TLV8.encode([
                TLV8.Item(type: 0x00, value: [0x01]),
                TLV8.Item(type: 0x06, value: [0x01]),
            ]))

        XCTAssertThrowsError(try session.receive(invalidM1))
        XCTAssertEqual(session.state, .failed)
        XCTAssertThrowsError(try session.receive(invalidM1))
    }

    func testPairableHostIdentityPublishesSixByteBase64Tag() throws {
        let identity = try RemotePairingPairSetupHostIdentity(
            name: "KagiStore", model: "iPhone")
        let tag = try XCTUnwrap(identity.pairableHostAuthTag)
        XCTAssertEqual(Data(base64Encoded: tag)?.count, 6)
    }
}
