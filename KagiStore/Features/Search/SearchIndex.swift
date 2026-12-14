// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Storage

/// Builds ranked local matches while keeping the SwiftUI screen focused on navigation.
struct SearchIndex {
    let sources: [StoredRepoSource]
    let cachedApps: [StoredDiscoverApp]
    let libraryApps: [StoredLibraryApp]
    let tweaks: [StoredTweak]
    let certificates: [StoredCertificate]
    let accounts: [StoredAppleIDAccount]
    let query: String
    let scope: SearchFeature.Scope

    var results: [SearchFeature.Result] {
        allResults
            .filter(matchesScope)
            .sorted { lhs, rhs in
                let titleOrder = lhs.title.localizedStandardCompare(rhs.title)
                if titleOrder != .orderedSame { return titleOrder == .orderedAscending }
                return lhs.kind.rawValue < rhs.kind.rawValue
            }
    }

    private var allResults: [SearchFeature.Result] {
        guard !query.isEmpty else { return [] }
        return catalogResults + libraryResults + tweakResults + sourceResults + certificateResults + accountResults
            + settingsResults
    }

    private var catalogResults: [SearchFeature.Result] {
        Dictionary(grouping: cachedApps, by: { $0.bundleIdentifier.lowercased() })
            .compactMap { bundleID, versions in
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
        libraryApps.compactMap { app in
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
        tweaks.compactMap { tweak in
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
        sources.compactMap { source in
            let health = SourceHealthState(source: source)
            guard matches(source.name)
                    || matches("Repository source")
                    || matches(source.url.host ?? "")
                    || matches(source.url.absoluteString)
                    || matches(health.title)
                    || matches(health.detail) else { return nil }
            return SearchFeature.Result(
                id: "repository-\(source.id.uuidString)",
                kind: .repository,
                title: source.name,
                subtitle: "\(source.url.host ?? source.url.absoluteString) · \(health.title)",
                context: source.id.uuidString
            )
        }
    }

    private var certificateResults: [SearchFeature.Result] {
        certificates.compactMap { certificate in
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
        accounts.compactMap { account in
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
        SettingsGroup.allCases.compactMap { group in
            guard group.matches(query) else { return nil }
            return SearchFeature.Result(
                id: "setting-\(group.rawValue)",
                kind: .setting,
                title: group.title,
                subtitle: group.subtitle,
                context: group.rawValue
            )
        }
    }

    private func matchesScope(_ result: SearchFeature.Result) -> Bool {
        switch scope {
        case .all: return true
        case .storeApps: return result.kind == .catalogApp || result.kind == .repository
        case .library: return result.kind == .libraryApp
        case .tweaks: return result.kind == .tweak
        case .news: return result.kind == .news
        case .identities: return result.kind == .certificate || result.kind == .account
        case .settings: return result.kind == .setting
        }
    }

    private func matches(_ value: String) -> Bool {
        value.localizedCaseInsensitiveContains(query)
    }
}
