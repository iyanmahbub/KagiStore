//
//  SigningStoreAvailabilityTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
import CryptoKit
@testable import KagiStoreKit
@testable import KagiStore

/// Signing preflight under the shared availability rule: a revoked or
/// expired identity is never picked, never advertised, and the
/// refusal names the reason that failed.
@MainActor
final class SigningStoreAvailabilityTests: XCTestCase {
    private func makeStore() -> SigningStore {
        SigningStore(vault: InMemoryCredentialVault())
    }

    private func importFixture(into store: SigningStore) {
        store.importP12(
            data: PKCS12ImportTests.fixture,
            password: PKCS12ImportTests.password)
    }

    private func importExpired(into store: SigningStore) {
        store.importP12(
            data: SigningStoreAvailabilityTests.expiredFixture,
            password: "kagistore-fixture")
    }

    private func verifiedGoodStatus(for identity: PKCS12Identity) -> RevocationStatus {
        RevocationStatus(
            state: .valid, producedAt: Date(),
            certificateFingerprint: Data(SHA256.hash(data: identity.certificateDER)),
            signatureVerified: true)
    }

    private func materialError(
        _ store: SigningStore,
        reference: String? = nil
    ) async -> InstallFailure {
        do {
            _ = try await store.signingMaterial(
                identityReference: reference,
                bundleHint: nil)
            XCTFail("expected signingMaterial to refuse")
            return .identityUnavailable("unreachable")
        } catch let failure as InstallFailure {
            return failure
        } catch {
            XCTFail("unexpected error: \(error)")
            return .identityUnavailable("unreachable")
        }
    }

    func testCorruptSavedSigningIndexDoesNotPreventStoreRestore() async throws {
        let vault = InMemoryCredentialVault()
        try vault.store(string: "not-json", forKey: "identities")
        let store = SigningStore(vault: vault)

        await store.load()

        XCTAssertTrue(store.identities.isEmpty)
        XCTAssertNotNil(store.lastError)
    }

    func testFreshSigningStoreLoadsWithoutKeychainEntries() async {
        let store = SigningStore(vault: InMemoryCredentialVault())
        await store.load()
        XCTAssertTrue(store.identities.isEmpty)
        XCTAssertTrue(store.accounts.isEmpty)
        XCTAssertTrue(store.nativeAppleSessions.isEmpty)
    }

    func testImportedIdentityIsUsable() {
        let store = makeStore()
        importFixture(into: store)
        XCTAssertTrue(store.hasUsableIdentity)
        XCTAssertNotNil(store.preferredIdentity)
        XCTAssertEqual(store.identities.count, 1)
    }

    func testImportRejectsUnverifiedProvisioningProfileBeforePersistingIdentity() throws {
        let profileData = try PropertyListSerialization.data(
            fromPropertyList: [
                "UUID": UUID().uuidString,
                "CreationDate": Date().addingTimeInterval(-60),
                "ExpirationDate": Date().addingTimeInterval(86_400),
                "TeamIdentifier": ["TEAM123"],
                "DeveloperCertificates": [Data([1, 2, 3])],
                "Entitlements": [
                    "application-identifier": "TEAM123.com.example.app",
                    "team-identifier": "TEAM123",
                ],
            ],
            format: .binary,
            options: 0)
        let store = makeStore()

        let imported = store.importP12(
            data: PKCS12ImportTests.fixture,
            password: PKCS12ImportTests.password,
            profileData: profileData)

        XCTAssertFalse(imported)
        XCTAssertTrue(store.identities.isEmpty)
        XCTAssertTrue(store.lastError?.contains("unverified Apple signature") == true)
    }

    func testStoredSigningIdentityEncodesNativeIssuedCertificateMetadata() throws {
        let record = StoredSigningIdentity(
            label: "Apple Development",
            p12Base64: nil,
            password: nil,
            profileBase64: "",
            certificateFingerprint: String(repeating: "a", count: 64),
            issuedCertificateDERBase64: "AQID",
            issuedChainDERBase64: ["BAUG"],
            issuedKeychainTagBase64: "a2FnaXN0b3JlLmNzci50ZXN0"
        )

        let data = try JSONEncoder().encode(record)
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["issuedCertificateDERBase64"] as? String, "AQID")
        XCTAssertEqual(object["issuedChainDERBase64"] as? [String], ["BAUG"])
        XCTAssertEqual(
            object["issuedKeychainTagBase64"] as? String,
            "a2FnaXN0b3JlLmNzci50ZXN0")

