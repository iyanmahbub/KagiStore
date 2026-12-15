// Copyright (c) KagiStore. All rights reserved.

import XCTest
@testable import KagiStoreNetwork

final class GitHubUpdateResolverTests: XCTestCase {
    func testReleaseAssetWildcardMatchesVersionedNamesCaseInsensitively() {
        XCTAssertTrue(GitHubAssetNameMatcher.matches("Sample-App-2.4.1.ipa", pattern: "sample-app-*.IPA"))
        XCTAssertTrue(GitHubAssetNameMatcher.matches("build-42-arm64.ipa", pattern: "build-??-*.ipa"))
        XCTAssertFalse(GitHubAssetNameMatcher.matches("Sample-App-2.4.1.zip", pattern: "sample-app-*.ipa"))
        XCTAssertFalse(GitHubAssetNameMatcher.matches("release.ipa", pattern: "release-*.ipa"))
        XCTAssertTrue(GitHubAssetNameMatcher.matches("", pattern: ""))
        XCTAssertFalse(GitHubAssetNameMatcher.matches("asset.ipa", pattern: ""))
    }

    func testActionsRunsAdvanceBaselineWhenMarketingVersionIsIdentical() {
        XCTAssertTrue(GitHubBuildBaseline.isCandidateNewer(
            installedVersion: "4.2.0",
            installedIdentifier: "actions:run:120:artifact:900",
            candidateVersion: "4.2.0",
            candidateIdentifier: "actions:run:121:artifact:890"
        ))
        XCTAssertFalse(GitHubBuildBaseline.isCandidateNewer(
            installedVersion: "4.2.0",
            installedIdentifier: "actions:run:121:artifact:890",
            candidateVersion: "4.2.0",
            candidateIdentifier: "actions:run:120:artifact:901"
        ))
        XCTAssertFalse(GitHubBuildBaseline.isCandidateNewer(
            installedVersion: "4.2.0",
            installedIdentifier: "actions:run:121:artifact:890",
            candidateVersion: "4.2.0",
            candidateIdentifier: "actions:run:121:artifact:890"
        ))
    }
}
