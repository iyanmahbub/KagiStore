// Copyright (c) KagiStore. All rights reserved.

import CommonCrypto
import CoreDomain
import CoreInfrastructure
import CryptoKit
import Foundation
import OpenSSL
import Security

/// Generated Anisette v3 headers and client metadata for Apple GrandSlam and Developer Portal requests.
public struct AnisetteHeaderBundle: Codable, Equatable, Sendable {
    public var clientInfo: String
    public var userAgent: String
    public var headers: [String: String]

    public init(clientInfo: String, userAgent: String, headers: [String: String]) {
        self.clientInfo = clientInfo
        self.userAgent = userAgent
        self.headers = headers
    }
}

/// Persisted Anisette v3 machine provisioning state (`identifier` + `adi_pb`).
public struct AnisetteProvisioningRecord: Codable, Equatable, Sendable {
    public var identifierBase64: String
    public var adiPBBase64: String?

    public init(identifierBase64: String, adiPBBase64: String? = nil) {
        self.identifierBase64 = identifierBase64
        self.adiPBBase64 = adiPBBase64
    }
}

/// Encrypted session credentials returned by Free Apple ID authentication.
public struct AppleIDDeveloperCredentials: Codable, Equatable, Sendable {
    public var summary: AppleIDAccountSummary
    public var adsid: String
    public var xcodeToken: String
    public var idmsToken: String
    public var p12Data: Data
    public var p12Password: String

    public init(
        summary: AppleIDAccountSummary,
        adsid: String,
        xcodeToken: String,
        idmsToken: String,
        p12Data: Data,
        p12Password: String
    ) {
        self.summary = summary
        self.adsid = adsid
        self.xcodeToken = xcodeToken
        self.idmsToken = idmsToken
        self.p12Data = p12Data
        self.p12Password = p12Password
    }
}

/// Two-factor verification callback invoked when Apple challenges a Free Apple ID login.
public typealias AppleIDVerificationCodeProvider = @Sendable (_ sentViaSMS: Bool) async -> String?

/// Free Apple ID sign-in, Anisette v3 header generation, local RSA/EC keypair + PKCS#10 CSR creation, device registration, App ID creation, and 7-day development profile signing.
public struct AppleIDSigningService: SigningEngine.Service, Sendable {
    public static let defaultAnisetteURL: URL = {
        if let configured = (Bundle.main.object(forInfoDictionaryKey: "AnisetteServerURL") as? String)
            .flatMap({ URL(string: $0) }) {
            return configured
        }
        return URL(fileURLWithPath: "/")
    }()

    private static let xcodeClientInfoVersion = "26.4 (17E192)"
    private let certificateSigner: CertificateSigningService

    public init(certificateSigner: CertificateSigningService = CertificateSigningService()) {
        self.certificateSigner = certificateSigner
    }

    public func start() async throws {}

    // MARK: - 1. Anisette v3 Header Generation

    /// Generates Anisette v3 headers (`X-Apple-I-MD`, `X-Apple-I-MD-M`, `X-Apple-I-MD-LU`, `X-Apple-I-MD-RINFO`, `X-Mme-Device-Id`) from an Anisette v3 server (with v1 JSON fallback).
    public func generateAnisetteHeaders(
        serverURL: URL = Self.defaultAnisetteURL,
        existingRecord: AnisetteProvisioningRecord? = nil
    ) async throws -> (bundle: AnisetteHeaderBundle, updatedRecord: AnisetteProvisioningRecord) {
        let baseString = serverURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let identifierData: Data
        if let existingRecord,
           let decoded = Data(base64Encoded: existingRecord.identifierBase64),
           decoded.count == 16 {
            identifierData = decoded
        } else {
            identifierData = Self.randomBytes(count: 16)
        }

        let deviceID = Self.uuidString(from16Bytes: identifierData).lowercased()
        let localUserID = SHA256.hash(data: identifierData).map { String(format: "%02x", $0) }.joined()
        let isoFormatter = ISO8601DateFormatter()
        isoFormatter.formatOptions = [.withInternetDateTime]
        isoFormatter.timeZone = TimeZone(secondsFromGMT: 0)
        let clientTime = isoFormatter.string(from: .now)

        // Probe /v3/client_info first
        if let clientInfoURL = URL(string: "\(baseString)/v3/client_info"),
           let (infoData, infoResp) = try? await Self.httpRequest(url: clientInfoURL, method: "GET"),
           (200..<300).contains(infoResp.statusCode),
           let infoJSON = (try? JSONSerialization.jsonObject(with: infoData)) as? [String: Any],
           let reportedClientInfo = infoJSON["client_info"] as? String,
           let reportedUserAgent = infoJSON["user_agent"] as? String {
            var adiPBData = existingRecord?.adiPBBase64.flatMap { Data(base64Encoded: $0) }
            if adiPBData == nil {
                adiPBData = try await provisionAnisetteV3(
                    baseURLString: baseString,
                    identifierData: identifierData,
                    deviceID: deviceID,
                    localUserID: localUserID,
                    clientInfo: reportedClientInfo,
                    userAgent: reportedUserAgent
                )
            }

            guard let getHeadersURL = URL(string: "\(baseString)/v3/get_headers") else {
                throw KagiError.invalidInput("Invalid Anisette v3 server URL.")
            }
            let bodyDict: [String: String] = [
                "identifier": identifierData.base64EncodedString(),
                "adi_pb": adiPBData?.base64EncodedString() ?? ""
            ]
            let bodyData = try JSONSerialization.data(withJSONObject: bodyDict)
            let (hdrData, hdrResp) = try await Self.httpRequest(
                url: getHeadersURL,
                method: "POST",
                headers: ["Content-Type": "application/json"],
                body: bodyData
            )
            guard (200..<300).contains(hdrResp.statusCode),
                  let hdrJSON = (try? JSONSerialization.jsonObject(with: hdrData)) as? [String: Any],
                  let oneTimePassword = hdrJSON["X-Apple-I-MD"] as? String,
                  let machineID = hdrJSON["X-Apple-I-MD-M"] as? String else {
                throw KagiError.unavailable("Anisette v3 server did not return machine headers.")
            }

            let routingInfo = (hdrJSON["X-Apple-I-MD-RINFO"] as? String)
                ?? (hdrJSON["X-Apple-I-MD-RINFO"] as? NSNumber)?.stringValue
                ?? "17106176"

            let headers: [String: String] = [
                "X-Apple-I-MD": oneTimePassword,
                "X-Apple-I-MD-M": machineID,
                "X-Apple-I-MD-RINFO": routingInfo,
                "X-Apple-I-MD-LU": localUserID,
                "X-Mme-Device-Id": deviceID,
                "X-Apple-I-Client-Time": clientTime,
                "X-Apple-I-TimeZone": "UTC",
                "X-Apple-Locale": "en_US",
                "X-Apple-I-SRL-NO": "0"
            ]
            let record = AnisetteProvisioningRecord(
                identifierBase64: identifierData.base64EncodedString(),
                adiPBBase64: adiPBData?.base64EncodedString()
            )
            return (AnisetteHeaderBundle(clientInfo: reportedClientInfo, userAgent: reportedUserAgent, headers: headers), record)
        }

        // Fallback to v1 GET / JSON server
        let (v1Data, v1Resp) = try await Self.httpRequest(url: serverURL, method: "GET")
        guard (200..<300).contains(v1Resp.statusCode),
              let v1JSON = (try? JSONSerialization.jsonObject(with: v1Data)) as? [String: Any],
              let otp = v1JSON["X-Apple-I-MD"] as? String,
              let mid = v1JSON["X-Apple-I-MD-M"] as? String else {
            throw KagiError.unavailable("Unable to fetch Anisette authentication headers from \(serverURL.host ?? serverURL.absoluteString).")
        }
        let rinfo = (v1JSON["X-Apple-I-MD-RINFO"] as? String)
            ?? (v1JSON["X-Apple-I-MD-RINFO"] as? NSNumber)?.stringValue
            ?? "17106176"
        let fallbackClientInfo = (v1JSON["X-MMe-Client-Info"] as? String)
            ?? "<MacBookPro18,3> <Mac OS X;15.1;24B83> <com.apple.AuthKit/1 (com.apple.dt.Xcode/3594.4.19)>"
        let fallbackUA = "Xcode"
        let headers: [String: String] = [
            "X-Apple-I-MD": otp,
            "X-Apple-I-MD-M": mid,
            "X-Apple-I-MD-RINFO": rinfo,
            "X-Apple-I-MD-LU": (v1JSON["X-Apple-I-MD-LU"] as? String) ?? localUserID,
            "X-Mme-Device-Id": (v1JSON["X-Mme-Device-Id"] as? String) ?? deviceID,
            "X-Apple-I-Client-Time": clientTime,
            "X-Apple-I-TimeZone": "UTC",
            "X-Apple-Locale": "en_US",
            "X-Apple-I-SRL-NO": "0"
        ]
        let record = AnisetteProvisioningRecord(identifierBase64: identifierData.base64EncodedString(), adiPBBase64: nil)
        return (AnisetteHeaderBundle(clientInfo: fallbackClientInfo, userAgent: fallbackUA, headers: headers), record)
    }

