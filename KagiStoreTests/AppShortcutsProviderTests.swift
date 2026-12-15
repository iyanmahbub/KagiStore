// Copyright (c) KagiStore. All rights reserved.

import Foundation
import XCTest
import KagiStore

@available(iOS 17.0, *)
final class AppShortcutsProviderTests: XCTestCase {
    func testProviderDoesNotRegisterMoreThanTenShortcuts() {
        XCTAssertLessThanOrEqual(KagiAppIntents.appShortcuts.count, 10)
    }

    func testEveryRegisteredPhraseUsesApplicationNameAndRemainingIntentsStayAvailable() throws {
        let sourceURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("KagiStore/App/Intents/KagiAppIntents.swift")
        let source = try String(contentsOf: sourceURL, encoding: .utf8)
        let providerSource = try XCTUnwrap(source.components(separatedBy: "public struct KagiAppIntents").last)
        let expression = try NSRegularExpression(pattern: #"phrases:\s*\[(.*?)\]"#, options: [.dotMatchesLineSeparators])
        let sourceRange = NSRange(providerSource.startIndex..<providerSource.endIndex, in: providerSource)
        let phraseBlocks = expression.matches(in: providerSource, range: sourceRange).compactMap { match in
            Range(match.range(at: 1), in: providerSource).map { String(providerSource[$0]) }
        }

        XCTAssertEqual(phraseBlocks.count, KagiAppIntents.appShortcuts.count)
        XCTAssertFalse(phraseBlocks.isEmpty)
        for phraseBlock in phraseBlocks {
            XCTAssertTrue(phraseBlock.contains(#"\(.applicationName)"#), phraseBlock)
            XCTAssertFalse(phraseBlock.contains(#"\\(.applicationName)"#), phraseBlock)
        }
        XCTAssertTrue(source.contains("public struct ListCertificateHealthIntent"))
        XCTAssertTrue(source.contains("public struct ImportPairingFileIntent"))
    }
}
