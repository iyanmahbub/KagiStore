//
//  AppleDeveloperPortalSessionTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest

@testable import KagiStoreKit

/// The portal's answer is a verdict, and the verdict decides what the app does
/// next: carry on, retry with a fresh machine identity, or ask the user to sign
/// in again. These tests pin the classification and the thrown failure, because
/// mis-reading 1100 as an ordinary refusal is what leaves a person staring at
/// Apple's raw sentence with no way forward.
final class AppleDeveloperPortalSessionTests: XCTestCase {
    // MARK: - Classification

    func testMissingResultCodeIsSuccess() {
        XCTAssertEqual(
            AppleDeveloperPortalClient.ResultCode.verdict(
                resultCode: nil, userMessage: nil, fallbackMessage: "refused"),
            .success)
    }

    func testZeroResultCodeIsSuccess() {
        XCTAssertEqual(
            AppleDeveloperPortalClient.ResultCode.verdict(
                resultCode: 0, userMessage: "ignored", fallbackMessage: "refused"),
            .success)
    }

    func testExpiredSessionIsClassifiedApartFromOtherRefusals() {
        XCTAssertEqual(
            AppleDeveloperPortalClient.ResultCode.verdict(
                resultCode: 1100,
                userMessage: "Your session has expired. Please log in.",
                fallbackMessage: "refused"),
            .sessionExpired)
        XCTAssertTrue(AppleDeveloperPortalClient.ResultCode.isSessionExpired(1100))
        XCTAssertFalse(AppleDeveloperPortalClient.ResultCode.isSessionExpired(0))
        XCTAssertFalse(AppleDeveloperPortalClient.ResultCode.isSessionExpired(nil))
    }

    func testEveryOtherCodeKeepsApplesOwnSentence() {
        XCTAssertEqual(
            AppleDeveloperPortalClient.ResultCode.verdict(
                resultCode: 5804,
                userMessage: "An App ID with Identifier 'a.b' is not available.",
                fallbackMessage: "refused"),
            .rejected("An App ID with Identifier 'a.b' is not available."))
        XCTAssertEqual(
            AppleDeveloperPortalClient.ResultCode.verdict(
                resultCode: 9400, userMessage: nil, fallbackMessage: "refused with 9400"),
            .rejected("refused with 9400"))
    }

    func testExpiredSessionHasOneUserFacingSentence() {
        XCTAssertEqual(
            AppleDeveloperPortalClient.Failure.sessionExpired.errorDescription,
            "Session Expired — Sign In Again")
        XCTAssertEqual(AppleDeveloperPortalClient.Failure.sessionExpiredMessage, "Session Expired — Sign In Again")
    }

    func testRetryBudgetIsExactlyOne() {
        XCTAssertEqual(AppleDeveloperPortalClient.sessionRefreshAttempts, 1)
    }

    // MARK: - Transport

    func testLocallyExpiredDeveloperTokenIsRejectedBeforeTransport() async throws {
        let transport = PortalStubTransport(resultCode: 0, message: nil, payload: ["appIds": []])
        let client = AppleDeveloperPortalClient(client: transport)
        do {
            _ = try await client.appIDs(
                session: try Self.session(expiresAt: Date(timeIntervalSince1970: 1)),
                anisette: Self.anisette(),
                teamIdentifier: "TEAM123456")
            XCTFail("A known-expired token must not be sent to Apple")
        } catch let failure as AppleDeveloperPortalClient.Failure {
            XCTAssertEqual(failure, .sessionExpired)
        }
        XCTAssertTrue(transport.requests.isEmpty)
    }

    func testPortalAnswerOf1100ThrowsSessionExpiredNotARejection() async throws {
        let transport = PortalStubTransport(resultCode: 1100, message: "Your session has expired. Please log in.")
        let client = AppleDeveloperPortalClient(client: transport)
        do {
            _ = try await client.appIDs(
                session: try Self.session(),
                anisette: Self.anisette(),
                teamIdentifier: "TEAM123456")
            XCTFail("A refused token must not be reported as a successful read")
        } catch let failure as AppleDeveloperPortalClient.Failure {
            XCTAssertEqual(failure, .sessionExpired)
        }
    }

