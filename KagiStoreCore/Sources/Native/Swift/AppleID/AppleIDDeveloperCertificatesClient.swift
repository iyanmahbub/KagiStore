// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import Storage

private struct AppleIDCertificatePollingContext {
    let teamID: String
    let clientLabel: String
    let adsid: String
    let xcodeToken: String
    let anisette: AnisetteHeaderBundle
}

extension AppleIDSigningService {
    // Apple portal fields are required together for CSR issuance and replacement.
    func submitDevelopmentCSR(
        teamID: String,
        csrPEM: String,
        adsid: String,
        xcodeToken: String,
        anisette: AnisetteHeaderBundle,
        automaticallyReplace: Bool = true,
        locallyHeldCertificateSerialNumbers: Set<String> = [],
        progressHandler: AppleIDSignInProgressHandler? = nil
    ) async throws -> Data {
        let operations = AppleIDDeveloperCertificateRecovery.Operations(
            listCertificates: {
                try await self.listDevelopmentCertificates(
                    teamID: teamID,
                    adsid: adsid,
                    xcodeToken: xcodeToken,
                    anisette: anisette
                )
            },
            revokeCertificate: { serialNumber in
                try await self.revokeDevelopmentCertificate(
                    serialNumber: serialNumber,
                    teamID: teamID,
                    adsid: adsid,
                    xcodeToken: xcodeToken,
                    anisette: anisette
                )
            },
            submitCSR: {
                try await self.submitDevelopmentCSRRequest(
                    teamID: teamID,
                    csrPEM: csrPEM,
                    adsid: adsid,
                    xcodeToken: xcodeToken,
                    anisette: anisette
                )
            },
            willReplaceCertificate: progressHandler
        )
        return try await AppleIDDeveloperCertificateRecovery.obtainCertificate(
            locallyHeldSerialNumbers: locallyHeldCertificateSerialNumbers,
            automaticallyReplace: automaticallyReplace,
            operations: operations
        )
    }

    private func listDevelopmentCertificates(
        teamID: String,
        adsid: String,
        xcodeToken: String,
        anisette: AnisetteHeaderBundle
    ) async throws -> [AppleIDPortalDevelopmentCertificate] {
        let records = try await listDevelopmentCertificateRecords(
            teamID: teamID,
            adsid: adsid,
            xcodeToken: xcodeToken,
            anisette: anisette
        )
        return records.compactMap { record in
            guard let serial = record["serialNumber"] as? String, !serial.isEmpty else { return nil }
            return AppleIDPortalDevelopmentCertificate(serialNumber: serial)
        }
    }

    private func listDevelopmentCertificateRecords(
        teamID: String,
        adsid: String,
        xcodeToken: String,
        anisette: AnisetteHeaderBundle
    ) async throws -> [[String: Any]] {
        let response = try await developerPortalAction(
            endpointPath: "/services/QH65B2/ios/listAllDevelopmentCerts.action",
            body: ["teamId": teamID],
            adsid: adsid,
            xcodeToken: xcodeToken,
            anisette: anisette
        )
        return response["certificates"] as? [[String: Any]] ?? []
    }

    private func revokeDevelopmentCertificate(
        serialNumber: String,
        teamID: String,
        adsid: String,
        xcodeToken: String,
        anisette: AnisetteHeaderBundle
    ) async throws {
        _ = try await developerPortalAction(
            endpointPath: "/services/QH65B2/ios/revokeDevelopmentCert.action",
            body: ["serialNumber": serialNumber, "teamId": teamID],
            adsid: adsid,
            xcodeToken: xcodeToken,
            anisette: anisette
        )
    }

    private func submitDevelopmentCSRRequest(
        teamID: String,
        csrPEM: String,
        adsid: String,
        xcodeToken: String,
        anisette: AnisetteHeaderBundle
    ) async throws -> Data {
        let clientLabel = (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? "iOS Signer"
        let response = try await developerPortalAction(
            endpointPath: "/services/QH65B2/ios/submitDevelopmentCSR.action",
            body: [
                "teamId": teamID,
                "csrContent": csrPEM,
                "machineId": UUID().uuidString.uppercased(),
                "machineName": clientLabel
            ],
            adsid: adsid,
            xcodeToken: xcodeToken,
            anisette: anisette
        )
        if let content = certificateContent(in: response) { return content }
        return try await pollForSubmittedCertificate(
            response: response,
            context: AppleIDCertificatePollingContext(
                teamID: teamID,
                clientLabel: clientLabel,
                adsid: adsid,
                xcodeToken: xcodeToken,
                anisette: anisette
            )
        )
    }

    private func pollForSubmittedCertificate(
        response: [String: Any],
        context: AppleIDCertificatePollingContext
    ) async throws -> Data {
        let request = response["certRequest"] as? [String: Any] ?? [:]
        let requestID = (request["certRequestId"] as? String) ?? (request["certificateId"] as? String)
        for _ in 0..<4 {
            try await Task.sleep(for: .milliseconds(1_200))
            let records = try await listDevelopmentCertificateRecords(
                teamID: context.teamID,
                adsid: context.adsid,
                xcodeToken: context.xcodeToken,
                anisette: context.anisette
            )
            if let match = records.first(where: { record in
                if let requestID, (record["certificateId"] as? String) == requestID { return true }
                return (record["machineName"] as? String) == context.clientLabel
            }), let content = certificateContent(in: match) {
                return content
            }
        }
        throw KagiError.unavailable(
            "Apple Developer Portal accepted the CSR but did not return the signed X.509 certificate."
        )
    }

    private func certificateContent(in response: [String: Any]) -> Data? {
        let request = response["certRequest"] as? [String: Any]
        guard let content = (request?["certContent"] as? Data) ?? (response["certContent"] as? Data),
              !content.isEmpty else { return nil }
        return content
    }

}