    // MARK: - 2. Local RSA & EC Keypair + PKCS#10 CSR + PKCS#12 Bundling

    public enum KeypairKind: String, Codable, CaseIterable, Sendable {
        case rsa2048
        case ecP256
    }

    public struct LocalDevelopmentKeyMaterial: Sendable {
        public var privateKeyPEM: Data
        public var csrPEM: String
        public var publicKeyDER: Data
    }

    /// Generates a local RSA-2048 or EC P-256 keypair and signed PKCS#10 Certificate Signing Request using OpenSSL.
    public func generateLocalKeypairAndCSR(
        commonName: String = "iOS Development",
        emailAddress: String,
        kind: KeypairKind = .rsa2048
    ) throws -> LocalDevelopmentKeyMaterial {
        guard let pkeyCtx = EVP_PKEY_CTX_new_id(kind == .rsa2048 ? EVP_PKEY_RSA : EVP_PKEY_EC, nil) else {
            throw KagiError.unavailable("Failed to initialize cryptographic key generator.")
        }
        defer { EVP_PKEY_CTX_free(pkeyCtx) }

        guard EVP_PKEY_keygen_init(pkeyCtx) > 0 else {
            throw KagiError.unavailable("Failed to start cryptographic key generation.")
        }

        if kind == .rsa2048 {
            guard EVP_PKEY_CTX_set_rsa_keygen_bits(pkeyCtx, 2048) > 0 else {
                throw KagiError.unavailable("Failed to configure 2048-bit RSA modulus.")
            }
        } else {
            guard EVP_PKEY_CTX_set_ec_paramgen_curve_nid(pkeyCtx, NID_X9_62_prime256v1) > 0 else {
                throw KagiError.unavailable("Failed to configure P-256 elliptic curve.")
            }
        }

        var rawPKey: OpaquePointer?
        guard EVP_PKEY_keygen(pkeyCtx, &rawPKey) > 0, let pkey = rawPKey else {
            throw KagiError.unavailable("Failed to generate local development keypair.")
        }
        defer { EVP_PKEY_free(pkey) }

        // Export Private Key PEM
        guard let privBio = BIO_new(BIO_s_mem()) else {
            throw KagiError.unavailable("Failed to allocate memory buffer for private key.")
        }
        defer { BIO_free(privBio) }
        guard PEM_write_bio_PrivateKey(privBio, pkey, nil, nil, 0, nil, nil) > 0 else {
            throw KagiError.unavailable("Failed to serialize generated private key.")
        }
        let privateKeyPEM = Self.readBIOData(privBio)

        // Export SubjectPublicKeyInfo DER
        guard let pubBio = BIO_new(BIO_s_mem()) else {
            throw KagiError.unavailable("Failed to allocate memory buffer for public key.")
        }
        defer { BIO_free(pubBio) }
        guard i2d_PUBKEY_bio(pubBio, pkey) > 0 else {
            throw KagiError.unavailable("Failed to serialize public key DER.")
        }
        let publicKeyDER = Self.readBIOData(pubBio)

        // Build and sign X509_REQ (PKCS#10 CSR)
        guard let req = X509_REQ_new() else {
            throw KagiError.unavailable("Failed to allocate X.509 CSR structure.")
        }
        defer { X509_REQ_free(req) }

        _ = X509_REQ_set_version(req, 0)
        if let subj = X509_REQ_get_subject_name(req) {
            _ = emailAddress.withCString { ptr in
                X509_NAME_add_entry_by_txt(subj, "emailAddress", MBSTRING_UTF8, ptr, -1, -1, 0)
            }
            _ = commonName.withCString { ptr in
                X509_NAME_add_entry_by_txt(subj, "CN", MBSTRING_UTF8, ptr, -1, -1, 0)
            }
            _ = "US".withCString { ptr in
                X509_NAME_add_entry_by_txt(subj, "C", MBSTRING_ASC, ptr, -1, -1, 0)
            }
        }
        guard X509_REQ_set_pubkey(req, pkey) > 0,
              X509_REQ_sign(req, pkey, EVP_sha256()) > 0 else {
            throw KagiError.unavailable("Failed to sign PKCS#10 Certificate Signing Request.")
        }

        guard let csrBio = BIO_new(BIO_s_mem()) else {
            throw KagiError.unavailable("Failed to allocate CSR buffer.")
        }
        defer { BIO_free(csrBio) }
        guard PEM_write_bio_X509_REQ(csrBio, req) > 0,
              let csrString = String(data: Self.readBIOData(csrBio), encoding: .utf8) else {
            throw KagiError.unavailable("Failed to encode CSR as PEM.")
        }

        return LocalDevelopmentKeyMaterial(
            privateKeyPEM: privateKeyPEM,
            csrPEM: csrString,
            publicKeyDER: publicKeyDER
        )
    }

