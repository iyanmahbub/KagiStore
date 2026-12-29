import Foundation
import XCTest
#if canImport(Network) && canImport(Security)
import Network
@testable import KagiStoreKit
final class RemotePairingQUICConnectionFactoryTests: XCTestCase {
    func testRawPublicKeyPinRequiresExactMatch() {
        let expected = Data(repeating: 0xA5, count: 65)
        XCTAssertTrue(RemotePairingQUICConnectionFactory.matchesPeerPublicKey(
            actual: expected, expected: expected))
        XCTAssertFalse(RemotePairingQUICConnectionFactory.matchesPeerPublicKey(
            actual: Data(repeating: 0xA4, count: 65), expected: expected))
        XCTAssertFalse(RemotePairingQUICConnectionFactory.matchesPeerPublicKey(
            actual: Data(), expected: expected))
    }

    func testRawPublicKeyPinRejectsDifferentLengths() {
        XCTAssertFalse(RemotePairingQUICConnectionFactory.matchesPeerPublicKey(
            actual: Data(repeating: 0xA5, count: 64),
            expected: Data(repeating: 0xA5, count: 65)))
    }

    func testFactoryRejectsInvalidDatagramLimitBeforeOpeningConnection() {
        let response = RemotePairingTunnelListenerResponse(
            port: 49152,
            deviceRawPublicKey: Data(repeating: 0xA5, count: 65),
            serviceName: "com.apple.coredevice.tunnel"
        )
        XCTAssertThrowsError(try RemotePairingQUICConnectionFactory.makeTransport(
            host: NWEndpoint.Host("127.0.0.1"),
            listenerResponse: response,
            maximumDatagramSize: 1_279
        ))
    }

    func testFactoryRejectsMalformedListenerIdentity() {
        let response = RemotePairingTunnelListenerResponse(
            port: 49152,
            deviceRawPublicKey: Data(),
            serviceName: "com.apple.coredevice.tunnel"
        )
        XCTAssertThrowsError(try RemotePairingQUICConnectionFactory.makeTransport(
            host: NWEndpoint.Host("127.0.0.1"),
            listenerResponse: response
        ))
    }
}
#endif
