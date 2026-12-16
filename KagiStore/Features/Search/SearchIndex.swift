// Copyright (c) KagiStore. All rights reserved.

import Foundation

struct SearchCatalogSnapshot: Sendable {
    let name: String
    let bundleIdentifier: String
    let version: String
    let updatedAt: Date
    let sourceID: UUID
}

struct SearchLibrarySnapshot: Sendable {
    let id: UUID
    let name: String
    let bundleIdentifier: String
    let version: String
    let originKind: String
}

struct SearchTweakSnapshot: Sendable {
    let id: UUID
    let name: String
    let kindRaw: String
    let dependencies: [String]
    let architectures: [String]
}

struct SearchSourceSnapshot: Sendable {
    let id: UUID
    let name: String
    let url: URL
    let healthTitle: String
    let healthDetail: String
}

struct SearchCertificateSnapshot: Sendable {
    let id: UUID
    let name: String
    let teamName: String?
    let teamIdentifier: String?
    let serialNumberHex: String?
    let ocspStatusRaw: String
    let entitlementKeys: [String]
    let expirationDate: Date?
}

struct SearchAccountSnapshot: Sendable {
    let id: UUID
    let appleIDEmail: String
    let teamName: String
    let teamIdentifier: String
    let maxWeeklyAppIDs: Int
    let registeredAppIDCount: Int
}

struct SearchIndexSnapshot: Sendable {
    let sources: [SearchSourceSnapshot]
    let cachedApps: [SearchCatalogSnapshot]
    let libraryApps: [SearchLibrarySnapshot]
    let tweaks: [SearchTweakSnapshot]
    let certificates: [SearchCertificateSnapshot]
    let accounts: [SearchAccountSnapshot]
    let query: String
    let scope: SearchFeature.Scope
}

/// Builds ranked local matches from an immutable snapshot so filtering and sorting stay off-main.
struct SearchIndex {
    let snapshot: SearchIndexSnapshot

    var results: [SearchFeature.Result] {
        guard !Task.isCancelled else { return [] }
        return allResults
            .filter(matchesScope)
            .sorted { lhs, rhs in
                let titleOrder = lhs.title.localizedStandardCompare(rhs.title)
                if titleOrder != .orderedSame { return titleOrder == .orderedAscending }
                return lhs.kind.rawValue < rhs.kind.rawValue
            }
    }

    private var allResults: [SearchFeature.Result] {
        guard !snapshot.query.isEmpty else { return [] }
        return catalogResults + libraryResults + tweakResults + sourceResults + certificateResults + accountResults
            + settingsResults
    }

    private var catalogResults: [SearchFeature.Result] {
        Dictionary(grouping: snapshot.cachedApps, by: { $0.bundleIdentifier.lowercased() })
            .compactMap { bundleID, versions in
                guard !Task.isCancelled else { return nil }
                let latest = versions.max { $0.updatedAt < $1.updatedAt } ?? versions[0]
                guard matches(latest.name)
                        || matches(bundleID)
                        || versions.contains(where: { matches($0.version) }) else {
                    return nil
                }
                let sourceCount = Set(versions.map(\.sourceID)).count
                let sourceLabel = sourceCount == 1 ? "source" : "sources"
                return SearchFeature.Result(
                    id: "catalog-\(bundleID)",
                    kind: .catalogApp,
                    title: latest.name,
                    subtitle: "\(bundleID) · Available from \(sourceCount) \(sourceLabel)",
                    bundleIdentifier: bundleID,
                    version: latest.version
                )
            }
    }

    private var libraryResults: [SearchFeature.Result] {
        snapshot.libraryApps.compactMap { app in
            guard !Task.isCancelled else { return nil }
            guard matches(app.name) || matches(app.bundleIdentifier) else { return nil }
            return SearchFeature.Result(
                id: "library-\(app.id.uuidString)",
                kind: .libraryApp,
                title: app.name,
                subtitle: "\(app.bundleIdentifier) · \(app.originKind)",
                bundleIdentifier: app.bundleIdentifier,
                version: app.version
            )
        }
    }

