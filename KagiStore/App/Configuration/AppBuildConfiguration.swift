//
//  AppBuildConfiguration.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Version, build, and build-time feature flags for the running
/// binary. Runtime preferences stay in `StoreConfiguration`; this
/// type only reports what the bundle ships with.
struct AppBuildConfiguration: Equatable {
    let version: String
    let build: String
    let featureFlags: [String: Bool]

    static let flagsResource = "FeatureFlags"

    func flag(_ name: String, default defaultValue: Bool = false) -> Bool {
        featureFlags[name] ?? defaultValue
    }

    /// Reads version metadata and `FeatureFlags.plist` from a bundle.
    static func load(bundle: Bundle = .main) -> AppBuildConfiguration {
        let info = bundle.infoDictionary ?? [:]
        let flagsData = bundle.url(
            forResource: flagsResource, withExtension: "plist"
        )
        .flatMap { try? Data(contentsOf: $0) }
        return AppBuildConfiguration(
            version: info["CFBundleShortVersionString"] as? String ?? "0",
            build: info["CFBundleVersion"] as? String ?? "0",
            featureFlags: flags(from: flagsData))
    }

    /// Parses the flag plist; malformed data yields no flags rather
    /// than a crash at startup.
    static func flags(from data: Data?) -> [String: Bool] {
        guard let data,
            let plist = try? PropertyListSerialization.propertyList(
                from: data, options: [], format: nil),
            let dict = plist as? [String: Bool]
        else {
            return [:]
        }
        return dict
    }
}
