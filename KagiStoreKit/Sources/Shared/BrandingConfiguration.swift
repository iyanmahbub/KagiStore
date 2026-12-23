//
//  BrandingConfiguration.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Runtime identity values expanded from the repository branding manifest.
public enum BrandingConfiguration {
    public static let urlSchemeInfoKey = "KagiURLScheme"
    public static let applicationGroupInfoKey = "KagiApplicationGroupIdentifier"
    public static let credentialServiceInfoKey = "KagiCredentialServiceIdentifier"
    public static let repositoryURLInfoKey = "KagiRepositoryURL"
    public static let bundleIdentifierInfoKey = "KagiBundleIdentifier"

    public static var urlScheme: String? {
        value(forInfoKey: urlSchemeInfoKey)
    }

    public static var applicationGroupIdentifier: String? {
        value(forInfoKey: applicationGroupInfoKey)
    }

    public static var credentialServiceIdentifier: String? {
        value(forInfoKey: credentialServiceInfoKey)
    }

    public static var repositoryURL: String? {
        value(forInfoKey: repositoryURLInfoKey)
    }

    public static var bundleIdentifier: String? {
        value(forInfoKey: bundleIdentifierInfoKey)
    }

    private static func value(forInfoKey key: String) -> String? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: key) as? String else {
            return nil
        }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("$(") else { return nil }
        return trimmed
    }
}
