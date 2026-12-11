// Copyright (c) KagiStore. All rights reserved.

import CryptoKit
import Foundation
import KagiFoundation
import Security
import Storage

// MARK: - Developer Portal Endpoints & SRP-6a Authentication

extension AppleIDSigningService {
    public func registeredDeviceUDID(
        teamID: String,
        preferredName: String,
        adsid: String,
        xcodeToken: String,
        anisette: AnisetteHeaderBundle
    ) async throws -> String? {
        let response = try await developerPortalAction(
            endpointPath: "/services/QH65B2/ios/listDevices.action",
            body: ["teamId": teamID],
            adsid: adsid,
            xcodeToken: xcodeToken,
            anisette: anisette
        )
        let rawDevices = response["devices"] as? [[String: Any]] ?? []
        let devices: [AppleRegisteredDevice] = rawDevices.compactMap {
            (entry: [String: Any]) -> AppleRegisteredDevice? in
            guard let udid = entry["deviceNumber"] as? String else { return nil }
            return AppleRegisteredDevice(
                udid: udid,
                name: (entry["deviceName"] as? String) ?? (entry["name"] as? String) ?? "",
                deviceClass: (entry["deviceClass"] as? String)
                    ?? (entry["deviceType"] as? String)
                    ?? (entry["deviceModel"] as? String)
                    ?? ""
            )
        }
        return AppleRegisteredDeviceSelector.select(from: devices, preferredName: preferredName)
    }