    func testAppGroupInventoryUsesAppleApplicationGroupListContract() async throws {
        let transport = PortalStubTransport(
            resultCode: 0, message: nil,
            payload: [
                "applicationGroupList": [
                    [
                        "applicationGroup": "group-resource-1",
                        "identifier": "group.com.example.shared",
                        "name": "Shared Container",
                    ]
                ]
            ])
        let client = AppleDeveloperPortalClient(client: transport)
        let groups = try await client.appGroups(
            session: try Self.session(), anisette: Self.anisette(),
            teamIdentifier: "TEAM123456")
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].applicationGroup, "group-resource-1")
        XCTAssertEqual(groups[0].identifier, "group.com.example.shared")
        XCTAssertTrue(transport.requests[0].url?.absoluteString.contains("listApplicationGroups.action") == true)
    }

    func testAppGroupCreationReusesExistingIdentifierWithoutDuplicateWrite() async throws {
        let transport = PortalStubTransport(
            resultCode: 0, message: nil,
            payload: [
                "applicationGroupList": [
                    [
                        "applicationGroup": "group-resource-2",
                        "identifier": "group.com.example.shared",
                        "name": "Existing",
                    ]
                ]
            ])
        let client = AppleDeveloperPortalClient(client: transport)
        let group = try await client.createAppGroup(
            identifier: "GROUP.COM.EXAMPLE.SHARED", name: "New Name",
            session: try Self.session(), anisette: Self.anisette(),
            teamIdentifier: "TEAM123456")
        XCTAssertEqual(group.applicationGroup, "group-resource-2")
        XCTAssertEqual(transport.requests.count, 1)
    }

    func testAppGroupCreationPostsTheAppleApplicationGroupContract() async throws {
        let transport = PortalSequenceStubTransport(responses: [
            ["applicationGroupList": []],
            [
                "applicationGroup": [
                    "applicationGroup": "group-resource-3",
                    "identifier": "group.com.example.shared",
                    "name": "Shared",
                ]
            ],
        ])
        let client = AppleDeveloperPortalClient(client: transport)
        let group = try await client.createAppGroup(
            identifier: "group.com.example.shared", name: "Shared",
            session: try Self.session(), anisette: Self.anisette(),
            teamIdentifier: "TEAM123456")
        XCTAssertEqual(group.applicationGroup, "group-resource-3")
        XCTAssertEqual(
            transport.requests.map { $0.url?.path ?? "" },
            [
                "/services/QH65B2/ios/listApplicationGroups.action",
                "/services/QH65B2/ios/addApplicationGroup.action",
            ])
        let body = try XCTUnwrap(transport.requests.last?.httpBody)
        let request = try XCTUnwrap(
            PropertyListSerialization.propertyList(
                from: body, options: [], format: nil) as? [String: Any])
        XCTAssertEqual(request["identifier"] as? String, "group.com.example.shared")
        XCTAssertEqual(request["teamId"] as? String, "TEAM123456")
    }

    func testAppGroupRenameAndDeleteRequireCurrentInventoryEvidence() async throws {
        let group = AppleDeveloperPortalClient.AppGroup(
            applicationGroup: "group-resource-4",
            identifier: "group.com.example.shared",
            name: "Shared")
        let inventory: [String: Any] = [
            "applicationGroupList": [
                [
                    "applicationGroup": "group-resource-4",
                    "identifier": "group.com.example.shared",
                    "name": "Shared",
                ]
            ]
        ]
        let renameTransport = PortalSequenceStubTransport(responses: [inventory, [:]])
        let renameClient = AppleDeveloperPortalClient(client: renameTransport)
        try await renameClient.renameAppGroup(
            group, name: "Shared Updated",
            session: try Self.session(), anisette: Self.anisette(),
            teamIdentifier: "TEAM123456")
        XCTAssertEqual(renameTransport.requests.count, 2)
        XCTAssertTrue(renameTransport.requests.last?.url?.path.contains("updateApplicationGroup.action") == true)

        let deleteTransport = PortalSequenceStubTransport(responses: [inventory, [:]])
        let deleteClient = AppleDeveloperPortalClient(client: deleteTransport)
        try await deleteClient.deleteAppGroup(
            group, session: try Self.session(), anisette: Self.anisette(),
            teamIdentifier: "TEAM123456")
        XCTAssertEqual(deleteTransport.requests.count, 2)
        XCTAssertTrue(deleteTransport.requests.last?.url?.path.contains("deleteApplicationGroup.action") == true)
    }

    func testAppGroupAssignmentUsesOnlyGroupsRegisteredToTheSelectedTeam() async throws {
        let transport = PortalSequenceStubTransport(responses: [
            [
                "appIds": [
                    [
                        "appIdId": "app-resource-1",
                        "identifier": "com.example.app",
                        "name": "Example",
                    ]
                ]
            ],
            [
                "applicationGroupList": [
                    [
                        "applicationGroup": "group-resource-1",
                        "identifier": "group.com.example.shared",
                        "name": "Shared",
                    ]
                ]
            ],
            [:],
        ])
        let client = AppleDeveloperPortalClient(client: transport)
        let appID = AppleDeveloperPortalClient.AppID(
            appIDID: "app-resource-1", identifier: "com.example.app", name: "Example")
        let group = AppleDeveloperPortalClient.AppGroup(
            applicationGroup: "group-resource-1",
            identifier: "group.com.example.shared", name: "Shared")
        try await client.assignAppGroups(
            [group], to: appID,
            session: try Self.session(), anisette: Self.anisette(),
            teamIdentifier: "TEAM123456")
        XCTAssertEqual(transport.requests.count, 3)
        XCTAssertTrue(transport.requests.last?.url?.path.contains("assignApplicationGroupToAppId.action") == true)
        let body = try XCTUnwrap(transport.requests.last?.httpBody)
        let request = try XCTUnwrap(
            PropertyListSerialization.propertyList(
                from: body, options: [], format: nil) as? [String: Any])
        XCTAssertEqual(request["appIdId"] as? String, "app-resource-1")
        XCTAssertEqual(request["applicationGroups"] as? [String], ["group-resource-1"])
    }

    func testAppGroupAssignmentRejectsForeignGroupBeforeWrite() async throws {
        let transport = PortalSequenceStubTransport(responses: [
            [
                "appIds": [
                    [
                        "appIdId": "app-resource-1",
                        "identifier": "com.example.app",
                        "name": "Example",
                    ]
                ]
            ],
            ["applicationGroupList": []],
        ])
        let client = AppleDeveloperPortalClient(client: transport)
        let appID = AppleDeveloperPortalClient.AppID(
            appIDID: "app-resource-1", identifier: "com.example.app", name: "Example")
        let foreign = AppleDeveloperPortalClient.AppGroup(
            applicationGroup: "foreign-group",
            identifier: "group.com.other.shared", name: "Foreign")
        do {
            try await client.assignAppGroups(
                [foreign], to: appID,
                session: try Self.session(), anisette: Self.anisette(),
                teamIdentifier: "TEAM123456")
            XCTFail("A group not present in the selected team's inventory must be rejected")
        } catch let failure as AppleDeveloperPortalClient.Failure {
            guard case .invalidInput = failure else {
                return XCTFail("Expected invalid input, got \(failure)")
            }
        }
        XCTAssertEqual(transport.requests.count, 2)
    }

    func testAppGroupIdentifierValidationFailsBeforeNetwork() async throws {
        let transport = PortalStubTransport(resultCode: 0, message: nil)
        let client = AppleDeveloperPortalClient(client: transport)
        do {
            _ = try await client.createAppGroup(
                identifier: "com.example.shared", name: "Shared",
                session: try Self.session(), anisette: Self.anisette(),
                teamIdentifier: "TEAM123456")
            XCTFail("App Group identifiers must use the group. namespace")
        } catch let failure as AppleDeveloperPortalClient.Failure {
            guard case .invalidInput = failure else {
                return XCTFail("Expected invalid input, got \(failure)")
            }
        }
        XCTAssertTrue(transport.requests.isEmpty)
    }

    func testAccountLevelTeamListUsesUnscopedPortalActionAndClassifiesMembership() async throws {
        let transport = PortalStubTransport(
            resultCode: 0,
            message: nil,
            payload: [
                "teams": [
                    [
                        "teamId": "FREE123456",
                        "name": "Personal Team",
                        "type": "Individual",
                        "memberships": [["name": "Free"]],
                    ],
                    [
                        "teamId": "PAID123456",
                        "name": "Studio",
                        "type": "Company/Organization",
                    ],
                    [
                        "teamId": "UNKNOWN123",
                        "name": "Unclassified Team",
                        "type": "Other",
                    ],
                    [
                        "teamId": "FREEEMPTY1",
                        "name": "Personal Team without membership array",
                        "type": "Individual",
                    ],
                ]
            ])
        let client = AppleDeveloperPortalClient(client: transport)
        let teams = try await client.teams(
            session: try Self.session(),
            anisette: Self.anisette())

        XCTAssertEqual(
            teams.map(\.teamIdentifier),
            [
                "FREE123456", "PAID123456", "UNKNOWN123", "FREEEMPTY1",
            ])
        XCTAssertEqual(teams[0].membership, .free)
        XCTAssertEqual(teams[1].membership, .paid)
        XCTAssertEqual(teams[2].membership, .unknown)
        XCTAssertEqual(teams[3].membership, .free)
        let url = try XCTUnwrap(transport.requests.first?.url?.absoluteString)
        XCTAssertTrue(url.contains("/services/QH65B2/listTeams.action"))
        XCTAssertFalse(url.contains("/services/QH65B2/ios/listTeams.action"))
    }

    func testPortalAnswerOfZeroReturnsThePayload() async throws {
        let transport = PortalStubTransport(
            resultCode: 0,
            message: nil,
            payload: ["appIds": [["identifier": "com.example.app", "appIdId": "app-1", "name": "Example"]]])
        let client = AppleDeveloperPortalClient(client: transport)
        let appIDs = try await client.appIDs(
            session: try Self.session(), anisette: Self.anisette(), teamIdentifier: "TEAM123456")
        XCTAssertEqual(appIDs.map(\.identifier), ["com.example.app"])
        XCTAssertEqual(appIDs.first?.appIDID, "app-1")
    }

    func testRequestCarriesThePortalIdentityHeaders() async throws {
        let transport = PortalStubTransport(resultCode: 0, message: nil, payload: ["devices": []])
        let client = AppleDeveloperPortalClient(client: transport)
        _ = try await client.devices(
            session: try Self.session(), anisette: Self.anisette(), teamIdentifier: "TEAM123456")
        let request = try XCTUnwrap(transport.requests.first)
        let url = try XCTUnwrap(request.url?.absoluteString)
        XCTAssertTrue(url.hasPrefix("https://developerservices2.apple.com/services/QH65B2/ios/listDevices.action"))
        XCTAssertTrue(url.contains("clientId=XABBG36SBA"))
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Apple-GS-Token"), "apple-xcode-token")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Apple-I-Identity-Id"), "portal-adsid-9")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Apple-App-Info"), "com.apple.gs.xcode.auth")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "text/x-xml-plist")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-MMe-Client-Info"), "<MacBookPro18,3>")
    }

    func testBodyCarriesTheProtocolFields() async throws {
        let transport = PortalStubTransport(resultCode: 0, message: nil, payload: ["devices": []])
        let client = AppleDeveloperPortalClient(client: transport)
        _ = try await client.devices(
            session: try Self.session(), anisette: Self.anisette(), teamIdentifier: "TEAM123456")
        let body = try XCTUnwrap(transport.requests.first?.httpBody)
        let plist = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: body, options: [], format: nil) as? [String: Any])
        XCTAssertEqual(plist["protocolVersion"] as? String, "QH65B2")
        XCTAssertEqual(plist["clientId"] as? String, "XABBG36SBA")
        XCTAssertNotNil(plist["requestId"] as? String)
        XCTAssertEqual(plist["teamId"] as? String, "TEAM123456")
    }

    func testAppIDRegistrationDoesNotUseLocalLedgerAsAnAuthoritativeQuotaBlock() async throws {
        let team = "PAID123456"
        for index in 0..<AppleIDAppIDUsageLedger.weeklyLimit {
            AppleIDAppIDUsageLedger.recordCreated(
                bundleIdentifier: "com.example.previous\(index)",
                teamIdentifier: team)
        }
        XCTAssertFalse(AppleIDAppIDUsageLedger.status(teamIdentifier: team).canCreateAppID)

        let transport = PortalStubTransport(
            resultCode: 0,
            message: nil,
            payload: ["appIds": []])
        let client = AppleDeveloperPortalClient(client: transport)
        let created = try await client.registerAppID(
            identifier: "com.example.new",
            name: "Example",
            session: try Self.session(),
            anisette: Self.anisette(),
            teamIdentifier: team)
        XCTAssertEqual(created.identifier, "com.example.new")
        XCTAssertEqual(transport.requests.count, 2)
    }

    func testAppIDDeletionUsesTeamAndPortalAppIDIdentifiers() async throws {
        let transport = PortalStubTransport(resultCode: 0, message: nil, payload: [:])
        let client = AppleDeveloperPortalClient(client: transport)
        let appID = AppleDeveloperPortalClient.AppID(
            appIDID: "portal-app-id-42",
            identifier: "com.example.legacy",
            name: "Legacy App")

        let deleted = try await client.deleteAppID(
            appID: appID,
            session: try Self.session(),
            anisette: Self.anisette(),
            teamIdentifier: "TEAM123456")
        XCTAssertTrue(deleted)
        XCTAssertEqual(transport.requests.count, 1)
        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertTrue(request.url?.absoluteString.contains("/services/QH65B2/ios/deleteAppId.action") == true)
        let body = try XCTUnwrap(request.httpBody)
        let payload = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: body, options: [], format: nil) as? [String: Any])
        XCTAssertEqual(payload["teamId"] as? String, "TEAM123456")
        XCTAssertEqual(payload["appIdId"] as? String, "portal-app-id-42")
    }

    func testMalformedAppIDInventoryDoesNotMasqueradeAsAnEmptyTeam() async throws {
        let transport = PortalStubTransport(
            resultCode: 0,
            message: nil,
            payload: ["unexpected": true])
        let client = AppleDeveloperPortalClient(client: transport)
        do {
            _ = try await client.appIDs(
                session: try Self.session(),
                anisette: Self.anisette(),
                teamIdentifier: "TEAM123456")
            XCTFail("A malformed response must not be treated as an empty App ID inventory")
        } catch let failure as AppleDeveloperPortalClient.Failure {
            XCTAssertEqual(failure, .malformed("the App ID inventory contained no appIds array"))
        }
    }

    func testMalformedAppIDInventoryRowFailsClosed() async throws {
        let transport = PortalStubTransport(
            resultCode: 0,
            message: nil,
            payload: ["appIds": [["name": "Missing identifier"]]])
        let client = AppleDeveloperPortalClient(client: transport)
        do {
            _ = try await client.appIDs(
                session: try Self.session(),
                anisette: Self.anisette(),
                teamIdentifier: "TEAM123456")
            XCTFail("An incomplete App ID row must not be silently omitted")
        } catch let failure as AppleDeveloperPortalClient.Failure {
            XCTAssertEqual(
                failure,
                .malformed("an App ID inventory entry contained no valid bundle identifier"))
        }
    }

    func testMalformedDeviceInventoryRowFailsClosed() async throws {
        let transport = PortalStubTransport(
            resultCode: 0,
            message: nil,
            payload: ["devices": [["deviceName": "Missing UDID"]]])
        let client = AppleDeveloperPortalClient(client: transport)
        do {
            _ = try await client.devices(
                session: try Self.session(),
                anisette: Self.anisette(),
                teamIdentifier: "TEAM123456")
            XCTFail("An incomplete device row must not be silently omitted")
        } catch let failure as AppleDeveloperPortalClient.Failure {
            XCTAssertEqual(
                failure,
                .malformed("a registered device entry contained no usable device number"))
        }
    }

    func testAppIDRegistrationReusesCaseInsensitiveExistingIdentifier() async throws {
        let transport = PortalStubTransport(
            resultCode: 0,
            message: nil,
            payload: [
                "appIds": [
                    [
                        "identifier": "COM.EXAMPLE.APP",
                        "appIdId": "existing-app-id",
                        "name": "Example",
                    ]
                ]
            ])
        let client = AppleDeveloperPortalClient(client: transport)
        let appID = try await client.registerAppID(
            identifier: "com.example.app",
            name: "Example",
            session: try Self.session(),
            anisette: Self.anisette(),
            teamIdentifier: "TEAM123456")
        XCTAssertEqual(appID.appIDID, "existing-app-id")
        XCTAssertEqual(transport.requests.count, 1)
    }

    func testCertificateIssuanceSubmitsPEMAndPollsInventoryWithoutResubmitting() async throws {
        let transport = PortalStubTransport(
            resultCode: 0,
            message: nil,
            payload: ["certRequest": ["certRequestId": "request-123"]])
        let client = AppleDeveloperPortalClient(client: transport)
        let request = CertificateIssuer.PendingRequest(
            csrDER: Data([0x30, 0x00]),
            commonName: "Apple Development",
            teamIdentifier: "TEAM123456",
            keychainApplicationTag: Data("pending-rsa-key".utf8))

        do {
            _ = try await client.issueDevelopmentCertificate(
                request: request,
                session: try Self.session(),
                anisette: Self.anisette(),
                teamIdentifier: "TEAM123456")
            XCTFail("An inventory without certificate content must not issue an identity")
        } catch let failure as AppleDeveloperPortalClient.Failure {
            guard case .malformed = failure else {
                return XCTFail("Unexpected portal failure: \(failure)")
            }
        }

        XCTAssertEqual(transport.requests.count, 2)
        let submit = try XCTUnwrap(transport.requests.first)
        XCTAssertTrue(submit.url?.absoluteString.contains("submitDevelopmentCSR.action") == true)
        let body = try XCTUnwrap(submit.httpBody)
        let payload = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: body, options: [], format: nil) as? [String: Any])
        XCTAssertTrue(
            (payload["csrContent"] as? String)?.hasPrefix(
                "-----BEGIN CERTIFICATE REQUEST-----") == true)
        XCTAssertEqual(payload["machineName"] as? String, "KagiStore")
        XCTAssertNotNil(payload["machineId"] as? String)
        XCTAssertEqual(payload["teamId"] as? String, "TEAM123456")
        XCTAssertTrue(
            transport.requests[1].url?.absoluteString.contains(
                "listAllDevelopmentCerts.action") == true)
    }

    func testResolvingPendingCertificateOnlyReadsInventory() async throws {
        let transport = PortalStubTransport(
            resultCode: 0,
            message: nil,
            payload: ["unexpected": true])
        let client = AppleDeveloperPortalClient(client: transport)
        let request = CertificateIssuer.PendingRequest(
            csrDER: Data([0x30, 0x00]),
            commonName: "Apple Development",
            teamIdentifier: "TEAM123456",
            keychainApplicationTag: Data("pending-rsa-key".utf8),
            portalRequestID: "request-123",
            submissionAttempted: true)

        do {
            _ = try await client.resolveDevelopmentCertificate(
                request: request,
                requestID: request.portalRequestID,
                session: try Self.session(),
                anisette: Self.anisette(),
                teamIdentifier: "TEAM123456")
            XCTFail("Malformed inventory must not produce a certificate")
        } catch let failure as AppleDeveloperPortalClient.Failure {
            guard case .malformed = failure else {
                return XCTFail("Unexpected portal failure: \(failure)")
            }
        }

        XCTAssertEqual(transport.requests.count, 1)
        let url = try XCTUnwrap(transport.requests.first?.url?.absoluteString)
        XCTAssertTrue(url.contains("listAllDevelopmentCerts.action"))
        XCTAssertFalse(url.contains("submitDevelopmentCSR.action"))
    }

    func testDevelopmentCertificateInventoryParsesPublicMetadata() async throws {
        let expiry = Date(timeIntervalSince1970: 1_900_000_000)
        let transport = PortalStubTransport(
            resultCode: 0,
            message: nil,
            payload: [
                "certificates": [
                    [
                        "certificateId": "certificate-42",
                        "serialNumber": "00A1B2",
                        "name": "KagiStore Development",
                        "status": "Active",
                        "certificatePlatform": "iOS",
                        "expirationDate": expiry,
                    ]
                ]
            ])
        let client = AppleDeveloperPortalClient(client: transport)
        let certificates = try await client.developmentCertificates(
            session: try Self.session(),
            anisette: Self.anisette(),
            teamIdentifier: "TEAM123456")
        XCTAssertEqual(certificates.count, 1)
        XCTAssertEqual(certificates[0].certificateID, "certificate-42")
        XCTAssertEqual(certificates[0].serialNumber, "00A1B2")
        XCTAssertEqual(certificates[0].name, "KagiStore Development")
        XCTAssertEqual(certificates[0].status, "Active")
        XCTAssertEqual(certificates[0].platform, "iOS")
        XCTAssertEqual(certificates[0].expirationDate, expiry)
        XCTAssertTrue(
            transport.requests.first?.url?.absoluteString.contains(
                "listAllDevelopmentCerts.action") == true)
    }

    func testDevelopmentCertificateInventoryRejectsRowsWithoutStableIdentity() async throws {
        let transport = PortalStubTransport(
            resultCode: 0,
            message: nil,
            payload: ["certificates": [["name": "Unidentified certificate"]]])
        let client = AppleDeveloperPortalClient(client: transport)
        do {
            _ = try await client.developmentCertificates(
                session: try Self.session(),
                anisette: Self.anisette(),
                teamIdentifier: "TEAM123456")
            XCTFail("A certificate without an ID or serial must not be actionable")
        } catch let failure as AppleDeveloperPortalClient.Failure {
            XCTAssertEqual(
                failure,
                .malformed("a development certificate entry contained no certificate ID or serial number"))
        }
    }

    func testCertificateRevocationPrefersSerialNumber() async throws {
        let transport = PortalStubTransport(resultCode: 0, message: nil, payload: [:])
        let client = AppleDeveloperPortalClient(client: transport)
        let revoked = try await client.revokeCertificate(
            certificateID: "certificate-42",
            serialNumber: "00A1B2",
            session: try Self.session(),
            anisette: Self.anisette(),
            teamIdentifier: "TEAM123456")
        XCTAssertTrue(revoked)
        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertTrue(request.url?.absoluteString.contains("revokeDevelopmentCert.action") == true)
        let body = try XCTUnwrap(request.httpBody)
        let payload = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: body, options: [], format: nil) as? [String: Any])
        XCTAssertEqual(payload["teamId"] as? String, "TEAM123456")
        XCTAssertEqual(payload["serialNumber"] as? String, "00A1B2")
        XCTAssertNil(payload["certificateId"])
    }

    func testDevelopmentProfileAcceptsPropertyListDataPayload() async throws {
        let expected = Data([0x30, 0x00])
        let transport = PortalStubTransport(
            resultCode: 0,
            message: nil,
            payload: [
                "appIds": [
                    [
                        "identifier": "com.example.app",
                        "appIdId": "app-1",
                        "name": "Example",
                    ]
                ],
                "provisioningProfile": ["encodedProfile": expected],
            ])
        let client = AppleDeveloperPortalClient(client: transport)
        let profile = try await client.developmentProfile(
            bundleIdentifier: "com.example.app",
            appName: "Example",
            session: try Self.session(),
            anisette: Self.anisette(),
            teamIdentifier: "TEAM123456")
        XCTAssertEqual(profile, expected)
        XCTAssertEqual(transport.requests.count, 2)
        XCTAssertTrue(
            transport.requests.last?.url?.absoluteString.contains(
                "downloadTeamProvisioningProfile.action") == true)
    }

    func testDevelopmentProfileAcceptsBase64StringPayload() async throws {
        let expected = Data([0x30, 0x00])
        let transport = PortalStubTransport(
            resultCode: 0,
            message: nil,
            payload: [
                "appIds": [
                    [
                        "identifier": "com.example.app",
                        "appIdId": "app-1",
                        "name": "Example",
                    ]
                ],
                "provisioningProfile": ["encodedProfile": expected.base64EncodedString()],
            ])
        let client = AppleDeveloperPortalClient(client: transport)
        let profile = try await client.developmentProfile(
            bundleIdentifier: "com.example.app",
            appName: "Example",
            session: try Self.session(),
            anisette: Self.anisette(),
            teamIdentifier: "TEAM123456")
        XCTAssertEqual(profile, expected)
        XCTAssertEqual(transport.requests.count, 2)
    }

    func testDevelopmentProfileRejectsMalformedBase64Payload() async throws {
        let transport = PortalStubTransport(
            resultCode: 0,
            message: nil,
            payload: [
                "appIds": [
                    [
                        "identifier": "com.example.app",
                        "appIdId": "app-1",
                        "name": "Example",
                    ]
                ],
                "provisioningProfile": ["encodedProfile": "AQID%%%BA=="],
            ])
        let client = AppleDeveloperPortalClient(client: transport)
        do {
            _ = try await client.developmentProfile(
                bundleIdentifier: "com.example.app",
                appName: "Example",
                session: try Self.session(),
                anisette: Self.anisette(),
                teamIdentifier: "TEAM123456")
            XCTFail("Malformed profile payloads must fail closed")
        } catch let failure as AppleDeveloperPortalClient.Failure {
            XCTAssertEqual(failure, .malformed("the answer carried no valid provisioning profile data"))
        }
    }

    func testNativeProfileProvisioningRejectsUnsupportedWildcardWithoutTransport() async throws {
        let transport = PortalStubTransport(resultCode: 0, message: nil, payload: ["appIds": []])
        let portal = AppleDeveloperPortalClient(client: transport)
        do {
            _ = try await ProfileProvisioner.request(
                .init(bundleIdentifier: "com.example.app", displayName: "Example", wildcard: true),
                session: try Self.session(),
                anisette: Self.anisette(),
                teamIdentifier: "TEAM123456",
                portal: portal)
            XCTFail("Wildcard profile requests are not implemented by this route")
        } catch let failure as ProfileProvisioner.ProvisionError {
            XCTAssertEqual(failure, .badResponse)
        }
        XCTAssertTrue(transport.requests.isEmpty)
    }

    func testNativeProfileProvisioningRejectsExplicitDeviceScopeWithoutTransport() async throws {
        let transport = PortalStubTransport(resultCode: 0, message: nil, payload: ["appIds": []])
        let portal = AppleDeveloperPortalClient(client: transport)
        do {
            _ = try await ProfileProvisioner.request(
                .init(
                    bundleIdentifier: "com.example.app",
                    displayName: "Example",
                    deviceUDIDs: ["00112233445566778899AABBCCDDEEFF"]),
                session: try Self.session(),
                anisette: Self.anisette(),
                teamIdentifier: "TEAM123456",
                portal: portal)
            XCTFail("Explicit device-scoped requests must not be silently widened")
        } catch let failure as ProfileProvisioner.ProvisionError {
            XCTAssertEqual(failure, .badResponse)
        }
        XCTAssertTrue(transport.requests.isEmpty)
    }

    // MARK: - Fixtures

    private static func session(expiresAt: Date? = nil) throws -> AppleIDNativeSession {
        // GrandSlam and the portal share one DSID; the session initializer
        // rejects anything else, so the fixture is the real shape.
        let identifier = try AppleIDAccountIdentifier(adsid: "portal-adsid-9")
        return try AppleIDNativeSession(
            email: "expired@example.test",
            grandSlamCredentials: try AppleIDGrandSlamCredentials(
                accountIdentifier: identifier,
                idmsToken: "apple-idms-token",
                sessionKey: Data(repeating: 0x11, count: 32),
                sessionCookie: Data("session-cookie".utf8)),
            portalCredentials: try AppleDeveloperPortalCredentials(
                accountIdentifier: identifier,
                developerToken: "apple-xcode-token", expiresAt: expiresAt),
            serviceURL: URL(string: "https://gsa.apple.com/grandslam/GsService2")!,
            sessionHeaders: ["scnt": "csrf"])
    }

    private static func anisette() -> AnisetteHeaderBundle {
        AnisetteHeaderBundle(
            clientInfo: "<MacBookPro18,3>",
            userAgent: "Xcode/27.0",
            headers: ["X-Apple-I-MD": "machine-identity", "X-Apple-I-MD-M": "machine-id"])
    }
    func testTeamVerificationReadsBothInventoriesBeforeAcceptingSelection() async throws {
        let transport = PortalStubTransport(
            resultCode: 0,
            message: nil,
            payload: [
                "appIds": [["identifier": "com.example.app", "appIdId": "app-1", "name": "Example"]],
                "devices": [["deviceNumber": "00112233445566778899AABBCCDDEEFF", "deviceName": "Test iPhone"]],
            ])
        let client = AppleDeveloperPortalClient(client: transport)
        let inventory = try await client.readTeamInventory(
            teamIdentifier: "team123456",
            session: try Self.session(),
            anisette: Self.anisette())

        XCTAssertEqual(inventory.teamIdentifier, "TEAM123456")
        XCTAssertEqual(inventory.appIDs.map(\.identifier), ["com.example.app"])
        XCTAssertEqual(inventory.devices.map(\.name), ["Test iPhone"])
        XCTAssertEqual(transport.requests.count, 2)
        for request in transport.requests {
            let body = try XCTUnwrap(request.httpBody)
            let payload = try XCTUnwrap(
                PropertyListSerialization.propertyList(from: body, options: [], format: nil) as? [String: Any])
            XCTAssertEqual(payload["teamId"] as? String, "TEAM123456")
        }
    }

    func testDeviceRegistrationReadsInventoryBeforeAddingAndUsesNormalizedUDID() async throws {
        let transport = PortalStubTransport(
            resultCode: 0,
            message: nil,
            payload: ["devices": []])
        let client = AppleDeveloperPortalClient(client: transport)
        let registered = try await client.registerDevice(
            udid: "00112233-4455-6677-8899-AABBCCDDEEFF",
            name: "My iPhone",
            session: try Self.session(),
            anisette: Self.anisette(),
            teamIdentifier: "TEAM123456")
        XCTAssertTrue(registered)
        XCTAssertEqual(transport.requests.count, 2)
        let addRequest = try XCTUnwrap(transport.requests.last)
        XCTAssertTrue(try XCTUnwrap(addRequest.url?.absoluteString).contains("/services/QH65B2/ios/addDevice.action"))
        let body = try XCTUnwrap(addRequest.httpBody)
        let payload = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: body, options: [], format: nil) as? [String: Any])
        XCTAssertEqual(payload["deviceNumber"] as? String, "00112233445566778899AABBCCDDEEFF")
        XCTAssertEqual(payload["name"] as? String, "My iPhone")
        XCTAssertEqual(payload["teamId"] as? String, "TEAM123456")
    }

    func testDeviceRegistrationIsIdempotentForAnExistingUDID() async throws {
        let transport = PortalStubTransport(
            resultCode: 0,
            message: nil,
            payload: [
                "devices": [
                    [
                        "deviceNumber": "00112233445566778899AABBCCDDEEFF",
                        "deviceName": "Already registered",
                    ]
                ]
            ])
        let client = AppleDeveloperPortalClient(client: transport)
        let registered = try await client.registerDevice(
            udid: "00112233-4455-6677-8899-AABBCCDDEEFF",
            name: "My iPhone",
            session: try Self.session(),
            anisette: Self.anisette(),
            teamIdentifier: "TEAM123456")
        XCTAssertFalse(registered)
        XCTAssertEqual(transport.requests.count, 1)
    }

    func testEmptyPortalInventoriesRemainSelectedButAreNotReportedAsVerified() async throws {
        let transport = PortalStubTransport(resultCode: 0, message: nil, payload: ["appIds": [], "devices": []])
        let client = AppleDeveloperPortalClient(client: transport)
        let inventory = try await client.readTeamInventory(
            teamIdentifier: "TEAM123456",
            session: try Self.session(),
            anisette: Self.anisette())
        XCTAssertFalse(inventory.hasInventoryEvidence)
        XCTAssertTrue(inventory.appIDs.isEmpty)
        XCTAssertTrue(inventory.devices.isEmpty)
        XCTAssertEqual(transport.requests.count, 2)
    }

    func testMalformedTeamIdentifierIsRejectedBeforePortalTransport() async throws {
        let transport = PortalStubTransport(resultCode: 0, message: nil)
        let client = AppleDeveloperPortalClient(client: transport)
        do {
            _ = try await client.readTeamInventory(
                teamIdentifier: "TEAM/INJECT",
                session: try Self.session(),
                anisette: Self.anisette())
            XCTFail("Malformed team IDs must be rejected before a request is made")
        } catch let error as AppleIDServiceError {
            guard case .invalidInput = error else { return XCTFail("Unexpected error: \(error)") }
        }
        XCTAssertTrue(transport.requests.isEmpty)
    }

}

