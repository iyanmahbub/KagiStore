// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Storage
import SwiftData

/// Deterministic offline data installed only for launches carrying the UI-test argument.
enum UITestFixtures {
    static func resetPreferences() {
        guard let bundleIdentifier = Bundle.main.bundleIdentifier else { return }
        UserDefaults.standard.removePersistentDomain(forName: bundleIdentifier)
        UserDefaults.standard.set(false, forKey: DiagnosticPreferences.liveInstallConsoleKey)
        UserDefaults.standard.set(false, forKey: "navigationHapticsEnabled")
        UserDefaults.standard.set(false, forKey: "buttonHapticsEnabled")
        UserDefaults.standard.set(false, forKey: "completionHapticsEnabled")
        UserDefaults.standard.set(false, forKey: "errorHapticsEnabled")
    }

    @MainActor
    static func status(in context: ModelContext) -> String {
        let sources = (try? context.fetch(FetchDescriptor<StoredRepoSource>()).count) ?? -1
        let discoverApps = (try? context.fetch(FetchDescriptor<StoredDiscoverApp>()).count) ?? -1
        let libraryApps = (try? context.fetch(FetchDescriptor<StoredLibraryApp>()).count) ?? -1
        let certificates = (try? context.fetch(FetchDescriptor<StoredCertificate>()).count) ?? -1
        return "UI Test Fixtures Ready \(sources)/\(discoverApps)/\(libraryApps)/\(certificates)"
    }

    @MainActor
    static func seed(_ context: ModelContext) throws {
        let sourceID = UUID(uuidString: "C2FC0B4E-7549-49C3-992E-30BDF770A601") ?? UUID()
        let discoverID = UUID(uuidString: "90B847C5-EF51-4880-842A-615B27F9AFB1") ?? UUID()
        let libraryID = UUID(uuidString: "62E30475-753D-4C3B-BF53-2D529276EA12") ?? UUID()
        let certificateID = UUID(uuidString: "3DF16AE5-4C9E-4E1C-BF71-5A3F0164AA6A") ?? UUID()
        let sourceURL = URL(string: "https://self-test.invalid/repository.json")
            ?? URL(fileURLWithPath: "/self-test/repository.json")
        let sources = try context.fetch(FetchDescriptor<StoredRepoSource>())
        let discoverApps = try context.fetch(FetchDescriptor<StoredDiscoverApp>())
        let libraryApps = try context.fetch(FetchDescriptor<StoredLibraryApp>())
        let certificates = try context.fetch(FetchDescriptor<StoredCertificate>())

        if !sources.contains(where: { $0.id == sourceID }) {
            context.insert(StoredRepoSource(
                id: sourceID,
                name: "Offline Test Source",
                url: sourceURL,
                isFavorite: true,
                isVerifiedOfficial: false
            ))
        }
        if !discoverApps.contains(where: { $0.id == discoverID }) {
            context.insert(StoredDiscoverApp(
                id: discoverID,
                name: "Fixture App",
                bundleIdentifier: "com.kagistore.fixture",
                version: "1.0.0",
                downloadURL: URL(string: "https://self-test.invalid/Fixture.ipa"),
                sourceID: sourceID,
                subtitle: "Offline UI test listing",
                developerName: "KagiStore Tests",
                appDescription: "A deterministic listing for offline navigation and detail checks.",
                minimumOSVersion: "17.0",
                category: "Utilities"
            ))
        }
        if !libraryApps.contains(where: { $0.id == libraryID }) {
            context.insert(StoredLibraryApp(
                id: libraryID,
                name: "Library Fixture",
                bundleIdentifier: "com.kagistore.libraryfixture",
                version: "2.0",
                originKind: "imported",
                minimumOSVersion: "17.0"
            ))
        }
        if !certificates.contains(where: { $0.id == certificateID }) {
            context.insert(StoredCertificate(
                id: certificateID,
                name: "UI Test Identity",
                expirationDate: .now.addingTimeInterval(86_400 * 30),
                teamName: "Offline Fixture",
                teamIdentifier: "KAGITEST01",
                ocspStatusRaw: "unknown"
            ))
        }
        try context.save()
    }
}
