// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Metadata extracted from a DER-encoded X.509 certificate.
public struct X509CertificateSummary: Equatable, Hashable, Sendable {
    public var commonName: String
    public var organization: String?
    public var organizationalUnit: String?
    public var issuerCommonName: String
    public var issuerOrganizationalUnit: String?
    public var serialNumberHex: String
    public var notBefore: Date?
    public var notAfter: Date?
    public var ocspResponderURL: URL?
    public var caIssuersURL: URL?
    public var subjectDER: Data
    public var publicKeyBits: Data
    public var serialNumberDERPayload: Data

    public init(
        commonName: String,
        organization: String? = nil,
        organizationalUnit: String? = nil,
        issuerCommonName: String,
        issuerOrganizationalUnit: String? = nil,
        serialNumberHex: String,
        notBefore: Date? = nil,
        notAfter: Date? = nil,
        ocspResponderURL: URL? = nil,
        caIssuersURL: URL? = nil,
        subjectDER: Data,
        publicKeyBits: Data,
        serialNumberDERPayload: Data
    ) {
        self.commonName = commonName
        self.organization = organization
        self.organizationalUnit = organizationalUnit
        self.issuerCommonName = issuerCommonName
        self.issuerOrganizationalUnit = issuerOrganizationalUnit
        self.serialNumberHex = serialNumberHex
        self.notBefore = notBefore
        self.notAfter = notAfter
        self.ocspResponderURL = ocspResponderURL
        self.caIssuersURL = caIssuersURL
        self.subjectDER = subjectDER
        self.publicKeyBits = publicKeyBits
        self.serialNumberDERPayload = serialNumberDERPayload
    }
}

/// Network transport abstraction so OCSP revocation checks can be tested deterministically.
public protocol OCSPTransporting: Sendable {
    func send(request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

/// Default `URLSession`-backed OCSP HTTP client.
public struct URLSessionOCSPTransport: OCSPTransporting {
    public init() {}

    public func send(request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 20
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        return (data, httpResponse)
    }
}
