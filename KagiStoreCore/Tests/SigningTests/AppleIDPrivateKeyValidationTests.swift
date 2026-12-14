// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Signing
import XCTest

final class AppleIDPrivateKeyValidationTests: XCTestCase {
    func testMalformedOrMissingPKCS12IdentityIsNotCountedAsLocallyHeld() {
        XCTAssertFalse(
            AppleIDPrivateKeyValidation.hasMatchingPrivateKey(
                p12Data: Data("not a PKCS#12 identity".utf8),
                password: "unused",
                certificateSerialNumber: "A1B2C3"
            )
        )
    }
}
