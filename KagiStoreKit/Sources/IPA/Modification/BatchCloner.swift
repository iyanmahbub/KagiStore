//
//  BatchCloner.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// One clone, decided before any file is written.
public struct BatchClonePlan: Sendable, Equatable, Identifiable {
    /// The user-facing suffix, sanitised into a bundle-safe token.
    public let suffix: String
    /// What the clone will be called on the Home Screen.
    public let displayName: String
    /// The identifier the clone will carry.
    public let bundleIdentifier: String

    public var id: String { suffix }

    public init(suffix: String, displayName: String, bundleIdentifier: String) {
        self.suffix = suffix
        self.displayName = displayName
        self.bundleIdentifier = bundleIdentifier
    }
}

/// Why a batch could not be planned or written.
public enum BatchClonerError: LocalizedError, Equatable {
    case emptySuffix
    case invalidCount(Int)
    case capacityReached(Int)
    case suffixExhausted(String)
    case invalidBundleIdentifier(String)
    case noAppBundle
    case cloneFailed(String)

    public var errorDescription: String? {
        switch self {
        case .emptySuffix: "Enter a clone suffix such as work, test, or 2."
        case .invalidCount(let count): "Choose between 1 and \(BatchCloner.maximumClones) clones, not \(count)."
        case .capacityReached(let count): "This app already has \(count) clones; remove one before adding another."
        case .suffixExhausted(let base): "No unused suffix remains for '\(base)'."
        case .invalidBundleIdentifier(let identifier):
            "The clone identifier '\(identifier)' is not valid; choose a different suffix."
        case .noAppBundle: "The package does not contain a Payload/*.app bundle."
        case .cloneFailed(let reason): "The clone could not be written: \(reason)"
        }
    }
}

/// Produces several side-by-side copies of one package, each with its own bundle
/// identifier and display name, in a single pass.
///
/// Planning is separated from writing on purpose: the suffix and identifier math
/// is what a user is agreeing to, and it can be shown — and tested — without
/// extracting a 400 MB archive. Writing reuses the same extraction, editing and
/// repacking path a handled edit takes, so a clone is a package this build would
/// have produced anyway, not a second archive writer.
public enum BatchCloner {
    /// The most clones one pass may create.
    public static let maximumClones = 20
    /// How a clone's identifier is derived from its original.
    public static let identifierInfix = ".clone."

    /// A bundle-safe token: lowercase letters and digits, single dashes.
    public static func sanitize(_ suffix: String) -> String {
        let lowered = suffix.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var result = ""
        for character in lowered {
            let isSafe = character.isLetter || character.isNumber
            if isSafe {
                result.append(character)
            } else if !result.isEmpty, result.last != "-" {
                result.append("-")
            }
        }
        while result.hasSuffix("-") { result.removeLast() }
        return result
    }

    /// The clone plans for a batch, in order, skipping suffixes already in use.
    public static func plans(
        appName: String,
        bundleIdentifier: String,
        baseSuffix: String,
        count: Int,
        existingSuffixes: [String] = []
    ) throws -> [BatchClonePlan] {
        guard (1...maximumClones).contains(count) else {
            throw BatchClonerError.invalidCount(count)
        }
        let base = sanitize(baseSuffix)
        guard !base.isEmpty else { throw BatchClonerError.emptySuffix }
        guard existingSuffixes.count < maximumClones else {
            throw BatchClonerError.capacityReached(existingSuffixes.count)
        }
        var taken = Set(existingSuffixes.map(sanitize))
        var plans: [BatchClonePlan] = []
        var sequence = 1
        while plans.count < count {
            guard sequence <= 10_000 else { throw BatchClonerError.suffixExhausted(base) }
            let suffix = "\(base)-\(sequence)"
            sequence += 1
            guard taken.insert(suffix).inserted else { continue }
            let identifier = bundleIdentifier + identifierInfix + suffix
            guard BundleIdentifierPolicy.isValid(identifier) else {
                throw BatchClonerError.invalidBundleIdentifier(identifier)
            }
            plans.append(
                BatchClonePlan(
                    suffix: suffix,
                    displayName: "\(appName) (\(suffix))",
                    bundleIdentifier: identifier))
        }
        return plans
    }

    /// The suffixes this build already used for `bundleIdentifier`.
    public static func existingSuffixes(
        bundleIdentifier: String, clones: [String]
    ) -> [String] {
        let prefix = bundleIdentifier + identifierInfix
        return clones.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
    }

    /// Writes one clone per plan, leaving the original package untouched.
    ///
    /// Every clone is staged and repacked into `outputDirectory`; the original is
    /// only ever read. A failure removes what that clone wrote and stops, so a
    /// half-written batch never appears to have succeeded.
    public static func write(
        archiveURL: URL,
        appName: String,
        plans: [BatchClonePlan],
        workspaceRoot: URL,
        outputDirectory: URL,
        control: ArchiveExtractionControl? = nil
    ) throws -> [URL] {
        guard !plans.isEmpty else { return [] }
        let manager = FileManager.default
        try manager.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        var written: [URL] = []
        do {
            for plan in plans {
                let extracted = try IPAPackageWorkspace.extract(
                    from: archiveURL, into: workspaceRoot, control: control)
                defer { try? manager.removeItem(at: extracted) }
                guard let appBundle = try appBundleDirectory(in: extracted) else {
                    throw BatchClonerError.noAppBundle
                }
                var options = PackageEditOptions()
                options.displayName = plan.displayName
                options.bundleIdentifier = plan.bundleIdentifier
                _ = try PackageEditor().apply(options, to: appBundle)
                let fileName = "\(appName)-\(plan.suffix).ipa"
                let destination = outputDirectory.appendingPathComponent(fileName)
                try IPAPackageWorkspace.repack(directory: extracted, to: destination)
                written.append(destination)
            }
        } catch {
            for url in written { try? manager.removeItem(at: url) }
            throw BatchClonerError.cloneFailed(error.localizedDescription)
        }
        return written
    }

    /// The `Payload/*.app` directory of an extracted package.
    static func appBundleDirectory(in extracted: URL) throws -> URL? {
        let payload = extracted.appendingPathComponent("Payload", isDirectory: true)
        guard
            let children = try? FileManager.default.contentsOfDirectory(
                at: payload, includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles])
        else { return nil }
        return children.first { $0.pathExtension.lowercased() == "app" }
    }
}