        let restored = try JSONDecoder().decode(StoredSigningIdentity.self, from: data)
        XCTAssertEqual(restored.issuedCertificateDERBase64, "AQID")
        XCTAssertEqual(restored.issuedChainDERBase64, ["BAUG"])
        XCTAssertEqual(restored.issuedKeychainTagBase64, "a2FnaXN0b3JlLmNzci50ZXN0")
    }

    func testStoredSigningIdentityDecodesLegacyIndexWithoutIssuedFields() throws {
        let legacy = Data(
            """
            {"label":"Legacy","p12Base64":"AQID","password":"test","profileBase64":"","certificateFingerprint":null}
            """.utf8)

        let restored = try JSONDecoder().decode(StoredSigningIdentity.self, from: legacy)

        XCTAssertEqual(restored.label, "Legacy")
        XCTAssertNil(restored.issuedCertificateDERBase64)
        XCTAssertNil(restored.issuedChainDERBase64)
        XCTAssertNil(restored.issuedKeychainTagBase64)
    }

    func testLegacyPKCS12IdentityPersistsAcrossStoreReload() async {
        let vault = InMemoryCredentialVault()
        let first = SigningStore(vault: vault)
        importFixture(into: first)
        XCTAssertEqual(first.identities.count, 1)

        let restored = SigningStore(vault: vault)
        await restored.load()

        XCTAssertEqual(restored.identities.count, 1)
        XCTAssertEqual(
            restored.identities.first?.stableReference,
            first.identities.first?.stableReference)
    }

    func testPendingCSRMetadataPersistsAcrossStoreReload() async throws {
        let vault = InMemoryCredentialVault()
        let first = SigningStore(vault: vault)
        let request = CertificateIssuer.PendingRequest(
            csrDER: Data([0x30, 0x03, 0x01, 0x01, 0x00]),
            commonName: "Apple Development",
            teamIdentifier: "TEAM123456",
            keychainApplicationTag: Data("kagistore.csr.test".utf8),
            portalRequestID: "portal-request-123",
            submissionAttempted: true)

        try first.savePendingCertificateRequest(request)

        let restored = SigningStore(vault: vault)
        await restored.load()

        XCTAssertEqual(restored.pendingCertificateRequest?.csrDER, request.csrDER)
        XCTAssertEqual(restored.pendingCertificateRequest?.teamIdentifier, request.teamIdentifier)
        XCTAssertEqual(
            restored.pendingCertificateRequest?.keychainApplicationTag,
            request.keychainApplicationTag)
        XCTAssertEqual(restored.pendingCertificateRequest?.portalRequestID, "portal-request-123")
        XCTAssertTrue(restored.pendingCertificateRequest?.submissionAttempted == true)
    }

    func testManualCSRSubmissionStatePreventsAutomaticResubmissionAfterReload() async throws {
        let vault = InMemoryCredentialVault()
        let store = SigningStore(vault: vault)
        let request = CertificateIssuer.PendingRequest(
            csrDER: Data([0x30, 0x00]),
            commonName: "Apple Development",
            teamIdentifier: "TEAM123456",
            keychainApplicationTag: Data("manual-csr-test".utf8))
        try store.savePendingCertificateRequest(request)
        try store.markPendingCertificateRequestSubmittedManually()

        let restored = SigningStore(vault: vault)
        await restored.load()

        XCTAssertTrue(restored.pendingCertificateRequest?.submissionAttempted == true)
        XCTAssertNil(restored.pendingCertificateRequest?.portalRequestID)
    }

    func testLegacyPendingCSRRecordDecodesWithoutPortalSubmissionFields() async throws {
        let vault = InMemoryCredentialVault()
        let legacy = """
            {"csrDERBase64":"MAA=","commonName":"Apple Development","teamIdentifier":"TEAM123456","keychainApplicationTagBase64":"a2FnaXN0b3JlLmNzci50ZXN0"}
            """
        try vault.store(string: legacy, forKey: "apple-certificate-pending-request")

        let store = SigningStore(vault: vault)
        await store.load()

        XCTAssertEqual(store.pendingCertificateRequest?.teamIdentifier, "TEAM123456")
        XCTAssertNil(store.pendingCertificateRequest?.portalRequestID)
        XCTAssertFalse(store.pendingCertificateRequest?.submissionAttempted ?? true)
    }

    func testRemovingIdentityUsesItsStableReferenceAndClearsStoredCredential() throws {
        let store = makeStore()
        importFixture(into: store)
        let identity = try XCTUnwrap(store.identities.first)
        XCTAssertNotNil(store.exportableCertificate(for: identity.stableReference))
        XCTAssertEqual(try store.exportableCertificates().count, 1)

        try store.removeIdentity(stableReference: identity.stableReference)

        XCTAssertTrue(store.identities.isEmpty)
        XCTAssertTrue(try store.exportableCertificates().isEmpty)
        XCTAssertFalse(store.isRevoked(identity))
    }

    func testStableIdentityReferenceIsTheCertificateFingerprint() {
        let store = makeStore()
        importFixture(into: store)
        let identity = store.identities[0]
        let expected = SHA256.hash(data: identity.certificateDER)
            .map { String(format: "%02x", $0) }
            .joined()

        XCTAssertEqual(identity.stableReference, expected)
        XCTAssertEqual(
            PKCS12Identity.fingerprint(for: identity.certificateDER),
            identity.stableReference)
        XCTAssertEqual(identity.stableReference.count, 64)
        XCTAssertNotEqual(identity.stableReference, identity.label)
    }

    func testUsableIdentityPassesPreflightUpToTheMissingProfile() async {
        let store = makeStore()
        importFixture(into: store)
        store.recordRevocation(verifiedGoodStatus(for: store.identities[0]), for: store.identities[0])
        // The identity leg passes; the run then stops at the profile
        // guard, which only a usable identity can reach.
        guard case .profileRejected = await materialError(store) else {
            return XCTFail("expected profileRejected once the identity passed")
        }
    }

    func testStableCertificateReferenceSelectsTheIdentityWithoutUsingItsLabel() async {
        let store = makeStore()
        importFixture(into: store)
        let identity = store.identities[0]
        store.recordRevocation(verifiedGoodStatus(for: identity), for: identity)

        guard
            case .profileRejected = await materialError(
                store, reference: identity.stableReference)
        else {
            return XCTFail("exact certificate reference should pass identity checks")
        }
    }

    func testMissingPinnedCertificateDoesNotFallBackToAnotherIdentity() async {
        let store = makeStore()
        importFixture(into: store)
        let missingReference = String(repeating: "0", count: 64)

        guard
            case .identityUnavailable = await materialError(
                store, reference: missingReference)
        else {
            return XCTFail("a missing exact reference must fail closed")
        }
    }

    func testRevokedIdentityIsNeverSelected() async {
        let store = makeStore()
        importFixture(into: store)
        store.recordRevocation(
            RevocationStatus(state: .revoked),
            for: store.identities[0])
        XCTAssertTrue(store.isRevoked(store.identities[0]))
        XCTAssertFalse(
            store.hasUsableIdentity,
            "a revoked identity is never usable")
        XCTAssertNil(
            store.preferredIdentity,
            "a revoked identity is never the default pick")
        guard case .identityUnavailable(let detail) = await materialError(store) else {
            return XCTFail("expected identityUnavailable")
        }
        XCTAssertTrue(detail.contains("expired or revoked"), detail)
    }

    func testExplicitReferenceToARevokedIdentityIsRefusedByName() async {
        let store = makeStore()
        importFixture(into: store)
        let label = store.identities[0].label
        store.recordRevocation(
            RevocationStatus(state: .revoked),
            for: store.identities[0])
        guard
            case .identityUnavailable(let detail) = await materialError(
                store,
                reference: label)
        else {
            return XCTFail("expected identityUnavailable")
        }
        XCTAssertTrue(detail.contains("revoked"), detail)
    }

    func testExpiredIdentityIsNeverSelected() async {
        let store = makeStore()
        importExpired(into: store)
        XCTAssertEqual(store.identities.count, 1)
        XCTAssertFalse(store.hasUsableIdentity)
        XCTAssertNil(store.preferredIdentity)
        guard case .identityUnavailable(let detail) = await materialError(store) else {
            return XCTFail("expected identityUnavailable")
        }
        XCTAssertTrue(detail.contains("expired or revoked"), detail)
    }

    func testExpiredIdentityIsSkippedWhenAUsableOneRemains() async {
        let store = makeStore()
        importExpired(into: store)
        importFixture(into: store)
        store.recordRevocation(verifiedGoodStatus(for: store.identities[1]), for: store.identities[1])
        XCTAssertEqual(store.identities.count, 2)
        XCTAssertTrue(store.hasUsableIdentity)
        XCTAssertEqual(
            store.preferredIdentity?.label,
            store.identities[1].label,
            "the fallback walks past the expired identity")
        guard case .profileRejected = await materialError(store) else {
            return XCTFail("the usable identity must win the pick")
        }
    }

    private static let expiredFixture = Data(
        base64Encoded: """
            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
            """)!
}
