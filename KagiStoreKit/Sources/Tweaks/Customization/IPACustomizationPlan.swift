//
//  IPACustomizationPlan.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// The edits a "Customize" sheet asks for, as one value.
///
/// Every field is optional: an empty sheet produces an empty plan, and a plan
/// with no edits cannot silently rewrite a package. The cloner is the same type
/// with a new bundle identifier, because a second copy of an app is exactly a
/// package whose identifiers were rewritten — extensions included, which is
/// where half-finished cloners fail.
public struct IPACustomization: Sendable, Equatable {
    public var displayName: String?
    public var bundleIdentifier: String?
    public var version: String?
    public var buildVersion: String?
    /// Minimum iOS to stamp on the app and its extensions.
    public var minimumOSVersion: String?
    /// Whether this is a clone rather than a rename.
    public var isClone: Bool

    public init(
        displayName: String? = nil, bundleIdentifier: String? = nil, version: String? = nil,
        buildVersion: String? = nil, minimumOSVersion: String? = nil, isClone: Bool = false
    ) {
        self.displayName = displayName
        self.bundleIdentifier = bundleIdentifier
        self.version = version
        self.buildVersion = buildVersion
        self.minimumOSVersion = minimumOSVersion
        self.isClone = isClone
    }

    public var isEmpty: Bool {
        displayName == nil && bundleIdentifier == nil && version == nil && buildVersion == nil
            && minimumOSVersion == nil
    }
}

/// What the package already is, so the plan computes edits instead of guessing
/// where things live.
public struct IPASourceFacts: Sendable, Equatable {
    /// A nested app or extension the package contains, with its own plist.
    public struct NestedBundle: Sendable, Equatable, Hashable {
        public let identifier: String
        /// `Info.plist` path inside the package.
        public let plistPath: String
        public let minimumOSVersion: String?

        public init(identifier: String, plistPath: String, minimumOSVersion: String? = nil) {
            self.identifier = identifier
            self.plistPath = plistPath
            self.minimumOSVersion = minimumOSVersion
        }
    }

    public let bundleIdentifier: String
    public let displayName: String?
    public let version: String
    public let buildVersion: String?
    public let minimumOSVersion: String?
    /// The app's own `Info.plist` path inside the package.
    public let infoPlistPath: String
    public let nestedBundles: [NestedBundle]

    public init(
        bundleIdentifier: String, displayName: String? = nil, version: String,
        buildVersion: String? = nil, minimumOSVersion: String? = nil,
        infoPlistPath: String = "Payload/App.app/Info.plist",
        nestedBundles: [NestedBundle] = []
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.displayName = displayName
        self.version = version
        self.buildVersion = buildVersion
        self.minimumOSVersion = minimumOSVersion
        self.infoPlistPath = infoPlistPath
        self.nestedBundles = nestedBundles
    }
}

/// The edits to apply, per bundle, or the reason there are none.
public struct IPACustomizationPlan: Sendable, Equatable {
    /// One `Info.plist` key change.
    public struct Edit: Sendable, Equatable, Hashable {
        /// Bundle identifier of the bundle being edited.
        public let bundleIdentifier: String
        /// `Info.plist` path inside the package.
        public let plistPath: String
        public let key: String
        public let value: String

        public init(bundleIdentifier: String, plistPath: String, key: String, value: String) {
            self.bundleIdentifier = bundleIdentifier
            self.plistPath = plistPath
            self.key = key
            self.value = value
        }
    }

    /// Something the user should know before signing.
    public enum Warning: Sendable, Equatable {
        /// A nested bundle does not carry the app's prefix, so it keeps its old
        /// identifier and may not load.
        case extensionNotRewritable(identifier: String)
        /// Lowering the minimum iOS can make a binary that links a newer SDK fail
        /// at launch.
        case loweredBelowBuildFloor(bundleIdentifier: String, from: String, to: String)

        public var message: String {
            switch self {
            case .extensionNotRewritable(let identifier):
                return
                    "\(identifier) does not carry the app's bundle identifier prefix, so it was "
                    + "left alone; the system may refuse to load it."
            case .loweredBelowBuildFloor(let bundleIdentifier, let from, let to):
                return
                    "\(bundleIdentifier) declares iOS \(from) and will be stamped \(to); if it "
                    + "links a newer SDK it will fail at launch."
            }
        }
    }

    public enum Failure: Error, LocalizedError, Equatable {
        case noChanges
        case invalidBundleIdentifier(String)
        case invalidVersion(String)
        case invalidMinimumOS(String)
        case emptyDisplayName

        public var errorDescription: String? {
            switch self {
            case .noChanges: return "Nothing was changed, so the package was left as it is."
            case .invalidBundleIdentifier(let value):
                return "\"\(value)\" is not a valid bundle identifier."
            case .invalidVersion(let value): return "\"\(value)\" is not a dotted version."
            case .invalidMinimumOS(let value): return "\"\(value)\" is not an iOS version."
            case .emptyDisplayName: return "The app name cannot be empty."
            }
        }
    }

    public let edits: [Edit]
    public let warnings: [Warning]
    /// The identifier the signed package will carry.
    public let signedBundleIdentifier: String
    /// What the exported file is called: `<AppName> <Version>.ipa`.
    public let exportFileName: String
    /// The container the export writes. Same payload, different extension.
    public let exportFormat: PackageExportFormat

