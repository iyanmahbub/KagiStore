//
//  OTAManifestDocument.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

extension OTAManifest {
    /// A manifest document read back from disk or from the network.
    ///
    /// KagiStore writes manifests; it also has to read them, because a deep link
    /// or a published release hands the app a `manifest.plist` that was produced
    /// somewhere else. Nothing in such a document can be trusted just because it
    /// arrived over HTTPS: iOS downloads whatever the `software-package` asset
    /// names, so a manifest that points at a web page, at the manifest itself, or
    /// at a package for a different app produces an install that fails on the
    /// device with no useful explanation.
    ///
    /// Parsing therefore enforces the document's own invariants — one HTTPS
    /// package asset that is a package, a valid bundle identifier, a version and
    /// a title — and `validate(against:)` compares the declaration with the
    /// package that was actually inspected.
    public struct Document: Equatable, Sendable {
        public enum ParseError: Error, Equatable {
            /// The document exceeds ``maximumDocumentSize``.
            case tooLarge
            /// The bytes are not a property list.
            case notAPropertyList
            /// No `items` entry to install.
            case noInstallItem
            /// No `software-package` asset.
            case noPackageAsset
            /// More than one `software-package` asset; iOS behaviour is then
            /// undefined, so the document is refused rather than guessed at.
            case ambiguousPackageAsset
            /// The package URL is not credential-free HTTPS.
            case insecurePackageURL(String)
            /// The package URL does not name a package file.
            case unsupportedPackageType(String)
            /// `bundle-identifier` is absent.
            case missingBundleIdentifier
            /// `bundle-identifier` is present but not a bundle identifier.
            case invalidBundleIdentifier(String)
            /// `bundle-version` is absent or unusable.
            case missingVersion
            /// `title` is absent.
            case missingTitle
        }

        /// A declaration that disagrees with the inspected package.
        public enum Mismatch: Error, Equatable {
            case bundleIdentifier(declared: String, actual: String)
            case version(declared: String, actual: String)
        }

        /// Manifests are a handful of keys; anything larger is not one.
        public static let maximumDocumentSize = 64 * 1024

        public let bundleIdentifier: String
        public let title: String
        public let versionString: String
        /// Absolute HTTPS URL of the package the device will download.
        public let packageURL: URL
        /// Checksum the document carried, when it carried one.
        public let packageChecksum: String?

        public init(
            bundleIdentifier: String, title: String, versionString: String,
            packageURL: URL, packageChecksum: String? = nil
        ) {
            self.bundleIdentifier = bundleIdentifier
            self.title = title
            self.versionString = versionString
            self.packageURL = packageURL
            self.packageChecksum = packageChecksum
        }

        /// Reads a manifest document, refusing anything iOS could not install.
        public static func parse(_ data: Data) throws -> Document {
            guard data.count <= maximumDocumentSize else { throw ParseError.tooLarge }
            guard !data.isEmpty else { throw ParseError.notAPropertyList }

            let propertyList: Any
            do {
                propertyList = try PropertyListSerialization.propertyList(
                    from: data, options: [], format: nil)
            } catch {
                throw ParseError.notAPropertyList
            }
            guard let root = propertyList as? [String: Any],
                let items = root["items"] as? [[String: Any]],
                let item = items.first
            else {
                throw ParseError.noInstallItem
            }

            let assets = (item["assets"] as? [[String: Any]]) ?? []
            let packages = assets.filter {
                ($0["kind"] as? String)?.lowercased() == "software-package"
            }
            guard !packages.isEmpty else { throw ParseError.noPackageAsset }
            guard packages.count == 1,
                let declared = packages[0]["url"] as? String
            else {
                throw ParseError.ambiguousPackageAsset
            }

            guard let packageURL = URL(string: declared),
                packageURL.scheme?.lowercased() == "https",
                let host = packageURL.host, !host.isEmpty,
                packageURL.user == nil, packageURL.password == nil
            else {
                throw ParseError.insecurePackageURL(declared)
            }
            let path = packageURL.path.lowercased()
            guard path.hasSuffix(".ipa") || path.hasSuffix(".tipa") else {
                throw ParseError.unsupportedPackageType(packageURL.lastPathComponent)
            }

            let metadata = (item["metadata"] as? [String: Any]) ?? [:]
            let identifier = ((metadata["bundle-identifier"] as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !identifier.isEmpty else { throw ParseError.missingBundleIdentifier }
            guard BundleIdentifierPolicy.isValid(identifier) else {
                throw ParseError.invalidBundleIdentifier(identifier)
            }

            let version = ((metadata["bundle-version"] as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !version.isEmpty, version.count <= 64,
                !version.contains(where: { $0.isWhitespace })
            else {
                throw ParseError.missingVersion
            }

            let rawTitle = ((metadata["title"] as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawTitle.isEmpty else { throw ParseError.missingTitle }

            return Document(
                bundleIdentifier: identifier,
                title: sanitizedTitle(rawTitle),
                versionString: version,
                packageURL: packageURL,
                packageChecksum: nil)
        }

        /// Confirms the document describes the package that was inspected.
        ///
        /// - Parameters:
        ///   - bundleIdentifier: identifier read from the package's `Info.plist`.
        ///   - version: version read from the package's `Info.plist`.
        public func validate(
            against bundleIdentifier: String, version: String
        ) throws {
            guard self.bundleIdentifier == bundleIdentifier else {
                throw Mismatch.bundleIdentifier(
                    declared: self.bundleIdentifier, actual: bundleIdentifier)
            }
            guard versionString == version else {
                throw Mismatch.version(declared: versionString, actual: version)
            }
        }

        /// A title safe to render: control characters removed, length bounded.
        static func sanitizedTitle(_ raw: String) -> String {
            let cleaned = raw.unicodeScalars
                .filter { !CharacterSet.controlCharacters.contains($0) }
                .reduce(into: "") { $0.unicodeScalars.append($1) }
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard cleaned.count > 96 else {
                return cleaned.isEmpty ? "Package" : cleaned
            }
            return String(cleaned.prefix(96))
        }
    }
}

extension OTAManifest.Document.ParseError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .tooLarge:
            return "That installation manifest is too large to be a manifest."
        case .notAPropertyList:
            return "That link is not an installation manifest."
        case .noInstallItem:
            return "The manifest has no installable item."
        case .noPackageAsset:
            return "The manifest names no package to download."
        case .ambiguousPackageAsset:
            return "The manifest names more than one package, so iOS cannot pick one."
        case .insecurePackageURL:
            return "The manifest points at a package that is not a credential-free HTTPS URL."
        case .unsupportedPackageType(let name):
            return "The manifest points at \(name.isEmpty ? "a file" : name), which is not a package."
        case .missingBundleIdentifier:
            return "The manifest does not declare a bundle identifier."
        case .invalidBundleIdentifier(let value):
            return "The manifest declares \(value), which is not a bundle identifier."
        case .missingVersion:
            return "The manifest does not declare a usable version."
        case .missingTitle:
            return "The manifest does not declare a title."
        }
    }
}

extension OTAManifest.Document.Mismatch: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .bundleIdentifier(let declared, let actual):
            return "The manifest describes \(declared) but the package is \(actual)."
        case .version(let declared, let actual):
            return "The manifest describes version \(declared) but the package is \(actual)."
        }
    }
}