    /// Packages a DER X.509 development certificate and PEM private key into a password-protected `.p12` archive.
    public func createPKCS12Archive(
        certificateDER: Data,
        privateKeyPEM: Data,
        password: String,
        friendlyName: String = "Apple ID Development Certificate"
    ) throws -> Data {
        let certPtr: OpaquePointer? = certificateDER.withUnsafeBytes { rawBuf in
            var ptr = rawBuf.bindMemory(to: UInt8.self).baseAddress
            return d2i_X509(nil, &ptr, certificateDER.count)
        }
        guard let x509 = certPtr else {
            throw KagiError.invalidInput("Apple Developer Portal returned an unreadable X.509 certificate.")
        }
        defer { X509_free(x509) }

        guard let keyBio = privateKeyPEM.withUnsafeBytes({ rawBuf -> OpaquePointer? in
            guard let base = rawBuf.baseAddress else { return nil }
            return BIO_new_mem_buf(base, Int32(privateKeyPEM.count))
        }) else {
            throw KagiError.unavailable("Unable to read private key buffer.")
        }
        defer { BIO_free(keyBio) }

        guard let pkey = PEM_read_bio_PrivateKey(keyBio, nil, nil, nil) else {
            throw KagiError.invalidInput("Unable to parse local private key PEM.")
        }
        defer { EVP_PKEY_free(pkey) }

        let p12Ptr: OpaquePointer? = password.withCString { passCStr in
            friendlyName.withCString { nameCStr in
                PKCS12_create(
                    UnsafeMutablePointer(mutating: passCStr),
                    UnsafeMutablePointer(mutating: nameCStr),
                    pkey,
                    x509,
                    nil,
                    NID_pbe_WithSHA1And3_Key_TripleDES_CBC,
                    NID_pbe_WithSHA1And3_Key_TripleDES_CBC,
                    2048,
                    2048,
                    0
                )
            }
        }
        guard let p12 = p12Ptr else {
            throw KagiError.unavailable("Failed to assemble PKCS#12 identity container.")
        }
        defer { PKCS12_free(p12) }

        guard let outBio = BIO_new(BIO_s_mem()) else {
            throw KagiError.unavailable("Failed to allocate PKCS#12 output buffer.")
        }
        defer { BIO_free(outBio) }

        guard i2d_PKCS12_bio(outBio, p12) > 0 else {
            throw KagiError.unavailable("Failed to serialize PKCS#12 identity container.")
        }
        return Self.readBIOData(outBio)
    }

    // MARK: - 3. Free Apple ID Authentication & Provisioning

    /// Authenticates a Free Apple ID via GrandSlam SRP-6a + Anisette v3, ensures a development certificate, and registers the current device UDID.
    public func authenticateAndPrepareIdentity(
        appleIDEmail: String,
        password: String,
        deviceUDID: String?,
        deviceName: String = "iPhone",
        anisetteServerURL: URL = Self.defaultAnisetteURL,
        existingAnisetteRecord: AnisetteProvisioningRecord? = nil,
        verificationCodeProvider: AppleIDVerificationCodeProvider
    ) async throws -> (credentials: AppleIDDeveloperCredentials, anisetteRecord: AnisetteProvisioningRecord) {
        let normalizedEmail = appleIDEmail.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalizedEmail.isEmpty, !password.isEmpty else {
            throw KagiError.invalidInput("Enter both your Apple ID email and password.")
        }

        let (anisetteBundle, updatedRecord) = try await generateAnisetteHeaders(
            serverURL: anisetteServerURL,
            existingRecord: existingAnisetteRecord
        )

        let urlBag = try await fetchGrandSlamURLBag(anisette: anisetteBundle)
        guard let gsServiceURLString = urlBag["gsService"],
              let gsServiceURL = URL(string: gsServiceURLString) else {
            throw KagiError.unavailable("Apple GrandSlam service lookup did not return an authentication endpoint.")
        }

        let srpAuth = try await performGrandSlamSRP(
            email: normalizedEmail,
            password: password,
            gsServiceURL: gsServiceURL,
            anisette: anisetteBundle,
            verificationCodeProvider: verificationCodeProvider
        )

        // List developer teams
        let teamsResp = try await developerPortalAction(
            endpointPath: "/services/QH65B2/listTeams.action",
            body: [:],
            adsid: srpAuth.adsid,
            xcodeToken: srpAuth.xcodeToken,
            anisette: anisetteBundle
        )
        guard let teams = teamsResp["teams"] as? [[String: Any]],
              let primaryTeam = teams.first,
              let teamID = primaryTeam["teamId"] as? String else {
            throw KagiError.unavailable("No Apple Developer team is associated with \(normalizedEmail). Sign in once to accept the free developer terms.")
        }
        let teamName = (primaryTeam["name"] as? String) ?? normalizedEmail

        // Register current device UDID if supplied
        if let normalizedUDID = UDIDMatcher.normalizeUDID(deviceUDID), !normalizedUDID.isEmpty {
            try await ensureDeviceRegistered(
                teamID: teamID,
                deviceUDID: normalizedUDID,
                deviceName: deviceName,
                adsid: srpAuth.adsid,
                xcodeToken: srpAuth.xcodeToken,
                anisette: anisetteBundle
            )
        }

        // Generate local RSA-2048 keypair + CSR and submit development certificate
        let keyMaterial = try generateLocalKeypairAndCSR(
            commonName: "iOS Development",
            emailAddress: normalizedEmail,
            kind: .rsa2048
        )
        let certDER = try await submitDevelopmentCSR(
            teamID: teamID,
            csrPEM: keyMaterial.csrPEM,
            adsid: srpAuth.adsid,
            xcodeToken: srpAuth.xcodeToken,
            anisette: anisetteBundle
        )

        let generatedP12Password = UUID().uuidString
        let p12Data = try createPKCS12Archive(
            certificateDER: certDER,
            privateKeyPEM: keyMaterial.privateKeyPEM,
            password: generatedP12Password
        )

        let certSummary = try? OCSPRevocationChecker.parseCertificate(der: certDER)
        let appIDsResp = try? await developerPortalAction(
            endpointPath: "/services/QH65B2/ios/listAppIds.action",
            body: ["teamId": teamID],
            adsid: srpAuth.adsid,
            xcodeToken: srpAuth.xcodeToken,
            anisette: anisetteBundle
        )
        let existingAppIDs = (appIDsResp?["appIds"] as? [[String: Any]]) ?? []

        let summary = AppleIDAccountSummary(
            appleIDEmail: normalizedEmail,
            teamIdentifier: teamID,
            teamName: teamName,
            certificateSerialNumber: certSummary?.serialNumberHex ?? "00",
            expirationDate: Date().addingTimeInterval(7 * 86_400),
            registeredAppIDCount: existingAppIDs.count,
            maxWeeklyAppIDs: 10,
            anisetteServerURL: anisetteServerURL
        )

        let credentials = AppleIDDeveloperCredentials(
            summary: summary,
            adsid: srpAuth.adsid,
            xcodeToken: srpAuth.xcodeToken,
            idmsToken: srpAuth.idmsToken,
            p12Data: p12Data,
            p12Password: generatedP12Password
        )
        return (credentials, updatedRecord)
    }

