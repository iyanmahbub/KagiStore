// Copyright (c) KagiStore. All rights reserved.

import Foundation
import XCTest
@testable import Signing

final class AnisetteServerManifestTests: XCTestCase {
    func testAutoSelectionPrefersFreshVerifiedManifestRanking() async throws {
        let manifest = try JSONSerialization.data(withJSONObject: [
            "schemaVersion": 1,
            "service": "Mac Anisette v3",
            "lastCheckedUtc": ISO8601DateFormatter().string(from: .now),
            "servers": [
                [
                    "rank": 1,
                    "url": AnisetteServerCatalog.jkcoxsonURLString,
                    "protocolVersion": "v3",
                    "latencyMs": 24
                ],
                [
                    "rank": 2,
                    "url": AnisetteServerCatalog.defaultURLString,
                    "protocolVersion": "v3",
                    "latencyMs": 51
                ],
                [
                    "rank": 1,
                    "url": "https://untrusted.example.test",
                    "protocolVersion": "v3",
                    "latencyMs": 1
                ]
            ]
        ])
        let manifestURL = try XCTUnwrap(URL(string: "https://example.test/anisette-servers.json"))
        let generator = AnisetteGenerator(
            transport: { request in
                guard let url = request.url,
                      let response = HTTPURLResponse(
                          url: url,
                          statusCode: 200,
                          httpVersion: nil,
                          headerFields: nil
                      ) else {
                    throw URLError(.badURL)
                }
                guard url == manifestURL else {
                    guard url.path == "/v3/client_info",
                          url.host == URL(string: AnisetteServerCatalog.jkcoxsonURLString)?.host
                            || url.host == URL(string: AnisetteServerCatalog.defaultURLString)?.host else {
                        throw URLError(.badServerResponse)
                    }
                    if url.host == URL(string: AnisetteServerCatalog.defaultURLString)?.host {
                        try await Task.sleep(for: .milliseconds(20))
                    }
                    return (
                        Data("{\"client_info\":\"verified-client\",\"user_agent\":\"verified-agent\"}".utf8),
                        response
                    )
                }
                return (manifest, response)
            },
            manifestURL: manifestURL
        )

        let candidates = await generator.rankedServerCandidates(forSelection: "auto")

        XCTAssertEqual(candidates.prefix(2).map(\.absoluteString), [
            AnisetteServerCatalog.jkcoxsonURLString,
            AnisetteServerCatalog.defaultURLString
        ])
    }
}