    private var tweakResults: [SearchFeature.Result] {
        snapshot.tweaks.compactMap { tweak in
            guard !Task.isCancelled else { return nil }
            guard matches(tweak.name)
                    || matches(tweak.kindRaw)
                    || tweak.dependencies.contains(where: matches) else { return nil }
            return SearchFeature.Result(
                id: "tweak-\(tweak.id.uuidString)",
                kind: .tweak,
                title: tweak.name,
                subtitle: tweak.kindRaw.capitalized,
                version: tweak.architectures.joined(separator: ", ")
            )
        }
    }

    private var sourceResults: [SearchFeature.Result] {
        snapshot.sources.compactMap { source in
            guard !Task.isCancelled else { return nil }
            guard matches(source.name)
                    || matches("Repository source")
                    || matches(source.url.host ?? "")
                    || matches(source.url.absoluteString)
                    || matches(source.healthTitle)
                    || matches(source.healthDetail) else { return nil }
            return SearchFeature.Result(
                id: "repository-\(source.id.uuidString)",
                kind: .repository,
                title: source.name,
                subtitle: "\(source.url.host ?? source.url.absoluteString) · \(source.healthTitle)",
                context: source.id.uuidString
            )
        }
    }

    private var certificateResults: [SearchFeature.Result] {
        snapshot.certificates.compactMap { certificate in
            guard !Task.isCancelled else { return nil }
            guard matches(certificate.name)
                    || matches("Developer certificate")
                    || matches(certificate.teamName ?? "")
                    || matches(certificate.teamIdentifier ?? "")
                    || matches(certificate.serialNumberHex ?? "")
                    || matches("OCSP health")
                    || matches(certificate.ocspStatusRaw)
                    || matches(certificate.entitlementKeys.joined(separator: " ")) else { return nil }
            let expiry = certificate.expirationDate?.formatted(date: .abbreviated, time: .omitted) ?? "Expiry unknown"
            return SearchFeature.Result(
                id: "certificate-\(certificate.id.uuidString)",
                kind: .certificate,
                title: certificate.name,
                subtitle: "\(certificate.teamName ?? "Developer identity") · \(certificate.ocspStatusRaw)",
                version: expiry,
                context: certificate.id.uuidString
            )
        }
    }

    private var accountResults: [SearchFeature.Result] {
        snapshot.accounts.compactMap { account in
            guard !Task.isCancelled else { return nil }
            guard matches(account.appleIDEmail)
                    || matches(account.teamName)
                    || matches(account.teamIdentifier)
                    || matches("Free Apple ID quota") else { return nil }
            let remaining = max(0, account.maxWeeklyAppIDs - account.registeredAppIDCount)
            return SearchFeature.Result(
                id: "account-\(account.id.uuidString)",
                kind: .account,
                title: account.appleIDEmail,
                subtitle: "\(account.teamName) · Free Apple ID",
                version: "\(remaining) left",
                context: account.id.uuidString
            )
        }
    }

    private var settingsResults: [SearchFeature.Result] {
        SettingsSearchIndex.search(snapshot.query).map { entry in
            SearchFeature.Result(
                id: "setting-\(entry.id)",
                kind: .setting,
                title: entry.title,
                subtitle: entry.detail,
                context: entry.group.rawValue
            )
        }
    }

    private func matchesScope(_ result: SearchFeature.Result) -> Bool {
        switch snapshot.scope {
        case .all: true
        case .storeApps: result.kind == .catalogApp || result.kind == .repository
        case .library: result.kind == .libraryApp
        case .tweaks: result.kind == .tweak
        case .news: result.kind == .news
        case .identities: result.kind == .certificate || result.kind == .account
        case .settings: result.kind == .setting
        }
    }

    private func matches(_ value: String) -> Bool {
        value.localizedCaseInsensitiveContains(snapshot.query)
    }
}
