// Copyright (c) KagiStore. All rights reserved.

import Signing
import XCTest

final class SigningEngineModeTests: XCTestCase {
    func testAutomaticOrderPrefersNativeBeforeStandardWhenCoreIsInactive() {
        let order = SigningEngineMode.automatic.preferenceOrder(
            coreIsActive: false,
            hasNativeIdentity: true,
            hasStandardIdentity: true
        )

        XCTAssertEqual(order, [.native, .standard])
    }

    func testAutomaticOrderPrefersCoreForCertificateThenNativeThenStandard() {
        let order = SigningEngineMode.automatic.preferenceOrder(
            coreIsActive: true,
            hasNativeIdentity: true,
            hasStandardIdentity: true
        )

        XCTAssertEqual(order, [.core, .native, .standard])
    }

    func testAutomaticPlanKeepsActiveCoreFirstWithOrWithoutFallback() {
        XCTAssertEqual(
            SigningEngineMode.automatic.signingPlan(
                coreIsActive: true,
                hasNativeIdentity: true,
                hasStandardIdentity: true,
                fallbackEnabled: true
            ),
            [.core, .native, .standard]
        )
        XCTAssertEqual(
            SigningEngineMode.automatic.signingPlan(
                coreIsActive: true,
                hasNativeIdentity: true,
                hasStandardIdentity: true,
                fallbackEnabled: false
            ),
            [.core]
        )
    }

    func testFallbackDisabledLimitsAutomaticPlanToFirstAvailableEngine() {
        let plan = SigningEngineMode.automatic.signingPlan(
            coreIsActive: false,
            hasNativeIdentity: true,
            hasStandardIdentity: true,
            fallbackEnabled: false
        )

        XCTAssertEqual(plan, [.native])
    }

    func testExplicitEngineDoesNotSwitchWhenFallbackIsDisabled() {
        XCTAssertEqual(
            SigningEngineMode.native.signingPlan(
                coreIsActive: false,
                hasNativeIdentity: false,
                hasStandardIdentity: true,
                fallbackEnabled: false
            ),
            [.native]
        )
        XCTAssertEqual(
            SigningEngineMode.standard.signingPlan(
                coreIsActive: false,
                hasNativeIdentity: true,
                hasStandardIdentity: false,
                fallbackEnabled: false
            ),
            [.standard]
        )
    }

    func testExplicitEngineMaySwitchToAvailableIdentityWhenFallbackIsEnabled() {
        XCTAssertEqual(
            SigningEngineMode.native.signingPlan(
                coreIsActive: false,
                hasNativeIdentity: false,
                hasStandardIdentity: true,
                fallbackEnabled: true
            ),
            [.standard]
        )
        XCTAssertEqual(
            SigningEngineMode.standard.signingPlan(
                coreIsActive: false,
                hasNativeIdentity: true,
                hasStandardIdentity: false,
                fallbackEnabled: true
            ),
            [.native]
        )
    }

    func testCoreRequiresCertificateIdentityAndFallsBackThroughStandard() {
        XCTAssertEqual(
            SigningEngineMode.core.signingPlan(
                coreIsActive: true,
                hasNativeIdentity: true,
                hasStandardIdentity: false,
                fallbackEnabled: true
            ),
            [.native]
        )
        XCTAssertEqual(
            SigningEngineMode.core.signingPlan(
                coreIsActive: true,
                hasNativeIdentity: true,
                hasStandardIdentity: true,
                fallbackEnabled: true
            ),
            [.core, .native, .standard]
        )
    }

    func testLegacyPreferredEngineValuesMigrateToNativeNames() {
        XCTAssertEqual(SigningEngineMode(persistedValue: "appleID"), .native)
        XCTAssertEqual(SigningEngineMode(persistedValue: "Fast Native"), .native)
        XCTAssertEqual(SigningEngineMode(persistedValue: "certificate"), .standard)
    }
}
