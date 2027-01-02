//
//  ProvisioningApplicationIdentifier.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Foundation

/// A parsed application-identifier grant from a provisioning profile.
struct ProvisioningApplicationIdentifier: Sendable {
    private enum Scope: Sendable {
        case exact(String)
        case unrestricted
        case descendants(of: [String])
    }

    private let scope: Scope

    init?(rawValue: String, appIDPrefix: String) {
        guard !rawValue.isEmpty, !appIDPrefix.isEmpty else { return nil }
        let prefix = appIDPrefix + "."
        guard rawValue.hasPrefix(prefix) else { return nil }

        let grant = String(rawValue.dropFirst(prefix.count))
        guard !grant.isEmpty else { return nil }
        if grant == "*" {
            scope = .unrestricted
            return
        }
        if grant.hasSuffix(".*") {
            let namespace = String(grant.dropLast(2))
            let components = namespace.split(separator: ".", omittingEmptySubsequences: false)
            guard Self.isValidIdentifier(components), !components.isEmpty else { return nil }
            scope = .descendants(of: components.map(String.init))
            return
        }
        let components = grant.split(separator: ".", omittingEmptySubsequences: false)
        guard Self.isValidIdentifier(components), !components.isEmpty else { return nil }
        scope = .exact(grant)
    }

    func covers(_ bundleIdentifier: String) -> Bool {
        let components = bundleIdentifier.split(separator: ".", omittingEmptySubsequences: false)
        guard Self.isValidIdentifier(components), !components.isEmpty else { return false }
        switch scope {
        case .exact(let identifier):
            return identifier == bundleIdentifier
        case .unrestricted:
            return true
        case .descendants(let namespace):
            guard components.count > namespace.count else { return false }
            return zip(namespace, components).allSatisfy { pair in pair.0 == String(pair.1) }
        }
    }

    private static func isValidIdentifier(_ components: [Substring]) -> Bool {
        components.allSatisfy { component in
            !component.isEmpty
                && component.utf8.allSatisfy { byte in
                    (byte >= 65 && byte <= 90)
                        || (byte >= 97 && byte <= 122)
                        || (byte >= 48 && byte <= 57)
                        || byte == 45
                }
        }
    }
}