    /// Whether the plan rewrites identifiers, which is what makes it a clone.
    public var rewritesIdentifiers: Bool {
        edits.contains { $0.key == "CFBundleIdentifier" }
    }

    // MARK: - Building

    public static func make(
        customization: IPACustomization, facts: IPASourceFacts,
        format: PackageExportFormat = .ipa
    ) throws -> IPACustomizationPlan {
        guard !customization.isEmpty else { throw Failure.noChanges }
        if let name = customization.displayName,
            name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            throw Failure.emptyDisplayName
        }
        if let version = customization.version, !isDottedVersion(version) {
            throw Failure.invalidVersion(version)
        }
        if let build = customization.buildVersion,
            build.isEmpty || build.count > 6 || !build.allSatisfy({ $0.isASCII && $0.isNumber })
        {
            throw Failure.invalidVersion(build)
        }
        if let minimum = customization.minimumOSVersion, !isDottedVersion(minimum) {
            throw Failure.invalidMinimumOS(minimum)
        }
        let newIdentifier =
            customization.bundleIdentifier?
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            ?? facts.bundleIdentifier
        guard BundleIdentifierPolicy.isValid(newIdentifier) else {
            throw Failure.invalidBundleIdentifier(
                customization.bundleIdentifier ?? facts.bundleIdentifier)
        }

        var edits: [Edit] = []
        var warnings: [Warning] = []

        func add(_ bundle: String, _ path: String, _ key: String, _ value: String?) {
            guard let value, !value.isEmpty else { return }
            edits.append(Edit(bundleIdentifier: bundle, plistPath: path, key: key, value: value))
        }

        add(newIdentifier, facts.infoPlistPath, "CFBundleIdentifier", newIdentifier)
        add(newIdentifier, facts.infoPlistPath, "CFBundleDisplayName", customization.displayName)
        add(newIdentifier, facts.infoPlistPath, "CFBundleName", customization.displayName)
        add(newIdentifier, facts.infoPlistPath, "CFBundleShortVersionString", customization.version)
        add(newIdentifier, facts.infoPlistPath, "CFBundleVersion", customization.buildVersion)
        add(newIdentifier, facts.infoPlistPath, "MinimumOSVersion", customization.minimumOSVersion)
        add(
            newIdentifier, facts.infoPlistPath, "LSMinimumSystemVersion",
            customization.minimumOSVersion)

        // A clone must rewrite every nested identifier, or the second copy shares
        // its extension identifiers with the first and only one of them installs.
        for nested in facts.nestedBundles {
            let rewritten = rewrite(
                nested.identifier, from: facts.bundleIdentifier, to: newIdentifier)
            guard let identifier = rewritten else {
                if customization.isClone {
                    warnings.append(.extensionNotRewritable(identifier: nested.identifier))
                }
                continue
            }
            add(identifier, nested.plistPath, "CFBundleIdentifier", identifier)
            if let minimum = customization.minimumOSVersion {
                if let current = nested.minimumOSVersion, current != minimum,
                    compareVersions(current, minimum) == .orderedDescending
                {
                    warnings.append(
                        .loweredBelowBuildFloor(
                            bundleIdentifier: nested.identifier, from: current, to: minimum))
                }
                add(identifier, nested.plistPath, "MinimumOSVersion", minimum)
            }
        }

        guard !edits.isEmpty else { throw Failure.noChanges }
        return IPACustomizationPlan(
            edits: edits,
            warnings: warnings,
            signedBundleIdentifier: newIdentifier,
            exportFileName: exportFileName(
                appName: customization.displayName ?? facts.displayName ?? facts.bundleIdentifier,
                version: customization.version ?? facts.version,
                format: format),
            exportFormat: format)
    }

    /// `<AppName> <Version>.ipa`, with characters a file name cannot carry
    /// replaced so an export never fails on a name that came from an app.
    ///
    /// The format only changes the extension: a `.tipa` is the same signed
    /// archive, named for the installer that expects it.
    public static func exportFileName(
        appName: String, version: String, format: PackageExportFormat = .ipa
    ) -> String {
        let banned = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
        var name = appName.components(separatedBy: banned).joined(separator: "-")
        name = name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        let cleanVersion = version.components(separatedBy: banned).joined(separator: "-")
            .trimmingCharacters(in: .whitespaces)
        let safeName = name.isEmpty ? "App" : name
        let suffix = format.fileExtension
        return cleanVersion.isEmpty ? "\(safeName).\(suffix)" : "\(safeName) \(cleanVersion).\(suffix)"
    }

    /// `com.example.app.Widget` under a new main identifier becomes
    /// `com.new.app.Widget`. `nil` when the identifier does not carry the old main
    /// identifier, because rewriting by guesswork breaks signing.
    public static func rewrite(_ identifier: String, from old: String, to new: String) -> String? {
        if identifier == old { return new }
        guard identifier.hasPrefix(old + ".") else { return nil }
        let rewritten = new + identifier.dropFirst(old.count)
        return BundleIdentifierPolicy.isValid(rewritten) ? rewritten : nil
    }

    static func isDottedVersion(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return false }
        return parts.allSatisfy { part in
            !part.isEmpty && part.count <= 4 && part.allSatisfy { $0.isASCII && $0.isNumber }
        }
    }

    static func compareVersions(_ lhs: String, _ rhs: String) -> ComparisonResult {
        DuplicateAppMerger.compareVersions(lhs, rhs)
    }
}