    // MARK: - 4. 7-Day Development Profile Provisioning & Signing

    /// Registers an App ID (`<bundleID>.<teamID>`), downloads a 7-day `IOS_APP_DEVELOPMENT` `.mobileprovision`, and signs the `.ipa`.
    public func signIPAWithAppleID(
        archiveURL: URL,
        credentials: AppleIDDeveloperCredentials,
        deviceUDID: String,
        deviceName: String = "iPhone",
        configuration: SigningConfiguration = SigningConfiguration(),
        hostOSVersion: String = "18.0",
        existingAnisetteRecord: AnisetteProvisioningRecord? = nil,
        outputDirectory: URL? = nil
    ) async throws -> SignedArchiveArtifact {
        let normalizedUDID = UDIDMatcher.normalizeUDID(deviceUDID) ?? ""
        guard !normalizedUDID.isEmpty else {
            throw KagiError.invalidInput("Free Apple ID signing requires your device UDID so Apple can include it in the 7-day development profile.")
        }

        let (anisetteBundle, _) = try await generateAnisetteHeaders(
            serverURL: credentials.summary.anisetteServerURL,
            existingRecord: existingAnisetteRecord
        )

        let teamID = credentials.summary.teamIdentifier
        try await ensureDeviceRegistered(
            teamID: teamID,
            deviceUDID: normalizedUDID,
            deviceName: deviceName,
            adsid: credentials.adsid,
            xcodeToken: credentials.xcodeToken,
            anisette: anisetteBundle
        )

        // Inspect original bundle ID from archive so we register a unique team-scoped App ID
        let originalInfo = try Self.inspectMainAppInfoPlist(inIPA: archiveURL)
        let baseBundleID = configuration.customBundleIdentifier
            ?? (originalInfo["CFBundleIdentifier"] as? String)
            ?? (Bundle.main.bundleIdentifier ?? "app.sideloaded")
        let appDisplayName = configuration.customDisplayName
            ?? (originalInfo["CFBundleDisplayName"] as? String)
            ?? (originalInfo["CFBundleName"] as? String)
            ?? "App"

        let scopedBundleID = baseBundleID.lowercased().hasSuffix(".\(teamID.lowercased())")
            ? baseBundleID
            : "\(baseBundleID).\(teamID.lowercased())"

        let profileData = try await ensureAppIDAndDownloadDevelopmentProfile(
            teamID: teamID,
            bundleIdentifier: scopedBundleID,
            appName: appDisplayName,
            adsid: credentials.adsid,
            xcodeToken: credentials.xcodeToken,
            anisette: anisetteBundle
        )

        var updatedConfig = configuration
        updatedConfig.customBundleIdentifier = scopedBundleID
        // Free accounts usually lack wildcard extension App IDs unless explicitly provisioned
        if updatedConfig.extensionProfiles.isEmpty {
            updatedConfig.removeUncoveredExtensions = true
        }

        var signed = try await certificateSigner.signIPA(
            archiveURL: archiveURL,
            p12Data: credentials.p12Data,
            p12Password: credentials.p12Password,
            mobileProvisionData: profileData,
            configuration: updatedConfig,
            hostOSVersion: hostOSVersion,
            deviceUDID: normalizedUDID,
            revocationStatus: .valid,
            outputDirectory: outputDirectory
        )
        signed.signedViaAppleID = true
        signed.signingIdentityName = "Apple ID (\(credentials.summary.appleIDEmail))"
        signed.expirationDate = min(signed.expirationDate ?? .distantFuture, Date().addingTimeInterval(7 * 86_400))
        return signed
    }

    // MARK: - Developer Portal Endpoints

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
            throw KagiError.unavailable("Apple Developer Portal did not issue an App ID for \(bundleIdentifier). Note that free accounts allow up to 10 App IDs every 7 days.")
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

    private func submitDevelopmentCSR(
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

        throw KagiError.unavailable("Apple Developer Portal accepted the CSR but did not return the signed X.509 certificate.")
    }

    private func developerPortalAction(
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
        headers["X-Apple-I-Identity-Id"] = adsid
        headers["X-Apple-GS-Token"] = xcodeToken
        headers["Accept-Language"] = "en-us"

        let (data, response) = try await Self.httpRequest(url: url, method: "POST", headers: headers, body: xmlBody)
        let dict = try Self.parseApplePlistOrJSON(data)
        if let resultCode = (dict["resultCode"] as? NSNumber)?.intValue, resultCode != 0 {
            let message = (dict["userString"] as? String)
                ?? (dict["resultString"] as? String)
                ?? "Developer Portal error \(resultCode)"
            throw KagiError.unavailable(message)
        }
        if response.statusCode == 401 || response.statusCode == 403 {
            throw KagiError.unavailable("Apple Developer session expired or was rejected (HTTP \(response.statusCode)). Sign in again.")
        }
        return dict
    }

    // MARK: - Anisette v3 WebSocket Provisioning & GrandSlam SRP-6a

