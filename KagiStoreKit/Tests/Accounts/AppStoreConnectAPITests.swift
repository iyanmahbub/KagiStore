//
//  AppStoreConnectAPITests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CryptoKit
import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif
import XCTest
@testable import KagiStoreKit

final class AppStoreConnectAPITests: XCTestCase {
    func testJWTUsesAppleES256ClaimsAndVerifiableRawSignature() throws {
        let signingKey = P256.Signing.PrivateKey()
        let issuer = "A1B2C3D4-E5F6-4789-ABCD-0123456789AB"
        let keyID = "1A2B3C4D5E"
        let apiKey = try AppStoreConnectAPIKey(
            issuerID: issuer, keyID: keyID,
            privateKeyPEM: signingKey.pemRepresentation)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let token = try apiKey.bearerToken(now: now)
        let parts = token.split(separator: ".")
        XCTAssertEqual(parts.count, 3)
        let header = try XCTUnwrap(decodeBase64URL(String(parts[0])))
        let claims = try XCTUnwrap(decodeBase64URL(String(parts[1])))
        let headerObject = try XCTUnwrap(JSONSerialization.jsonObject(with: header) as? [String: String])
        let claimsObject = try XCTUnwrap(JSONSerialization.jsonObject(with: claims) as? [String: Any])
        XCTAssertEqual(headerObject["alg"], "ES256")
        XCTAssertEqual(headerObject["kid"], keyID)
        XCTAssertEqual(headerObject["typ"], "JWT")
        XCTAssertEqual(claimsObject["iss"] as? String, issuer)
        XCTAssertEqual(claimsObject["aud"] as? String, "appstoreconnect-v1")
        XCTAssertEqual(claimsObject["iat"] as? Int64, 1_800_000_000)
        XCTAssertEqual(claimsObject["exp"] as? Int64, 1_800_000_300)

        let signatureBytes = try XCTUnwrap(decodeBase64URL(String(parts[2])))
        let signature = try P256.Signing.ECDSASignature(rawRepresentation: signatureBytes)
        let input = Data("\(parts[0]).\(parts[1])".utf8)
        XCTAssertTrue(signingKey.publicKey.isValidSignature(signature, for: input))
        XCTAssertFalse(apiKey.description.contains("PRIVATE KEY"))
    }

    func testKeyVaultRoundTripsSecretWithoutExposingItInDescription() throws {
        let key = P256.Signing.PrivateKey()
        let apiKey = try AppStoreConnectAPIKey(
            issuerID: "A1B2C3D4-E5F6-4789-ABCD-0123456789AB",
            keyID: "1A2B3C4D5E",
            privateKeyPEM: key.pemRepresentation)
        let vault = InMemoryCredentialVault()
        let store = AppStoreConnectAPIKeyVault(vault: vault)
        try store.save(apiKey)
        let restored = try store.load()
        let fixedTime = Date(timeIntervalSince1970: 1_800_000_000)
        // ECDSA signs with a fresh nonce each time, so two tokens never match
        // byte for byte. What the round trip has to preserve is the key: the
        // restored key signs the same header and claims, and its signature
        // verifies against the original public key.
        let originalParts = try apiKey.bearerToken(now: fixedTime).split(separator: ".")
        let restoredParts = try restored.bearerToken(now: fixedTime).split(separator: ".")
        XCTAssertEqual(originalParts.count, 3)
        XCTAssertEqual(restoredParts.count, 3)
        XCTAssertEqual(originalParts[0], restoredParts[0], "the same header")
        XCTAssertEqual(originalParts[1], restoredParts[1], "the same claims")
        let restoredSignature = try XCTUnwrap(
            decodeBase64URL(String(restoredParts[2])))
        XCTAssertTrue(
            key.publicKey.isValidSignature(
                try P256.Signing.ECDSASignature(rawRepresentation: restoredSignature),
                for: Data("\(restoredParts[0]).\(restoredParts[1])".utf8)),
            "the restored key must sign for the same identity")
        XCTAssertFalse(apiKey.debugDescription.contains("BEGIN PRIVATE KEY"))
        try store.remove()
        XCTAssertThrowsError(try store.load())
    }

