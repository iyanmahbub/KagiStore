//
//  PackageExportFormat.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// The two containers a signed package can be written into.
///
/// They are the same payload: a `.tipa` is a zip an installer that expects the
/// TrollStore extension will accept, and a `.ipa` is the same zip with the name
/// every other installer expects. Nothing about signing changes, so the format is
/// a *naming* decision made at export time — and the reason it is a type rather
/// than a string is that every producer of a file name (customisation plan,
/// handoff, export sheet) has to agree on it.
public enum PackageExportFormat: String, Sendable, Equatable, CaseIterable, Codable {
    /// The standard package extension.
    case ipa
    /// The same archive with the TrollStore extension.
    case tipa

    /// The extension without a dot.
    public var fileExtension: String { rawValue }

    /// What the export sheet calls it.
    public var title: String {
        switch self {
        case .ipa: return "IPA package (.ipa)"
        case .tipa: return "TrollStore package (.tipa)"
        }
    }

    /// The line under the picker, so nobody expects the extension to change
    /// what the package can do.
    public var explanation: String {
        switch self {
        case .ipa:
            return "Installs with any signing app, Finder, or an OTA manifest."
        case .tipa:
            return "The same signed archive named for TrollStore. It is not a "
                + "TrollStore-signed package: the signature and profile are yours."
        }
    }

    /// The content type identifier this build declares for the extension.
    public var contentTypeIdentifier: String {
        "app.kagistore.\(rawValue)"
    }

    /// Whether a file name carries this extension, ignoring case.
    public func matches(fileName: String) -> Bool {
        (fileName as NSString).pathExtension.lowercased() == fileExtension
    }

    /// The format a file name carries, or `nil` for anything else.
    public static func inferred(fromFileName fileName: String) -> PackageExportFormat? {
        let suffix = (fileName as NSString).pathExtension.lowercased()
        return PackageExportFormat(rawValue: suffix)
    }

    /// Whether `url` points at a package of this format.
    public func matches(_ url: URL) -> Bool {
        matches(fileName: url.lastPathComponent)
    }

    /// Whether any supported format accepts this file.
    public static func isPackage(fileName: String) -> Bool {
        inferred(fromFileName: fileName) != nil
    }

    /// Replaces a file's extension with this format's, keeping the base name.
    public func apply(to fileName: String) -> String {
        let base = (fileName as NSString).deletingPathExtension
        guard !base.isEmpty else { return "Package.\(fileExtension)" }
        return "\(base).\(fileExtension)"
    }
}