/// Answers every portal request with one fixed property list.
private final class PortalSequenceStubTransport: HTTPClient, @unchecked Sendable {
    private let lock = NSLock()
    private var queuedBodies: [Data]
    private var recordedRequests: [URLRequest] = []

    init(responses: [[String: Any]]) {
        queuedBodies = responses.map { payload in
            var body = payload
            body["resultCode"] = 0
            return
                (try? PropertyListSerialization.data(
                    fromPropertyList: body, format: .xml, options: 0)) ?? Data()
        }
    }

    var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return recordedRequests
    }

    private func answer(for request: URLRequest) -> (Data, HTTPURLResponse) {
        lock.lock()
        recordedRequests.append(request)
        let body = queuedBodies.isEmpty ? Data() : queuedBodies.removeFirst()
        lock.unlock()
        let response = HTTPURLResponse(
            url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
        return (body, response)
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        answer(for: request)
    }

    func data(for request: URLRequest, maximumSize: Int64) async throws -> (Data, HTTPURLResponse) {
        answer(for: request)
    }

    func metadata(for request: URLRequest) async throws -> HTTPURLResponse {
        answer(for: request).1
    }

    func bytes(
        for request: URLRequest, limit: Int64?,
        onChunk: @escaping @Sendable (Data, Int64, Int64?) -> Void
    ) async throws -> HTTPURLResponse {
        let (data, response) = answer(for: request)
        if !data.isEmpty { onChunk(data, Int64(data.count), Int64(data.count)) }
        return response
    }
}

private final class PortalStubTransport: HTTPClient, @unchecked Sendable {
    private let lock = NSLock()
    private let body: Data
    private var recordedRequests: [URLRequest] = []

    init(resultCode: Int, message: String?, payload: [String: Any] = [:]) {
        var plist = payload
        plist["resultCode"] = resultCode
        if let message { plist["userString"] = message }
        self.body =
            (try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0))
            ?? Data()
    }

    var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return recordedRequests
    }

    private func answer(for request: URLRequest) -> (Data, HTTPURLResponse) {
        lock.lock()
        recordedRequests.append(request)
        lock.unlock()
        let response = HTTPURLResponse(
            url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
        return (body, response)
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        answer(for: request)
    }

    func data(for request: URLRequest, maximumSize: Int64) async throws -> (Data, HTTPURLResponse) {
        answer(for: request)
    }

    func metadata(for request: URLRequest) async throws -> HTTPURLResponse {
        answer(for: request).1
    }

    func bytes(
        for request: URLRequest, limit: Int64?,
        onChunk: @escaping @Sendable (Data, Int64, Int64?) -> Void
    ) async throws -> HTTPURLResponse {
        let (data, response) = answer(for: request)
        onChunk(data, Int64(data.count), Int64(data.count))
        return response
    }
}