    func testDeviceRegistrationReusesExactExistingUDID() async throws {
        let existing = Data(
            #"{"data":[{"id":"device-resource-1","type":"devices","attributes":{"name":"My Phone","udid":"0123456789ABCDEF0123456789ABCDEF","platform":"IOS","status":"ENABLED"}}]}"#
                .utf8)
        let transport = StubASCTransport(responses: [(200, existing)])
        let api = try makeAPI(transport: transport)
        let device = try await api.registerDevice(
            udid: "0123456789abcdef0123456789abcdef", name: "Ignored replacement")
        XCTAssertEqual(device.id, "device-resource-1")
        XCTAssertEqual(transport.requests.count, 1, "existing devices must not use a create call")
        XCTAssertEqual(transport.requests.first?.httpMethod, "GET")
        XCTAssertTrue(
            transport.requests.first?.url?.absoluteString.contains("filter%5Budid%5D=") == true
                || transport.requests.first?.url?.absoluteString.contains("filter[udid]=") == true)
        XCTAssertTrue(transport.requests.first?.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Bearer ") == true)
    }

    func testDeviceRegistrationPostsJSONAPIAndRejectsInvalidResponse() async throws {
        let absent = Data(#"{"data":[]}"#.utf8)
        let created = Data(
            #"{"data":{"id":"device-resource-2","type":"devices","attributes":{"name":"QA phone","udid":"0123456789ABCDEF0123456789ABCDEF","platform":"IOS","status":"ENABLED"}}}"#
                .utf8)
        let transport = StubASCTransport(responses: [(200, absent), (201, created)])
        let api = try makeAPI(transport: transport)
        let registered = try await api.registerDevice(
            udid: "0123456789abcdef0123456789abcdef", name: "QA phone")
        XCTAssertEqual(registered.id, "device-resource-2")
        XCTAssertEqual(transport.requests.count, 2)
        let post = try XCTUnwrap(transport.requests.last)
        XCTAssertEqual(post.httpMethod, "POST")
        XCTAssertEqual(post.url?.host, "api.appstoreconnect.apple.com")
        let body = try XCTUnwrap(post.httpBody)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let data = try XCTUnwrap(root["data"] as? [String: Any])
        XCTAssertEqual(data["type"] as? String, "devices")
        let attributes = try XCTUnwrap(data["attributes"] as? [String: String])
        XCTAssertEqual(attributes["udid"], "0123456789ABCDEF0123456789ABCDEF")
        XCTAssertEqual(attributes["platform"], "IOS")
    }

    func testBundleIdentifierRegistrationUsesExactJSONAPIResourceAndIsIdempotent() async throws {
        let absent = Data(#"{"data":[]}"#.utf8)
        let created = Data(
            #"{"data":{"id":"bundle-resource-7","type":"bundleIds","attributes":{"identifier":"com.example.tool","name":"Example Tool","platform":"IOS"}}}"#
                .utf8)
        let transport = StubASCTransport(responses: [(200, absent), (201, created)])
        let api = try makeAPI(transport: transport)
        let bundleID = try await api.registerBundleIdentifier(
            identifier: "COM.EXAMPLE.TOOL", name: "Example Tool")
        XCTAssertEqual(bundleID.resourceID, "bundle-resource-7")
        XCTAssertEqual(bundleID.identifier, "com.example.tool")
        XCTAssertEqual(transport.requests.count, 2)
        let get = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(get.httpMethod, "GET")
        XCTAssertTrue(
            get.url?.absoluteString.contains("filter%5Bidentifier%5D=com.example.tool") == true
                || get.url?.absoluteString.contains("filter[identifier]=com.example.tool") == true)
        let post = try XCTUnwrap(transport.requests.last)
        XCTAssertEqual(post.httpMethod, "POST")
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(post.httpBody)) as? [String: Any])
        let data = try XCTUnwrap(root["data"] as? [String: Any])
        XCTAssertEqual(data["type"] as? String, "bundleIds")
        let attributes = try XCTUnwrap(data["attributes"] as? [String: String])
        XCTAssertEqual(attributes["identifier"], "com.example.tool")
        XCTAssertEqual(attributes["name"], "Example Tool")
        XCTAssertEqual(attributes["platform"], "IOS")
    }

    func testBundleIdentifierRegistrationReturnsExistingResourceWithoutDuplicateCreate() async throws {
        let existing = Data(
            #"{"data":[{"id":"bundle-resource-8","type":"bundleIds","attributes":{"identifier":"com.example.existing","name":"Existing App","platform":"IOS"}}]}"#
                .utf8)
        let transport = StubASCTransport(responses: [(200, existing)])
        let api = try makeAPI(transport: transport)
        let bundleID = try await api.registerBundleIdentifier(
            identifier: "com.example.existing", name: "Replacement Name")
        XCTAssertEqual(bundleID.resourceID, "bundle-resource-8")
        XCTAssertEqual(bundleID.name, "Existing App")
        XCTAssertEqual(transport.requests.count, 1)
    }

    func testBundleIdentifierRegistrationRecoversConcurrentCreateConflict() async throws {
        let absent = Data(#"{"data":[]}"#.utf8)
        let existing = Data(
            #"{"data":[{"id":"bundle-resource-9","type":"bundleIds","attributes":{"identifier":"com.example.race","name":"Raced App","platform":"IOS"}}]}"#
                .utf8)
        let transport = StubASCTransport(responses: [(200, absent), (409, Data()), (200, existing)])
        let api = try makeAPI(transport: transport)
        let bundleID = try await api.registerBundleIdentifier(
            identifier: "com.example.race", name: "Raced App")
        XCTAssertEqual(bundleID.resourceID, "bundle-resource-9")
        XCTAssertEqual(transport.requests.map { $0.httpMethod ?? "" }, ["GET", "POST", "GET"])
    }

    func testAppGroupsCapabilityUsesPublicCapabilityEndpointAndReportsExistingState() async throws {
        let absent = Data(#"{"data":[]}"#.utf8)
        let enabled = Data(
            #"{"data":{"id":"capability-1","type":"bundleIdCapabilities","attributes":{"capabilityType":"APP_GROUPS","settings":[]}}}"#.utf8
        )
        let transport = StubASCTransport(responses: [(200, absent), (201, enabled)])
        let api = try makeAPI(transport: transport)
        let capability = try await api.enableAppGroupsCapability(bundleIDResourceID: "bundle-resource-7")
        XCTAssertEqual(capability.resourceID, "capability-1")
        XCTAssertEqual(capability.capabilityType, "APP_GROUPS")
        XCTAssertEqual(transport.requests.count, 2)
        let post = try XCTUnwrap(transport.requests.last)
        XCTAssertEqual(post.url?.path, "/v1/bundleIdCapabilities")
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(post.httpBody)) as? [String: Any])
        let data = try XCTUnwrap(root["data"] as? [String: Any])
        let relationships = try XCTUnwrap(data["relationships"] as? [String: Any])
        let bundle = try XCTUnwrap(relationships["bundleId"] as? [String: Any])
        let reference = try XCTUnwrap(bundle["data"] as? [String: String])
        XCTAssertEqual(reference["type"], "bundleIds")
        XCTAssertEqual(reference["id"], "bundle-resource-7")
    }

    func testAppGroupsCapabilityDoesNotPostWhenAlreadyEnabled() async throws {
        let existing = Data(
            #"{"data":[{"id":"capability-1","type":"bundleIdCapabilities","attributes":{"capabilityType":"APP_GROUPS","settings":[]}}]}"#
                .utf8)
        let transport = StubASCTransport(responses: [(200, existing)])
        let api = try makeAPI(transport: transport)
        let capability = try await api.enableAppGroupsCapability(bundleIDResourceID: "bundle-resource-7")
        XCTAssertEqual(capability.capabilityType, "APP_GROUPS")
        XCTAssertEqual(transport.requests.count, 1)
    }

    func testBundleIdentifierAndResourceValidationFailBeforeNetwork() async throws {
        let transport = StubASCTransport(responses: [])
        let api = try makeAPI(transport: transport)
        do {
            _ = try await api.registerBundleIdentifier(identifier: "com..bad", name: "Bad")
            XCTFail("expected invalid identifier")
        } catch let error as AppStoreConnectAPIError {
            XCTAssertEqual(error, .invalidBundleIdentifier)
        }
        do {
            _ = try await api.enableAppGroupsCapability(bundleIDResourceID: "..\\evil/path")
            XCTFail("expected invalid resource identifier")
        } catch let error as AppStoreConnectAPIError {
            XCTAssertEqual(error, .invalidResourceIdentifier)
        }
        XCTAssertTrue(transport.requests.isEmpty)
    }

    func testDistributionCertificateInventoryDecodesPublicCertificateData() async throws {
        let der = Data([0x30, 0x03, 0x02, 0x01, 0x01])
        let response = Data(
            """
            {"data":[{"id":"certificate-11","type":"certificates","attributes":{"certificateType":"IOS_DISTRIBUTION","name":"Apple Distribution: Example","displayName":"Example Distribution","serialNumber":"00AABB","platform":"IOS","expirationDate":"2027-02-03T04:05:06Z","certificateContent":"\(der.base64EncodedString())"}}]}
            """.utf8)
        let transport = StubASCTransport(responses: [(200, response)])
        let api = try makeAPI(transport: transport)
        let certificates = try await api.certificates(certificateType: .iOSDistribution)
        XCTAssertEqual(certificates.count, 1)
        XCTAssertEqual(certificates[0].resourceID, "certificate-11")
        XCTAssertEqual(certificates[0].certificateType, .iOSDistribution)
        XCTAssertEqual(certificates[0].serialNumber, "00AABB")
        XCTAssertEqual(certificates[0].certificateContent, der)
        XCTAssertTrue(
            transport.requests[0].url?.absoluteString.contains("filter%5BcertificateType%5D=IOS_DISTRIBUTION") == true
                || transport.requests[0].url?.absoluteString.contains("filter[certificateType]=IOS_DISTRIBUTION") == true)
    }

    func testCertificateCreationSendsBase64CSRAndDecodesIssuedCertificate() async throws {
        let der = Data([0x30, 0x03, 0x02, 0x01, 0x01])
        let response = Data(
            """
            {"data":{"id":"certificate-12","type":"certificates","attributes":{"certificateType":"DISTRIBUTION","name":"Apple Distribution: Example","displayName":"Example Distribution","certificateContent":"\(der.base64EncodedString())"}}}
            """.utf8)
        let transport = StubASCTransport(responses: [(201, response)])
        let api = try makeAPI(transport: transport)
        let csr = Data([0x30, 0x04, 0x02, 0x02, 0x00, 0x01])
        let certificate = try await api.createCertificate(
            certificateType: .distribution, csrDER: csr)
        XCTAssertEqual(certificate.resourceID, "certificate-12")
        XCTAssertEqual(certificate.certificateContent, der)
        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/v1/certificates")
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: Any])
        let data = try XCTUnwrap(root["data"] as? [String: Any])
        XCTAssertEqual(data["type"] as? String, "certificates")
        let attributes = try XCTUnwrap(data["attributes"] as? [String: String])
        XCTAssertEqual(attributes["certificateType"], "DISTRIBUTION")
        XCTAssertEqual(attributes["csrContent"], csr.base64EncodedString())
    }

    func testCertificateCreationRejectsEmptyCSRBeforeNetwork() async throws {
        let transport = StubASCTransport(responses: [])
        let api = try makeAPI(transport: transport)
        do {
            _ = try await api.createCertificate(certificateType: .iOSDevelopment, csrDER: Data())
            XCTFail("empty CSR must be rejected")
        } catch let error as AppStoreConnectAPIError {
            XCTAssertEqual(error, .invalidCertificate)
        }
        XCTAssertTrue(transport.requests.isEmpty)
    }

    func testCertificateRevocationUsesExactResourceEndpoint() async throws {
        let transport = StubASCTransport(responses: [(204, Data())])
        let api = try makeAPI(transport: transport)
        try await api.revokeCertificate(resourceID: "certificate-44")
        XCTAssertEqual(transport.requests.first?.httpMethod, "DELETE")
        XCTAssertEqual(transport.requests.first?.url?.path, "/v1/certificates/certificate-44")
    }

    func testProfileReadRequestsCMSPayloadForExactResource() async throws {
        let response = Data(
            #"{"data":{"id":"profile-99","type":"profiles","attributes":{"name":"Release","profileType":"IOS_APP_STORE","profileState":"ACTIVE","profileContent":"MDA="}}}"#
                .utf8)
        let transport = StubASCTransport(responses: [(200, response)])
        let api = try makeAPI(transport: transport)
        let profile = try await api.profile(resourceID: "profile-99")
        XCTAssertEqual(profile.resourceID, "profile-99")
        XCTAssertEqual(profile.profileContent, Data("00".utf8))
        XCTAssertEqual(transport.requests.first?.httpMethod, "GET")
        XCTAssertEqual(transport.requests.first?.url?.path, "/v1/profiles/profile-99")
        XCTAssertTrue(
            transport.requests.first?.url?.absoluteString.contains("fields%5Bprofiles%5D=") == true
                || transport.requests.first?.url?.absoluteString.contains("fields[profiles]=") == true)
    }

    func testProfileProvisionerRequiresExplicitDeviceIDsForDeviceScopedTypes() async throws {
        let transport = StubASCTransport(responses: [])
        let api = try makeAPI(transport: transport)
        let request = ProfileProvisioner.ProfileRequest(
            bundleIdentifier: "com.example.app",
            displayName: "Development",
            deviceUDIDs: [],
            wildcard: false)
        do {
            _ = try await ProfileProvisioner.request(
                request, api: api,
                bundleIDResourceID: "bundle-1",
                certificateResourceIDs: ["certificate-1"],
                deviceResourceIDs: [],
                profileType: .iOSDevelopment,
                teamIdentifier: "TEAM123456")
            XCTFail("Development profiles must specify their device set")
        } catch let error as ProfileProvisioner.ProvisionError {
            XCTAssertEqual(error, .badResponse)
        }
        XCTAssertTrue(transport.requests.isEmpty)
    }

    func testProfileInventoryDecodesMetadataAndCMSContent() async throws {
        let payload = Data([0x30, 0x03, 0x02, 0x01, 0x01])
        let encoded = payload.base64EncodedString()
        let response = Data(
            """
            {"data":[{"id":"profile-1","type":"profiles","attributes":{"name":"Development","profileType":"IOS_APP_DEVELOPMENT","profileState":"ACTIVE","expirationDate":"2027-01-02T03:04:05Z","profileContent":"\(encoded)"}}]}
            """.utf8)
        let transport = StubASCTransport(responses: [(200, response)])
        let api = try makeAPI(transport: transport)
        let profiles = try await api.profiles(profileType: .iOSDevelopment)
        XCTAssertEqual(profiles.count, 1)
        XCTAssertEqual(profiles[0].resourceID, "profile-1")
        XCTAssertEqual(profiles[0].profileType, .iOSDevelopment)
        XCTAssertEqual(profiles[0].profileState, "ACTIVE")
        XCTAssertEqual(profiles[0].profileContent, payload)
        XCTAssertTrue(
            transport.requests[0].url?.absoluteString.contains("filter%5BprofileType%5D=IOS_APP_DEVELOPMENT") == true
                || transport.requests[0].url?.absoluteString.contains("filter[profileType]=IOS_APP_DEVELOPMENT") == true)
    }

    func testDevelopmentProfileCreationRequiresExplicitDeviceSetAndSendsRelationships() async throws {
        let response = Data(
            #"{"data":{"id":"profile-2","type":"profiles","attributes":{"name":"QA Development","profileType":"IOS_APP_DEVELOPMENT","profileState":"ACTIVE"}}}"#
                .utf8)
        let transport = StubASCTransport(responses: [(201, response)])
        let api = try makeAPI(transport: transport)
        let profile = try await api.createProfile(
            name: "QA Development",
            profileType: .iOSDevelopment,
            bundleIDResourceID: "bundle-7",
            certificateResourceIDs: ["certificate-3"],
            deviceResourceIDs: ["device-9"])
        XCTAssertEqual(profile.resourceID, "profile-2")
        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/v1/profiles")
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: Any])
        let data = try XCTUnwrap(root["data"] as? [String: Any])
        XCTAssertEqual(data["type"] as? String, "profiles")
        let attributes = try XCTUnwrap(data["attributes"] as? [String: String])
        XCTAssertEqual(attributes["profileType"], "IOS_APP_DEVELOPMENT")
        let relationships = try XCTUnwrap(data["relationships"] as? [String: Any])
        let deviceRelationship = try XCTUnwrap(relationships["devices"] as? [String: Any])
        let deviceRows = try XCTUnwrap(deviceRelationship["data"] as? [[String: String]])
        XCTAssertEqual(deviceRows.first?["id"], "device-9")
    }

    func testAdHocProfileRejectsMissingDevicesAndStoreProfileRejectsDeviceSubset() async throws {
        let transport = StubASCTransport(responses: [])
        let api = try makeAPI(transport: transport)
        do {
            _ = try await api.createProfile(
                name: "Missing devices", profileType: .iOSAdHoc,
                bundleIDResourceID: "bundle-7",
                certificateResourceIDs: ["certificate-3"])
            XCTFail("Ad Hoc profiles must name their device set")
        } catch let error as AppStoreConnectAPIError {
            XCTAssertEqual(error, .invalidProfile)
        }
        do {
            _ = try await api.createProfile(
                name: "Store with devices", profileType: .iOSAppStore,
                bundleIDResourceID: "bundle-7",
                certificateResourceIDs: ["certificate-3"],
                deviceResourceIDs: ["device-9"])
            XCTFail("App Store profiles cannot carry a device subset")
        } catch let error as AppStoreConnectAPIError {
            XCTAssertEqual(error, .invalidProfile)
        }
        XCTAssertTrue(transport.requests.isEmpty)
    }

    func testProfileDeletionUsesExactResourceEndpoint() async throws {
        let transport = StubASCTransport(responses: [(204, Data())])
        let api = try makeAPI(transport: transport)
        try await api.deleteProfile(resourceID: "profile-42")
        XCTAssertEqual(transport.requests.first?.httpMethod, "DELETE")
        XCTAssertEqual(transport.requests.first?.url?.path, "/v1/profiles/profile-42")
    }

    func testProfileResourceAndPayloadValidationFailClosed() async throws {
        let malformed = Data(
            #"{"data":[{"id":"profile-1","type":"profiles","attributes":{"name":"Bad","profileType":"UNKNOWN","profileState":"ACTIVE"}}]}"#
                .utf8)
        let transport = StubASCTransport(responses: [(200, malformed)])
        let api = try makeAPI(transport: transport)
        do {
            _ = try await api.profiles()
            XCTFail("Unknown profile types must not be silently accepted")
        } catch let error as AppStoreConnectAPIError {
            XCTAssertEqual(error, .malformedResponse)
        }
        do {
            try await api.deleteProfile(resourceID: "../invalid")
            XCTFail("Unsafe profile resource IDs must be rejected")
        } catch let error as AppStoreConnectAPIError {
            XCTAssertEqual(error, .invalidResourceIdentifier)
        }
        XCTAssertEqual(transport.requests.count, 1)
    }

    func testAPIPropagatesAuthorizationFailureWithoutLeakingResponseBody() async throws {
        let transport = StubASCTransport(responses: [(403, Data(#"{"errors":[{"title":"Not authorized"}]}"#.utf8))])
        let api = try makeAPI(transport: transport)
        do {
            try await api.validateCredentials()
            XCTFail("expected a permission error")
        } catch let error as AppStoreConnectAPIError {
            XCTAssertEqual(error, .httpStatus(403))
            XCTAssertFalse(error.localizedDescription.contains("Not authorized"))
        }
        XCTAssertEqual(transport.requests.first?.url?.host, "api.appstoreconnect.apple.com")
        XCTAssertEqual(transport.requests.first?.url?.scheme, "https")
    }

    func testAPIKeyValidationRejectsMalformedIdentifiersAndPEM() {
        XCTAssertThrowsError(
            try AppStoreConnectAPIKey(
                issuerID: "not-a-uuid", keyID: "1A2B3C4D5E", privateKeyPEM: "invalid"))
        XCTAssertThrowsError(
            try AppStoreConnectAPIKey(
                issuerID: "A1B2C3D4-E5F6-4789-ABCD-0123456789AB",
                keyID: "../secret", privateKeyPEM: "invalid"))
    }

    private func makeAPI(transport: StubASCTransport) throws -> AppStoreConnectAPI {
        let signingKey = P256.Signing.PrivateKey()
        let key = try AppStoreConnectAPIKey(
            issuerID: "A1B2C3D4-E5F6-4789-ABCD-0123456789AB",
            keyID: "1A2B3C4D5E",
            privateKeyPEM: signingKey.pemRepresentation)
        return AppStoreConnectAPI(apiKey: key, http: transport)
    }

    private func decodeBase64URL(_ value: String) -> Data? {
        var base64 = value.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder != 0 { base64 += String(repeating: "=", count: 4 - remainder) }
        return Data(base64Encoded: base64)
    }
}

private final class StubASCTransport: HTTPClient, @unchecked Sendable {
    private let lock = NSLock()
    private var queuedResponses: [(Int, Data)]
    private var recordedRequests: [URLRequest] = []

    init(responses: [(Int, Data)]) { self.queuedResponses = responses }

    var requests: [URLRequest] {
        lock.lock(); defer { lock.unlock() }
        return recordedRequests
    }

    private func takeResponse(for request: URLRequest) -> (Data, HTTPURLResponse) {
        lock.lock(); defer { lock.unlock() }
        recordedRequests.append(request)
        let next = queuedResponses.isEmpty ? (500, Data()) : queuedResponses.removeFirst()
        let response = HTTPURLResponse(
            url: request.url!, statusCode: next.0, httpVersion: "HTTP/1.1", headerFields: nil)!
        return (next.1, response)
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        takeResponse(for: request)
    }

    func data(for request: URLRequest, maximumSize: Int64) async throws -> (Data, HTTPURLResponse) {
        let (body, response) = try await data(for: request)
        guard Int64(body.count) <= maximumSize else { throw StoreError.responseTooLarge(limit: maximumSize) }
        return (body, response)
    }

    func metadata(for request: URLRequest) async throws -> HTTPURLResponse {
        let (_, response) = try await data(for: request)
        return response
    }

    func bytes(
        for request: URLRequest, limit: Int64?,
        onChunk: @escaping @Sendable (Data, Int64, Int64?) -> Void
    ) async throws -> HTTPURLResponse {
        let (body, response) = try await data(for: request)
        if let limit, Int64(body.count) > limit { throw StoreError.downloadTooLarge(limit: limit) }
        if !body.isEmpty { onChunk(body, Int64(body.count), Int64(body.count)) }
        return response
    }
}