    private func provisionAnisetteV3(
        baseURLString: String,
        identifierData: Data,
        deviceID: String,
        localUserID: String,
        clientInfo: String,
        userAgent: String
    ) async throws -> Data {
        let lookupHeaders: [String: String] = [
            "User-Agent": userAgent,
            "X-MMe-Client-Info": clientInfo,
            "X-Mme-Device-Id": deviceID,
            "X-Apple-I-Locale": "en_US",
            "X-Apple-I-TimeZone": "UTC"
        ]
        guard let lookupURL = URL(string: "https://gsa.apple.com/grandslam/GsService2/lookup") else {
            throw KagiError.invalidInput("Invalid GrandSlam lookup URL.")
        }
        let (bagData, _) = try await Self.httpRequest(url: lookupURL, method: "GET", headers: lookupHeaders)
        let bagPlist = try Self.parseApplePlistOrJSON(bagData)
        guard let urls = bagPlist["urls"] as? [String: String],
              let startURLString = urls["midStartProvisioning"],
              let finishURLString = urls["midFinishProvisioning"],
              let startURL = URL(string: startURLString),
              let finishURL = URL(string: finishURLString) else {
            throw KagiError.unavailable("Apple provisioning endpoints were missing from GrandSlam lookup.")
        }

        let startReqBody = try PropertyListSerialization.data(
            fromPropertyList: ["Header": [String: Any](), "Request": [String: Any]()],
            format: .xml,
            options: 0
        )
        var provHeaders = lookupHeaders
        provHeaders["Content-Type"] = "text/x-xml-plist"
        provHeaders["X-Apple-I-MD-LU"] = localUserID
        let (startData, _) = try await Self.httpRequest(url: startURL, method: "POST", headers: provHeaders, body: startReqBody)
        let startPlist = try Self.parseApplePlistOrJSON(startData)
        guard let startResp = startPlist["Response"] as? [String: Any],
              let spim = startResp["spim"] as? String else {
            throw KagiError.unavailable("Apple midStartProvisioning did not return a provisioning challenge.")
        }

        guard let httpWSURL = URL(string: "\(baseURLString)/v3/provisioning_session"),
              var wsComponents = URLComponents(url: httpWSURL, resolvingAgainstBaseURL: false) else {
            throw KagiError.invalidInput("Invalid Anisette v3 WebSocket URL.")
        }
        wsComponents.scheme = (wsComponents.scheme == "http") ? "ws" : "wss"
        guard let wsURL = wsComponents.url else {
            throw KagiError.invalidInput("Invalid Anisette v3 WebSocket scheme.")
        }

        let wsSession = URLSession(configuration: .ephemeral)
        defer { wsSession.finishTasksAndInvalidate() }
        let wsTask = wsSession.webSocketTask(with: wsURL)
        wsTask.resume()
        defer { wsTask.cancel(with: .normalClosure, reason: nil) }

        while true {
            let message = try await Self.receiveWSJSON(from: wsTask)
            let result = (message["result"] as? String) ?? ""
            switch result {
            case "GiveIdentifier":
                try await Self.sendWSJSON(["identifier": identifierData.base64EncodedString()], to: wsTask)
            case "GiveStartProvisioningData":
                try await Self.sendWSJSON(["spim": spim], to: wsTask)
            case "GiveEndProvisioningData":
                guard let cpim = message["cpim"] as? String else {
                    throw KagiError.unavailable("Anisette server omitted cpim during provisioning.")
                }
                let finishReqBody = try PropertyListSerialization.data(
                    fromPropertyList: ["Header": [String: Any](), "Request": ["cpim": cpim]],
                    format: .xml,
                    options: 0
                )
                let (finishData, _) = try await Self.httpRequest(url: finishURL, method: "POST", headers: provHeaders, body: finishReqBody)
                let finishPlist = try Self.parseApplePlistOrJSON(finishData)
                guard let finishResp = finishPlist["Response"] as? [String: Any],
                      let ptm = finishResp["ptm"] as? String,
                      let tk = finishResp["tk"] as? String else {
                    throw KagiError.unavailable("Apple midFinishProvisioning rejected the provisioning session.")
                }
                try await Self.sendWSJSON(["ptm": ptm, "tk": tk], to: wsTask)
            case "ProvisioningSuccess":
                guard let adiB64 = message["adi_pb"] as? String,
                      let adiData = Data(base64Encoded: adiB64),
                      !adiData.isEmpty else {
                    throw KagiError.unavailable("Anisette server returned empty adi_pb state.")
                }
                return adiData
            default:
                let detail = (message["message"] as? String) ?? result
                throw KagiError.unavailable("Anisette v3 provisioning failed: \(detail)")
            }
        }
    }

    private func fetchGrandSlamURLBag(anisette: AnisetteHeaderBundle) async throws -> [String: String] {
        guard let url = URL(string: "https://gsa.apple.com/grandslam/GsService2/lookup") else {
            throw KagiError.invalidInput("Invalid GrandSlam lookup URL.")
        }
        var headers = anisette.headers
        headers["User-Agent"] = anisette.userAgent
        headers["X-MMe-Client-Info"] = anisette.clientInfo
        let (data, _) = try await Self.httpRequest(url: url, method: "GET", headers: headers)
        let plist = try Self.parseApplePlistOrJSON(data)
        guard let urls = plist["urls"] as? [String: String] else {
            throw KagiError.unavailable("Unable to read Apple GrandSlam URL bag.")
        }
        return urls
    }

    private struct GrandSlamTokens {
        var adsid: String
        var idmsToken: String
        var xcodeToken: String
    }