    // The device-registration request requires all six Apple identity fields at this boundary.
    // swiftlint:disable:next function_parameter_count
    public func ensureDeviceRegistered(
        teamID: String,
        deviceUDID: String,
        deviceName: String,
        adsid: String,
        xcodeToken: String,
        anisette: AnisetteHeaderBundle
    ) async throws {
        let listResp = try await developerPortalAction(
            endpointPath: "/services/QH65B2/ios/listDevices.action",
            body: ["teamId": teamID],
            adsid: adsid,
            xcodeToken: xcodeToken,
            anisette: anisette
        )
        let devices = (listResp["devices"] as? [[String: Any]]) ?? []
        let alreadyRegistered = devices.contains { entry in
            guard let number = entry["deviceNumber"] as? String else { return false }
            return UDIDMatcher.normalizeUDID(number) == UDIDMatcher.normalizeUDID(deviceUDID)
        }
        guard !alreadyRegistered else { return }

        let cleanName = deviceName.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == " " }
        let safeDeviceName = String(String.UnicodeScalarView(cleanName)).trimmingCharacters(in: .whitespaces)
        _ = try await developerPortalAction(
            endpointPath: "/services/QH65B2/ios/addDevice.action",
            body: [
                "teamId": teamID,
                "deviceNumber": deviceUDID,
                "name": safeDeviceName.isEmpty ? "iOS Device" : safeDeviceName
            ],
            adsid: adsid,
            xcodeToken: xcodeToken,
            anisette: anisette
        )
    }

    // Apple requires this complete context when registering the App ID and issuing its profile.
    // swiftlint:disable:next function_parameter_count
    public func ensureAppIDAndDownloadDevelopmentProfile(
        teamID: String,
        bundleIdentifier: String,
        appName: String,
        adsid: String,
        xcodeToken: String,
        anisette: AnisetteHeaderBundle
    ) async throws -> Data {
        let listResp = try await developerPortalAction(
            endpointPath: "/services/QH65B2/ios/listAppIds.action",
            body: ["teamId": teamID],
            adsid: adsid,
            xcodeToken: xcodeToken,
            anisette: anisette
        )
        let appIDs = (listResp["appIds"] as? [[String: Any]]) ?? []
        var appIdId = appIDs.first { ($0["identifier"] as? String) == bundleIdentifier }?["appIdId"] as? String

        if appIdId == nil {
            let cleanScalars = appName.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == " " }
            let cleanName = String(String.UnicodeScalarView(cleanScalars)).trimmingCharacters(in: .whitespaces)
            let addResp = try await developerPortalAction(
                endpointPath: "/services/QH65B2/ios/addAppId.action",
                body: [
                    "teamId": teamID,
                    "identifier": bundleIdentifier,
                    "name": cleanName.isEmpty ? "Sideloaded App" : cleanName
                ],
                adsid: adsid,
                xcodeToken: xcodeToken,
                anisette: anisette
            )
            appIdId = (addResp["appId"] as? [String: Any])?["appIdId"] as? String
        }

        guard let resolvedAppIdId = appIdId else {
            throw KagiError.unavailable(
            "Apple Developer Portal did not issue an App ID for \(bundleIdentifier). "
                + "Free accounts allow up to 10 App IDs every 7 days."
        )
        }

        let profResp = try await developerPortalAction(
            endpointPath: "/services/QH65B2/ios/downloadTeamProvisioningProfile.action",
            body: [
                "teamId": teamID,
                "appIdId": resolvedAppIdId
            ],
            adsid: adsid,
            xcodeToken: xcodeToken,
            anisette: anisette
        )

        guard let profileDict = profResp["provisioningProfile"] as? [String: Any],
              let encodedProfile = profileDict["encodedProfile"] as? Data,
              !encodedProfile.isEmpty else {
            throw KagiError.unavailable("Apple Developer Portal did not return a 7-day provisioning profile.")
        }

        return encodedProfile
    }

    func submitDevelopmentCSR(
        teamID: String,
        csrPEM: String,
        adsid: String,
        xcodeToken: String,
        anisette: AnisetteHeaderBundle
    ) async throws -> Data {
        let clientLabel = (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String) ?? "iOS Signer"
        let submitResp = try await developerPortalAction(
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

        if let certReq = submitResp["certRequest"] as? [String: Any],
           let certData = certReq["certContent"] as? Data,
           !certData.isEmpty {
            return certData
        }

        let certReq = (submitResp["certRequest"] as? [String: Any]) ?? [:]
        let requestID = (certReq["certRequestId"] as? String) ?? (certReq["certificateId"] as? String)

        for _ in 0..<4 {
            try await Task.sleep(for: .milliseconds(1200))
            let listResp = try await developerPortalAction(
                endpointPath: "/services/QH65B2/ios/listAllDevelopmentCerts.action",
                body: ["teamId": teamID],
                adsid: adsid,
                xcodeToken: xcodeToken,
                anisette: anisette
            )
            let certs = (listResp["certificates"] as? [[String: Any]]) ?? []
            if let matched = certs.first(where: { entry in
                if let requestID, (entry["certificateId"] as? String) == requestID { return true }
                return (entry["machineName"] as? String) == clientLabel
            }), let content = matched["certContent"] as? Data, !content.isEmpty {
                return content
            }
        }

        throw KagiError.unavailable(
            "Apple Developer Portal accepted the CSR but did not return the signed X.509 certificate."
        )
    }

    func developerPortalAction( // swiftlint:disable:this function_body_length
        endpointPath: String,
        body: [String: Any],
        adsid: String,
        xcodeToken: String,
        anisette: AnisetteHeaderBundle
    ) async throws -> [String: Any] {
        let requestID = UUID().uuidString.uppercased()
        guard let url = URL(string: "https://developerservices2.apple.com\(endpointPath)?clientId=XABBG36SBA") else {
            throw KagiError.invalidInput("Invalid Apple Developer Portal endpoint.")
        }

        var payload = body
        payload["clientId"] = "XABBG36SBA"
        payload["protocolVersion"] = "QH65B2"
        payload["requestId"] = requestID

        let xmlBody = try PropertyListSerialization.data(fromPropertyList: payload, format: .xml, options: 0)
        var headers = anisette.headers
        headers["Content-Type"] = "text/x-xml-plist"
        headers["Accept"] = "text/x-xml-plist"
        headers["User-Agent"] = anisette.userAgent
        headers["X-MMe-Client-Info"] = anisette.clientInfo
        headers["X-Xcode-Version"] = Self.xcodeClientInfoVersion
        headers["X-Apple-App-Info"] = "com.apple.gs.xcode.auth"
        headers["X-Apple-I-Identity-Id"] = adsid
        headers["X-Apple-GS-Token"] = xcodeToken
        headers["Accept-Language"] = "en-us"

        await DiagnosticLogger.shared.record(
            domain: .network,
            operation: "developer-portal-request",
            stage: "started",
            severity: .trace,
            engineUsed: "Native",
            humanSummary: "Developer service request started.",
            state: ["host": url.host ?? "unknown", "operation": url.lastPathComponent]
        )
        let responseTuple: (Data, HTTPURLResponse)
        do {
            responseTuple = try await Self.httpRequest(
                url: url,
                method: "POST",
                headers: headers,
                body: xmlBody
            )
        } catch {
            let nsError = error as NSError
            await DiagnosticLogger.shared.record(
                domain: .network,
                operation: "developer-portal-request",
                stage: "transport-failed",
                severity: .error,
                engineUsed: "Native",
                errorCode: "\(nsError.domain):\(nsError.code)",
                humanSummary: "Developer service request failed.",
                technicalDetail: error.localizedDescription,
                state: ["host": url.host ?? "unknown", "operation": url.lastPathComponent]
            )
            throw error
        }
        let (data, response) = responseTuple
        await DiagnosticLogger.shared.record(
            domain: .network,
            operation: "developer-portal-request",
            stage: "http-response",
            severity: (200..<300).contains(response.statusCode) ? .trace : .warning,
            engineUsed: "Native",
            errorCode: (200..<300).contains(response.statusCode) ? nil : String(response.statusCode),
            humanSummary: "Developer service returned an HTTP response.",
            state: ["host": url.host ?? "unknown", "operation": url.lastPathComponent,
                    "httpStatus": String(response.statusCode), "byteCount": String(data.count)]
        )
        if response.statusCode == 401 || response.statusCode == 403 {
            throw KagiError.unavailable(
                "Apple Developer session expired or was rejected (HTTP \(response.statusCode)). Sign in again."
            )
        }
        guard (200..<300).contains(response.statusCode) else {
            let detail = (try? Self.parseApplePlistOrJSON(data))
                .flatMap { $0["userString"] as? String }
            throw KagiError.unavailable(
                detail ?? "Apple Developer Portal returned HTTP \(response.statusCode)."
            )
        }
        let dict = try Self.parseApplePlistOrJSON(data)
        if let resultCode = (dict["resultCode"] as? NSNumber)?.intValue, resultCode != 0 {
            await DiagnosticLogger.shared.record(
                domain: .certificates,
                operation: "developer-portal-request",
                stage: "service-error",
                severity: .error,
                engineUsed: "Native",
                errorCode: String(resultCode),
                humanSummary: "Developer service rejected the operation.",
                state: ["operation": url.lastPathComponent]
            )
            if resultCode == 7460 {
                throw KagiError.unavailable(
                    "This Free Apple ID has reached Apple's 10-new-App-ID-per-7-days limit. "
                        + "Reuse an existing App ID or wait for Apple's weekly window to reset."
                )
            }
            let message = (dict["userString"] as? String)
                ?? (dict["resultString"] as? String)
                ?? "Developer Portal error \(resultCode)"
            throw KagiError.unavailable(message)
        }
        return dict
    }
}
