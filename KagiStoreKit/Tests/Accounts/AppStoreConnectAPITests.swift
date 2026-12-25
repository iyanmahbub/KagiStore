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
        XCTAssertEqual(try apiKey.bearerToken(now: fixedTime), try restored.bearerToken(now: fixedTime))
        XCTAssertFalse(apiKey.debugDescription.contains("BEGIN PRIVATE KEY"))
        try store.remove()
        XCTAssertThrowsError(try store.load())
    }

    func testDeviceRegistrationReusesExactExistingUDID() async throws {
        let existing = Data(#"{"data":[{"id":"device-resource-1","type":"devices","attributes":{"name":"My Phone","udid":"0123456789ABCDEF0123456789ABCDEF","platform":"IOS","status":"ENABLED"}}]}"#.utf8)
        let transport = StubASCTransport(responses: [(200, existing)])
        let api = try makeAPI(transport: transport)
        let device = try await api.registerDevice(
            udid: "0123456789abcdef0123456789abcdef", name: "Ignored replacement")
        XCTAssertEqual(device.id, "device-resource-1")
        XCTAssertEqual(transport.requests.count, 1, "existing devices must not use a create call")
        XCTAssertEqual(transport.requests.first?.httpMethod, "GET")
        XCTAssertTrue(transport.requests.first?.url?.absoluteString.contains("filter%5Budid%5D=") == true
            || transport.requests.first?.url?.absoluteString.contains("filter[udid]=") == true)
        XCTAssertTrue(transport.requests.first?.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Bearer ") == true)
    }

    func testDeviceRegistrationPostsJSONAPIAndRejectsInvalidResponse() async throws {
        let absent = Data(#"{"data":[]}"#.utf8)
        let created = Data(#"{"data":{"id":"device-resource-2","type":"devices","attributes":{"name":"QA phone","udid":"0123456789ABCDEF0123456789ABCDEF","platform":"IOS","status":"ENABLED"}}}"#.utf8)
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
        let created = Data(#"{"data":{"id":"bundle-resource-7","type":"bundleIds","attributes":{"identifier":"com.example.tool","name":"Example Tool","platform":"IOS"}}}"#.utf8)
        let transport = StubASCTransport(responses: [(200, absent), (201, created)])
        let api = try makeAPI(transport: transport)
        let bundleID = try await api.registerBundleIdentifier(
            identifier: "COM.EXAMPLE.TOOL", name: "Example Tool")
        XCTAssertEqual(bundleID.resourceID, "bundle-resource-7")
        XCTAssertEqual(bundleID.identifier, "com.example.tool")
        XCTAssertEqual(transport.requests.count, 2)
        let get = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(get.httpMethod, "GET")
        XCTAssertTrue(get.url?.absoluteString.contains("filter%5Bidentifier%5D=com.example.tool") == true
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
        let existing = Data(#"{"data":[{"id":"bundle-resource-8","type":"bundleIds","attributes":{"identifier":"com.example.existing","name":"Existing App","platform":"IOS"}}]}"#.utf8)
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
        let existing = Data(#"{"data":[{"id":"bundle-resource-9","type":"bundleIds","attributes":{"identifier":"com.example.race","name":"Raced App","platform":"IOS"}}]}"#.utf8)
        let transport = StubASCTransport(responses: [(200, absent), (409, Data()), (200, existing)])
        let api = try makeAPI(transport: transport)
        let bundleID = try await api.registerBundleIdentifier(
            identifier: "com.example.race", name: "Raced App")
        XCTAssertEqual(bundleID.resourceID, "bundle-resource-9")
        XCTAssertEqual(transport.requests.map { $0.httpMethod ?? "" }, ["GET", "POST", "GET"])
    }

    func testAppGroupsCapabilityUsesPublicCapabilityEndpointAndReportsExistingState() async throws {
        let absent = Data(#"{"data":[]}"#.utf8)
        let enabled = Data(#"{"data":{"id":"capability-1","type":"bundleIdCapabilities","attributes":{"capabilityType":"APP_GROUPS","settings":[]}}}"#.utf8)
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
        let existing = Data(#"{"data":[{"id":"capability-1","type":"bundleIdCapabilities","attributes":{"capabilityType":"APP_GROUPS","settings":[]}}]}"#.utf8)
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
        XCTAssertThrowsError(try AppStoreConnectAPIKey(
            issuerID: "not-a-uuid", keyID: "1A2B3C4D5E", privateKeyPEM: "invalid"))
        XCTAssertThrowsError(try AppStoreConnectAPIKey(
            issuerID: "A1B2C3D4-E5F6-4789-ABCD-0123456789AB",
            keyID: "../secret", privateKeyPEM: "invalid"))
    }

    func testCertificatesListParsesSummariesAndNeverRequestsContent() async throws {
        let payload = Data(#"{"data":[{"id":"cert-resource-1","type":"certificates","attributes":{"certificateType":"IOS_DEVELOPMENT","displayName":"Apple Development: Example (TEAMID)","name":"Example Dev","serialNumber":"5F3A9C01","platform":"IOS","expirationDate":"2027-01-15T08:00:00.000Z","activated":true,"certificateContent":"-----BEGIN CERTIFICATE-----MUST-NOT-BE-RETAINED-----END CERTIFICATE-----"}},{"id":"cert-resource-2","type":"certificates","attributes":{"certificateType":"MAC_APP_DEVELOPMENT","name":"Mac Dev","expirationDate":"2027-06-01T08:00:00Z","activated":false}},{"id":"../bad","type":"certificates","attributes":{"certificateType":"IOS_DEVELOPMENT"}},{"id":"cert-resource-3","type":"certificates","attributes":{"name":"missing type"}}]}"#.utf8)
        let transport = StubASCTransport(responses: [(200, payload)])
        let api = try makeAPI(transport: transport)
        let certificates = try await api.certificates(certificateType: "IOS_DEVELOPMENT")
        XCTAssertEqual(certificates.count, 2, "unsafe ids and typeless items are dropped")

        let first = try XCTUnwrap(certificates.first)
        XCTAssertEqual(first.resourceID, "cert-resource-1")
        XCTAssertEqual(first.certificateType, "IOS_DEVELOPMENT")
        XCTAssertEqual(first.name, "Example Dev")
        XCTAssertEqual(first.serialNumber, "5F3A9C01")
        XCTAssertEqual(first.platform, "IOS")
        XCTAssertEqual(first.expirationDate, Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertEqual(first.isActivated, true)

        let second = try XCTUnwrap(certificates.last)
        XCTAssertEqual(second.expirationDate, Date(timeIntervalSince1970: 1_811_836_800))
        XCTAssertEqual(second.isActivated, false, "an explicit false stays distinct from nil")

        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.url?.path, "/v1/certificates")
        let urlString = try XCTUnwrap(request.url?.absoluteString)
        XCTAssertTrue(urlString.contains("certificateType%5D=IOS_DEVELOPMENT")
            || urlString.contains("certificateType]=IOS_DEVELOPMENT"))
        XCTAssertTrue(urlString.contains("fields%5Bcertificates%5D=")
            || urlString.contains("fields[certificates]="))
        XCTAssertTrue(urlString.contains("certificateType%2CdisplayName")
            || urlString.contains("certificateType,displayName"))
        XCTAssertFalse(urlString.contains("certificateContent"),
            "list calls must not request certificate PEM material")
    }

    func testDevelopmentCertificatesUsesIOSDevelopmentFilter() async throws {
        let transport = StubASCTransport(responses: [(200, Data(#"{"data":[]}"#.utf8))])
        let api = try makeAPI(transport: transport)
        let certificates = try await api.developmentCertificates()
        XCTAssertTrue(certificates.isEmpty)
        let urlString = try XCTUnwrap(transport.requests.first?.url?.absoluteString)
        XCTAssertTrue(urlString.contains("IOS_DEVELOPMENT"))
    }

    func testProfilesListParsesSummaryAndBundleLinkageWithoutContent() async throws {
        let payload = Data(#"{"data":[{"id":"profile-resource-1","type":"profiles","attributes":{"name":"Example Dev Profile","uuid":"12345678-1234-1234-1234-123456789012","profileState":"ACTIVE","profileType":"IOS_APP_DEVELOPMENT","platform":"IOS","expirationDate":"2027-01-22T08:00:00.000Z","createdDate":"2027-01-15T08:00:00Z","profileContent":"BASE64-PROFILE-MUST-NOT-BE-RETAINED"},"relationships":{"bundleId":{"data":{"type":"bundleIds","id":"bundle-resource-7"}}}}]}"#.utf8)
        let transport = StubASCTransport(responses: [(200, payload)])
        let api = try makeAPI(transport: transport)
        let profiles = try await api.profiles(profileType: "IOS_APP_DEVELOPMENT")
        XCTAssertEqual(profiles.count, 1)

        let profile = try XCTUnwrap(profiles.first)
        XCTAssertEqual(profile.resourceID, "profile-resource-1")
        XCTAssertEqual(profile.name, "Example Dev Profile")
        XCTAssertEqual(profile.uuid, "12345678-1234-1234-1234-123456789012")
        XCTAssertEqual(profile.profileState, "ACTIVE")
        XCTAssertEqual(profile.profileType, "IOS_APP_DEVELOPMENT")
        XCTAssertEqual(profile.expirationDate, Date(timeIntervalSince1970: 1_800_604_800))
        XCTAssertEqual(profile.createdDate, Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertEqual(profile.bundleIDResourceID, "bundle-resource-7")

        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.url?.path, "/v1/profiles")
        let urlString = try XCTUnwrap(request.url?.absoluteString)
        XCTAssertTrue(urlString.contains("profileType%5D=IOS_APP_DEVELOPMENT")
            || urlString.contains("profileType]=IOS_APP_DEVELOPMENT"))
        XCTAssertFalse(urlString.contains("profileContent"),
            "list calls must not request profile payloads")
    }

    func testCertificateAndProfileTypeValidationFailsBeforeNetwork() async throws {
        let transport = StubASCTransport(responses: [])
        let api = try makeAPI(transport: transport)
        do {
            _ = try await api.certificates(certificateType: "IOS_DEV_BOGUS")
            XCTFail("expected invalid certificate type")
        } catch let error as AppStoreConnectAPIError {
            XCTAssertEqual(error, .invalidCertificateType)
        }
        do {
            _ = try await api.profiles(profileType: "IOS_APP_BOGUS")
            XCTFail("expected invalid profile type")
        } catch let error as AppStoreConnectAPIError {
            XCTAssertEqual(error, .invalidProfileType)
        }
        XCTAssertTrue(transport.requests.isEmpty)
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