    private func performGrandSlamSRP(
        email: String,
        password: String,
        gsServiceURL: URL,
        anisette: AnisetteHeaderBundle,
        verificationCodeProvider: AppleIDVerificationCodeProvider
    ) async throws -> GrandSlamTokens {
        // RFC 5054 2048-bit group N and g = 2 via OpenSSL BIGNUM
        let nHex =
            "AC6BDB41324A9A9BF166DE5E1389582FAF72B6651987EE07FC3192943DB56050A37329CBB4A099ED8193E0757767A13DD52312AB4B03310D" +
            "CD7F48A9DA04FD50E8083969EDB767B0CF6095179A163AB3661A05FBD5FAAAE82918A9962F0B93B855F97993EC975EEAA80D740ADBF4FF74" +
            "7359D041D5C33EA71D281E446B14773BCA97B43A23FB801676BD207A436C6481F1D2B9078717461A5B9D32E688F87748544523B524B0D57D" +
            "5EA77A2775D2ECFA032CFBDBF52FB3786160279004E57AE6AF874E7303CE53299CCC041C7BC308D82A5698F3A8D0C38271AE35F8E9DBFBB6" +
            "94B5C803D89F7AE435DE236D525F54759B65E372FCD68EF20FA7111F9E4AFF73"

        var bnN: OpaquePointer?
        _ = nHex.withCString { BN_hex2bn(&bnN, $0) }
        guard let N = bnN,
              let g = BN_new(),
              let a = BN_new(),
              let A = BN_new(),
              let ctx = BN_CTX_new() else {
            if let bnN { BN_free(bnN) }
            throw KagiError.unavailable("Failed to initialize SRP-6a big-integer parameters.")
        }
        defer {
            BN_free(N)
            BN_free(g)
            BN_free(a)
            BN_free(A)
            BN_CTX_free(ctx)
        }

        _ = BN_set_word(g, 2)
        _ = BN_rand(a, 256, BN_RAND_TOP_ANY, BN_RAND_BOTTOM_ANY)
        _ = BN_mod_exp(A, g, a, N, ctx)

        let bytesA = Self.bnToPaddedData(A, length: 256)
        let bytesN = Self.bnToPaddedData(N, length: 256)
        var bytesG = Data(repeating: 0, count: 255)
        bytesG.append(0x02)

        var cpd: [String: Any] = [
            "bootstrap": true,
            "icscrec": true,
            "pbe": false,
            "prkgen": true,
            "svct": "iCloud",
            "loc": "en_US"
        ]
        for (k, v) in anisette.headers { cpd[k] = v }

        let initReq: [String: Any] = [
            "Header": ["Version": "1.0.1"],
            "Request": [
                "A2k": bytesA,
                "cpd": cpd,
                "o": "init",
                "ps": ["s2k", "s2k_fo"],
                "u": email
            ]
        ]

        let initResp = try await sendGrandSlamRequest(url: gsServiceURL, payload: initReq, anisette: anisette)
        guard let salt = initResp["s"] as? Data,
              let serverB = initResp["B"] as? Data,
              let iterations = (initResp["i"] as? NSNumber)?.intValue,
              let cookie = initResp["c"] as? String else {
            throw KagiError.unavailable("Apple GrandSlam SRP challenge missed required parameters.")
        }
        let proto = (initResp["sp"] as? String) ?? "s2k"

        let passwordHash = Data(SHA256.hash(data: Data(password.utf8)))
        let pbkdfInput: Data
        if proto == "s2k_fo" {
            let hexString = passwordHash.map { String(format: "%02x", $0) }.joined()
            pbkdfInput = Data(hexString.utf8)
        } else {
            pbkdfInput = passwordHash
        }
        let derivedKey = try Self.pbkdf2SHA256(password: pbkdfInput, salt: salt, iterations: iterations, keyLength: 32)
        var xInput = Data()
        xInput.append(salt)
        xInput.append(Data(":".utf8))
        xInput.append(derivedKey)
        let xHash = Data(SHA256.hash(data: Data(SHA256.hash(data: xInput))))

        var kInput = Data()
        kInput.append(bytesN)
        kInput.append(bytesG)
        let kHash = Data(SHA256.hash(data: kInput))

        var uInput = Data()
        uInput.append(bytesA)
        uInput.append(serverB)
        let uHash = Data(SHA256.hash(data: uInput))

        guard let B = Self.dataToBN(serverB),
              let x = Self.dataToBN(xHash),
              let k = Self.dataToBN(kHash),
              let u = Self.dataToBN(uHash),
              let gx = BN_new(),
              let kgx = BN_new(),
              let diff = BN_new(),
              let ux = BN_new(),
              let exp = BN_new(),
              let S = BN_new() else {
            throw KagiError.unavailable("Failed to allocate SRP-6a shared secret registers.")
        }
        defer {
            BN_free(B); BN_free(x); BN_free(k); BN_free(u)
            BN_free(gx); BN_free(kgx); BN_free(diff); BN_free(ux); BN_free(exp); BN_free(S)
        }

        _ = BN_mod_exp(gx, g, x, N, ctx)
        _ = BN_mod_mul(kgx, k, gx, N, ctx)
        _ = BN_mod_sub(diff, B, kgx, N, ctx)
        _ = BN_mul(ux, u, x, ctx)
        _ = BN_add(exp, a, ux)
        _ = BN_mod_exp(S, diff, exp, N, ctx)

        let bytesS = Self.bnToPaddedData(S, length: 256)
        let sessionKeyK = Data(SHA256.hash(data: bytesS))

        let hashN = Data(SHA256.hash(data: bytesN))
        let hashG = Data(SHA256.hash(data: bytesG))
        var xorNG = Data(count: 32)
        for idx in 0..<32 {
            xorNG[idx] = hashN[idx] ^ hashG[idx]
        }
        let hashUser = Data(SHA256.hash(data: Data(email.utf8)))
        var m1Input = Data()
        m1Input.append(xorNG)
        m1Input.append(hashUser)
        m1Input.append(salt)
        m1Input.append(bytesA)
        m1Input.append(serverB)
        m1Input.append(sessionKeyK)
        let m1 = Data(SHA256.hash(data: m1Input))

        let completeReq: [String: Any] = [
            "Header": ["Version": "1.0.1"],
            "Request": [
                "M1": m1,
                "c": cookie,
                "cpd": cpd,
                "o": "complete",
                "u": email
            ]
        ]

        let completeResp = try await sendGrandSlamRequest(url: gsServiceURL, payload: completeReq, anisette: anisette)
        guard let spdEncrypted = completeResp["spd"] as? Data else {
            throw KagiError.unavailable("Apple GrandSlam sign-in did not return session payload data.")
        }

        let extraKey = Data(HMAC<SHA256>.authenticationCode(for: Data("extra data key:".utf8), using: SymmetricKey(data: sessionKeyK)))
        let extraIV = Data(HMAC<SHA256>.authenticationCode(for: Data("extra data iv:".utf8), using: SymmetricKey(data: sessionKeyK)).prefix(16))
        let decryptedSPD = try Self.aesCBCDecrypt(ciphertext: spdEncrypted, key: extraKey, iv: extraIV)
        let spdDict = try Self.parseApplePlistOrJSON(decryptedSPD)

        guard let adsid = spdDict["adsid"] as? String,
              let idmsToken = spdDict["GsIdmsToken"] as? String,
              let sk = spdDict["sk"] as? Data,
              let cVal = spdDict["c"] as? Data else {
            throw KagiError.unavailable("Decrypted Apple session data is incomplete.")
        }

        let authStatus = (completeResp["Status"] as? [String: Any])?["au"] as? String
        if authStatus == "trustedDeviceSecondaryAuth" || authStatus == "secondaryAuth" {
            let sentSMS = (authStatus == "secondaryAuth")
            try await completeTwoFactorChallenge(
                adsid: adsid,
                idmsToken: idmsToken,
                sentViaSMS: sentSMS,
                anisette: anisette,
                codeProvider: verificationCodeProvider
            )
        }

        // Fetch com.apple.gs.xcode.auth token
        let appKeyName = "com.apple.gs.xcode.auth"
        var checksumInput = Data()
        checksumInput.append(sk)
        checksumInput.append(Data("apptokens".utf8))
        checksumInput.append(Data(adsid.utf8))
        checksumInput.append(Data(appKeyName.utf8))
        let checksum = Data(HMAC<SHA256>.authenticationCode(for: checksumInput, using: SymmetricKey(data: sk)))

        let appTokensReq: [String: Any] = [
            "Header": ["Version": "1.0.1"],
            "Request": [
                "app": [appKeyName],
                "c": cVal,
                "checksum": checksum,
                "cpd": cpd,
                "o": "apptokens",
                "t": idmsToken,
                "u": adsid
            ]
        ]
        let tokensResp = try await sendGrandSlamRequest(url: gsServiceURL, payload: appTokensReq, anisette: anisette)
        guard let encryptedTokens = tokensResp["et"] as? Data else {
            throw KagiError.unavailable("Apple GrandSlam did not issue an Xcode developer token.")
        }
        let tokenKey = Data(HMAC<SHA256>.authenticationCode(for: Data("apptokens".utf8), using: SymmetricKey(data: sk)))
        let decryptedTokens = try Self.aesGCMTokenDecrypt(blob: encryptedTokens, key: tokenKey)
        let tokensDict = try Self.parseApplePlistOrJSON(decryptedTokens)
        guard let tokenGroup = (tokensDict["t"] as? [String: Any])?[appKeyName] as? [String: Any],
              let xcodeToken = tokenGroup["token"] as? String else {
            throw KagiError.unavailable("Missing com.apple.gs.xcode.auth token in decrypted GrandSlam response.")
        }

        return GrandSlamTokens(adsid: adsid, idmsToken: idmsToken, xcodeToken: xcodeToken)
    }

