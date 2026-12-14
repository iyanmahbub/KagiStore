// Copyright (c) KagiStore. All rights reserved.

import Foundation
import XCTest
@testable import Signing

final class SigningIdentityAutoSelectorTests: XCTestCase {
    func testAdvancedEntitlementRequirementOverridesPreviouslyUsedIncompatibleIdentity() {
        let original = SigningIdentityCandidate(
            id: UUID(), kind: .appleID, isUsable: true, supportsAdvancedEntitlements: false,
            activeAppCount: 2, availableAppSlots: 8
        )
        let alternative = SigningIdentityCandidate(
            id: UUID(), kind: .certificate, isUsable: true, supportsAdvancedEntitlements: true,
            expiresAt: .distantFuture
        )
        let selected = SigningIdentityAutoSelector.select(
            from: [alternative, original], preferredID: original.id, requiresAdvancedEntitlements: true
        )
        XCTAssertEqual(selected?.id, alternative.id)
    }

    func testPreferredFreeTeamWithoutSlotsFallsBackToAvailableTeam() {
        let full = SigningIdentityCandidate(
            id: UUID(), kind: .appleID, isUsable: true, supportsAdvancedEntitlements: false,
            activeAppCount: 3, availableAppSlots: 0
        )
        let available = SigningIdentityCandidate(
            id: UUID(), kind: .appleID, isUsable: true, supportsAdvancedEntitlements: false,
            activeAppCount: 1, availableAppSlots: 2
        )

        XCTAssertEqual(
            SigningIdentityAutoSelector.select(from: [full, available], preferredID: full.id)?.id,
            available.id
        )
    }

    func testUnusablePreferredIdentityFallsBackToAdvancedCertificate() {
        let previous = SigningIdentityCandidate(
            id: UUID(), kind: .appleID, isUsable: false, supportsAdvancedEntitlements: false
        )
        let certificate = SigningIdentityCandidate(
            id: UUID(), kind: .certificate, isUsable: true, supportsAdvancedEntitlements: true
        )

        let selected = SigningIdentityAutoSelector.select(
            from: [previous, certificate],
            preferredID: previous.id,
            requiresAdvancedEntitlements: true
        )

        XCTAssertEqual(selected?.id, certificate.id)
    }

    func testAdvancedEntitlementsPreferAValidPaidCertificate() throws {
        let free = SigningIdentityCandidate(
            id: UUID(), kind: .appleID, isUsable: true, supportsAdvancedEntitlements: false,
            activeAppCount: 0, availableAppSlots: 10
        )
        let paid = SigningIdentityCandidate(
            id: UUID(), kind: .certificate, isUsable: true, supportsAdvancedEntitlements: true
        )
        let revoked = SigningIdentityCandidate(
            id: UUID(), kind: .certificate, isUsable: false, supportsAdvancedEntitlements: true
        )
        XCTAssertEqual(
            SigningIdentityAutoSelector.select(from: [free, revoked, paid], requiresAdvancedEntitlements: true)?.id,
            paid.id
        )
    }

    func testFreeAppleIDRotatesToAnAccountWithRemainingCapacity() throws {
        let nearlyFull = SigningIdentityCandidate(
            id: UUID(), kind: .appleID, isUsable: true, supportsAdvancedEntitlements: false,
            activeAppCount: 3, availableAppSlots: 1
        )
        let available = SigningIdentityCandidate(
            id: UUID(), kind: .appleID, isUsable: true, supportsAdvancedEntitlements: false,
            activeAppCount: 1, availableAppSlots: 6
        )
        let full = SigningIdentityCandidate(
            id: UUID(), kind: .appleID, isUsable: true, supportsAdvancedEntitlements: false,
            activeAppCount: 1, availableAppSlots: 0
        )
        XCTAssertEqual(
            SigningIdentityAutoSelector.select(from: [nearlyFull, full, available])?.id,
            available.id
        )
    }

    func testNoUsableIdentityDoesNotSelectRevokedOrExpiredCredential() {
        let invalid = SigningIdentityCandidate(
            id: UUID(), kind: .certificate, isUsable: false, supportsAdvancedEntitlements: true
        )
        XCTAssertNil(SigningIdentityAutoSelector.select(from: [invalid]))
    }
}
