//
//  TweakVaultStore.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// A tweak the user has imported, before it is injected into anything.
public struct TweakPackage: Codable, Sendable, Equatable, Hashable, Identifiable {
    public enum Kind: String, Codable, Sendable, Equatable, CaseIterable {
        case deb
        case dylib
        case framework
        case bundle
        case appex

        /// The extension a payload of this kind carries.
        public var fileExtension: String { rawValue }

        public static func inferred(fromFileName name: String) -> Kind? {
            Kind(rawValue: (name as NSString).pathExtension.lowercased())
        }
    }

    public let id: UUID
    public var name: String
    public var version: String?
    public let kind: Kind
    /// Where the payload sits in the workspace.
    public var payloadPath: String
    /// Whether the user has enabled it for injection.
    public var isEnabled: Bool
    /// Whether this payload *is* ElleKit rather than merely needing it.
    public var isElleKit: Bool
    /// Architectures the payload was built for, when known.
    public var architectures: [String]

    public init(
        id: UUID = UUID(), name: String, version: String? = nil, kind: Kind,
        payloadPath: String, isEnabled: Bool = true, isElleKit: Bool = false,
        architectures: [String] = []
    ) {
        self.id = id
        self.name = name
        self.version = version
        self.kind = kind
        self.payloadPath = payloadPath
        self.isEnabled = isEnabled
        self.isElleKit = isElleKit
        self.architectures = architectures
    }

    /// A `.dylib`, `.framework`, `.bundle` or `.appex` needs the injection
    /// runtime; a `.deb` carries its own dependency list and is handled by the
    /// package installer instead.
    public var requiresRuntime: Bool {
        !isElleKit && kind != .deb
    }
}

/// The ordered set of tweaks the user keeps, with enable state.
public struct TweakVault: Codable, Sendable, Equatable {
    public private(set) var packages: [TweakPackage]

    public init(packages: [TweakPackage] = []) {
        self.packages = packages
    }

    public var enabled: [TweakPackage] { packages.filter(\.isEnabled) }

    public var hasRuntime: Bool { packages.contains { $0.isElleKit && $0.isEnabled } }

    public mutating func add(_ package: TweakPackage) {
        if let index = packages.firstIndex(where: { $0.id == package.id }) {
            packages[index] = package
        } else {
            packages.append(package)
        }
    }

    public mutating func remove(id: UUID) {
        packages.removeAll { $0.id == id }
    }

    public mutating func setEnabled(_ enabled: Bool, for id: UUID) {
        guard let index = packages.firstIndex(where: { $0.id == id }) else { return }
        packages[index].isEnabled = enabled
    }

    /// Drag reorder, clamped like the source list.
    public mutating func move(from source: Int, to destination: Int) {
        guard packages.indices.contains(source) else { return }
        let clamped = min(max(0, destination), packages.count - 1)
        guard clamped != source else { return }
        let package = packages.remove(at: source)
        packages.insert(package, at: clamped)
    }
}

/// What injecting the vault into one app requires, and what is missing.
public struct TweakInjectionPlan: Sendable, Equatable {
    /// One payload to hand to the injector, in order.
    public struct Step: Sendable, Equatable, Hashable {
        public let name: String
        public let kind: TweakPackage.Kind
        public let payloadPath: String
    }

    public enum Problem: Sendable, Equatable {
        /// A `.dylib`/`.framework`/`.bundle`/`.appex` is enabled but no runtime is.
        case runtimeMissing
        /// The payload's kind is not something this build can inject.
        case unsupportedPayload(name: String, kind: TweakPackage.Kind)
        /// A `.appex` cannot be injected into another app's bundle safely.
        case extensionPayloadRefused(name: String)
        /// Two payloads claim the same path.
        case duplicatePath(String)

        public var message: String {
            switch self {
            case .runtimeMissing:
                return
                    "These tweaks need the injection runtime; import ElleKit or disable them "
                    + "before signing."
            case .unsupportedPayload(let name, let kind):
                return "\(name) is a .\(kind.rawValue) payload this build cannot inject."
            case .extensionPayloadRefused(let name):
                return
                    "\(name) is an app extension bundle; injecting it into another app would not "
                    + "produce a loadable extension."
            case .duplicatePath(let path):
                return "Two tweaks claim \(path); only the first is used."
            }
        }
    }

    public let steps: [Step]
    public let problems: [Problem]

    /// True when nothing blocks signing. Problems that merely skip a payload
    /// (a duplicate path) do not block; a missing runtime does.
    public var isReady: Bool {
        !problems.contains { problem in
            switch problem {
            case .runtimeMissing, .unsupportedPayload, .extensionPayloadRefused: return true
            case .duplicatePath: return false
            }
        }
    }

    public var requiresRuntime: Bool { steps.contains { $0.kind != .deb } }
}

/// Turns a vault into injection steps, resolving the runtime dependency first.
public enum TweakInjectionPlanner {
    public static func plan(vault: TweakVault) -> TweakInjectionPlan {
        var steps: [TweakInjectionPlan.Step] = []
        var problems: [TweakInjectionPlan.Problem] = []
        var seenPaths = Set<String>()

        for package in vault.enabled {
            if package.isElleKit {
                steps.append(
                    .init(name: package.name, kind: package.kind, payloadPath: package.payloadPath))
                continue
            }
            switch package.kind {
            case .deb:
                // A deb is unpacked by the package installer, not injected as a
                // single payload; the step records that it must be installed.
                steps.append(
                    .init(name: package.name, kind: .deb, payloadPath: package.payloadPath))
            case .appex:
                problems.append(.extensionPayloadRefused(name: package.name))
            case .dylib, .framework, .bundle:
                if !vault.hasRuntime {
                    // Reported once, not per tweak: the fix is the same.
                    if !problems.contains(where: { $0 == .runtimeMissing }) {
                        problems.append(.runtimeMissing)
                    }
                    continue
                }
                guard !seenPaths.contains(package.payloadPath) else {
                    problems.append(.duplicatePath(package.payloadPath))
                    continue
                }
                seenPaths.insert(package.payloadPath)
                steps.append(
                    .init(
                        name: package.name, kind: package.kind,
                        payloadPath: package.payloadPath))
            }
        }
        return TweakInjectionPlan(steps: steps, problems: problems)
    }
}