    private func completeTwoFactorChallenge(
        adsid: String,
        idmsToken: String,
        sentViaSMS: Bool,
        anisette: AnisetteHeaderBundle,
        codeProvider: AppleIDVerificationCodeProvider
    ) async throws {
        let identityToken = Data("\(adsid):\(idmsToken)".utf8).base64EncodedString()
        let endpoint = sentViaSMS
            ? "https://gsa.apple.com/auth/verify/phone/securitycode"
            : "https://gsa.apple.com/auth/verify/trusteddevice"
        guard let triggerURL = URL(string: endpoint) else { return }

        var headers = anisette.headers
        headers["User-Agent"] = anisette.userAgent
        headers["X-MMe-Client-Info"] = anisette.clientInfo
        headers["X-Apple-Identity-Token"] = identityToken
        headers["Accept"] = "application/json"

        _ = try? await Self.httpRequest(url: triggerURL, method: "GET", headers: headers)

        guard let rawCode = await codeProvider(sentViaSMS)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawCode.isEmpty else {
            throw KagiError.invalidInput("Two-factor verification was cancelled.")
        }

        let submitEndpoint = sentViaSMS
            ? "https://gsa.apple.com/auth/verify/phone/securitycode"
            : "https://gsa.apple.com/grandslam/GsService2/validate"
        guard let submitURL = URL(string: submitEndpoint) else { return }

        if sentViaSMS {
            headers["Content-Type"] = "application/json"
            let body = try JSONSerialization.data(withJSONObject: ["securityCode": ["code": rawCode], "mode": "sms"])
            let (_, resp) = try await Self.httpRequest(url: submitURL, method: "POST", headers: headers, body: body)
            guard (200..<300).contains(resp.statusCode) else {
                throw KagiError.invalidInput("Incorrect SMS verification code.")
            }
        } else {
            headers["X-Apple-HB-Token"] = Data("\(adsid):\(rawCode)".utf8).base64EncodedString()
            headers["Security-Code"] = rawCode
            let (_, resp) = try await Self.httpRequest(url: submitURL, method: "GET", headers: headers)
            guard (200..<300).contains(resp.statusCode) else {
                throw KagiError.invalidInput("Incorrect two-factor verification code.")
            }
        }
    }

    private func sendGrandSlamRequest(
        url: URL,
        payload: [String: Any],
        anisette: AnisetteHeaderBundle
    ) async throws -> [String: Any] {
        let body = try PropertyListSerialization.data(fromPropertyList: payload, format: .xml, options: 0)
        var headers = anisette.headers
        headers["Content-Type"] = "text/x-xml-plist"
        headers["Accept"] = "text/x-xml-plist"
        headers["User-Agent"] = anisette.userAgent
        headers["X-MMe-Client-Info"] = anisette.clientInfo
        let (data, response) = try await Self.httpRequest(url: url, method: "POST", headers: headers, body: body)
        let parsed = try Self.parseApplePlistOrJSON(data)
        let resp = (parsed["Response"] as? [String: Any]) ?? parsed
        if let status = resp["Status"] as? [String: Any],
           let ec = (status["ec"] as? NSNumber)?.intValue,
           ec != 0 {
            let em = (status["em"] as? String) ?? "Apple authentication error"
            if ec == -22406 || ec == -20101 {
                throw KagiError.invalidInput("Incorrect Apple ID email or password.")
            }
            throw KagiError.unavailable("\(em) (\(ec))")
        }
        if response.statusCode >= 500 {
            throw KagiError.unavailable("Apple authentication service returned HTTP \(response.statusCode).")
        }
        return resp
    }

    // MARK: - Low-Level Crypto & Network Utilities

    private static func inspectMainAppInfoPlist(inIPA archiveURL: URL) throws -> [String: Any] {
        let entries = try ZipArchiveService.readEntries(from: Data(contentsOf: archiveURL))
        guard let infoEntry = entries.first(where: { entry in
            let parts = entry.path.split(separator: "/")
            return parts.count == 3 && parts[0] == "Payload" && parts[1].lowercased().hasSuffix(".app") && parts[2] == "Info.plist"
        }), let plist = try PropertyListSerialization.propertyList(from: infoEntry.data, format: nil) as? [String: Any] else {
            throw KagiError.invalidInput("Unable to locate Payload/*.app/Info.plist in archive.")
        }
        return plist
    }

    private static func httpRequest(
        url: URL,
        method: String,
        headers: [String: String] = [:],
        body: Data? = nil
    ) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 25
        request.httpBody = body
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        let config = URLSessionConfiguration.ephemeral
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let httpResp = response as? HTTPURLResponse else {
            throw KagiError.unavailable("Invalid HTTP response from server.")
        }
        return (data, httpResp)
    }

    private static func parseApplePlistOrJSON(_ data: Data) throws -> [String: Any] {
        let trimmedText = String(decoding: data.prefix(64), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        var candidateData = data
        if trimmedText.hasPrefix("<dict") {
            var wrapped = Data("<?xml version=\"1.0\" encoding=\"UTF-8\"?><plist version=\"1.0\">".utf8)
            wrapped.append(data)
            wrapped.append(Data("</plist>".utf8))
            candidateData = wrapped
        }
        if let plist = (try? PropertyListSerialization.propertyList(from: candidateData, format: nil)) as? [String: Any] {
            return plist
        }
        if let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            return json
        }
        throw KagiError.unavailable("Received an unreadable response payload from Apple.")
    }

    private static func pbkdf2SHA256(password: Data, salt: Data, iterations: Int, keyLength: Int) throws -> Data {
        var derived = Data(count: keyLength)
        let status: Int32 = derived.withUnsafeMutableBytes { derivedBuf in
            password.withUnsafeBytes { passBuf in
                salt.withUnsafeBytes { saltBuf in
                    guard let outPtr = derivedBuf.bindMemory(to: UInt8.self).baseAddress,
                          let passPtr = passBuf.bindMemory(to: Int8.self).baseAddress,
                          let saltPtr = saltBuf.bindMemory(to: UInt8.self).baseAddress else {
                        return -1
                    }
                    return CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        passPtr,
                        password.count,
                        saltPtr,
                        salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                        UInt32(max(1, iterations)),
                        outPtr,
                        keyLength
                    )
                }
            }
        }
        guard status == kCCSuccess else {
            throw KagiError.unavailable("PBKDF2-SHA256 key derivation failed.")
        }
        return derived
    }

    private static func aesCBCDecrypt(ciphertext: Data, key: Data, iv: Data) throws -> Data {
        var outLength = 0
        var buffer = Data(count: ciphertext.count + kCCBlockSizeAES128)
        let bufferCapacity = buffer.count
        let status: CCCryptorStatus = buffer.withUnsafeMutableBytes { outBuf in
            ciphertext.withUnsafeBytes { inBuf in
                key.withUnsafeBytes { keyBuf in
                    iv.withUnsafeBytes { ivBuf in
                        CCCrypt(
                            CCOperation(kCCDecrypt),
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionPKCS7Padding),
                            keyBuf.baseAddress,
                            key.count,
                            ivBuf.baseAddress,
                            inBuf.baseAddress,
                            ciphertext.count,
                            outBuf.baseAddress,
                            bufferCapacity,
                            &outLength
                        )
                    }
                }
            }
        }
        guard status == kCCSuccess else {
            throw KagiError.unavailable("Failed to decrypt GrandSlam session payload.")
        }
        buffer.count = outLength
        return buffer
    }

    private static func aesGCMTokenDecrypt(blob: Data, key: Data) throws -> Data {
        let bytes = [UInt8](blob)
        guard bytes.count > 3 + 16 + 16 else {
            throw KagiError.unavailable("Encrypted GrandSlam app token is truncated.")
        }
        let aad = Data(bytes[0..<3])
        let nonceBytes = Data(bytes[3..<19])
        let ciphertext = Data(bytes[19..<(bytes.count - 16)])
        let tag = Data(bytes[(bytes.count - 16)...])
        let nonce = try AES.GCM.Nonce(data: nonceBytes)
        let sealedBox = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag)
        return try AES.GCM.open(sealedBox, using: SymmetricKey(data: key), authenticating: aad)
    }

    private static func readBIOData(_ bio: OpaquePointer) -> Data {
        var ptr: UnsafeMutableRawPointer?
        let length = BIO_ctrl(bio, BIO_CTRL_INFO, 0, &ptr)
        guard length > 0, let validPtr = ptr else { return Data() }
        return Data(bytes: validPtr, count: Int(length))
    }

    private static func bnToPaddedData(_ bn: OpaquePointer, length: Int) -> Data {
        let numBytes = Int((BN_num_bits(bn) + 7) / 8)
        var raw = Data(count: max(numBytes, 1))
        _ = raw.withUnsafeMutableBytes { buf -> Int32 in
            guard let base = buf.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return BN_bn2bin(bn, base)
        }
        raw.count = numBytes
        if raw.count >= length {
            return raw.suffix(length)
        }
        var padded = Data(repeating: 0, count: length - raw.count)
        padded.append(raw)
        return padded
    }

    private static func dataToBN(_ data: Data) -> OpaquePointer? {
        data.withUnsafeBytes { buf in
            guard let base = buf.bindMemory(to: UInt8.self).baseAddress else { return nil }
            return BN_bin2bn(base, Int32(data.count), nil)
        }
    }

    private static func randomBytes(count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        for idx in 0..<count {
            bytes[idx] = UInt8.random(in: 0...255)
        }
        return Data(bytes)
    }

    private static func uuidString(from16Bytes data: Data) -> String {
        let b = [UInt8](data)
        guard b.count >= 16 else { return UUID().uuidString }
        return UUID(uuid: (
            b[0], b[1], b[2], b[3],
            b[4], b[5], b[6], b[7],
            b[8], b[9], b[10], b[11],
            b[12], b[13], b[14], b[15]
        )).uuidString
    }

    private static func sendWSJSON(_ dict: [String: String], to task: URLSessionWebSocketTask) async throws {
        let data = try JSONSerialization.data(withJSONObject: dict)
        guard let text = String(data: data, encoding: .utf8) else {
            throw KagiError.invalidInput("Unable to serialize WebSocket JSON frame.")
        }
        try await task.send(.string(text))
    }

    private static func receiveWSJSON(from task: URLSessionWebSocketTask) async throws -> [String: Any] {
        let msg = try await task.receive()
        let data: Data
        switch msg {
        case .string(let str):
            data = Data(str.utf8)
        case .data(let raw):
            data = raw
        @unknown default:
            data = Data()
        }
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw KagiError.unavailable("Received malformed JSON from Anisette WebSocket.")
        }
        return json
    }
}
