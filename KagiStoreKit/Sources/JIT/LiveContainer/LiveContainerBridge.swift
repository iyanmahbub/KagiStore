//
//  LiveContainerBridge.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Handing an app to LiveContainer instead of installing it a second time.
///
/// A free Apple ID can hold three sideloaded apps. LiveContainer holds *many*
/// apps inside one of those three slots, which is the only way to get past the
/// limit without a paid account — so "Send to LiveContainer" is a first-class
/// action, and it has to name which of the containers on the device it means.
/// The three container apps register the same scheme under numbered variants;
/// the bridge models that instead of assuming one bundle identifier.
public struct LiveContainerBridge: Sendable, Equatable {
    /// One of the container apps that may be installed.
    public struct Variant: Sendable, Equatable, Hashable, Identifiable, CaseIterable {
        /// `LiveContainer`, `LiveContainer2`, `LiveContainer3`.
        public let name: String
        /// The URL scheme the container registers.
        public let scheme: String
        /// The container's own bundle identifier, when this build knows it.
        public let bundleIdentifier: String?

        public var id: String { scheme }

        public static let v1 = Variant(name: "LiveContainer", scheme: "livecontainer")
        public static let v2 = Variant(name: "LiveContainer2", scheme: "livecontainer2")
        public static let v3 = Variant(name: "LiveContainer3", scheme: "livecontainer3")

        /// Newest installed container first, matching the installer's guest inventory.
        public static let allCases: [Variant] = [v3, v2, v1]

        public init(name: String, scheme: String, bundleIdentifier: String? = nil) {
            self.name = name
            self.scheme = scheme
            self.bundleIdentifier = bundleIdentifier
        }
    }

    /// What a handoff asks the container to do.
    public struct Handoff: Sendable, Equatable {
        public let variant: Variant
        /// The package the container should install, as a file URL or an https URL.
        public let archiveURL: URL
        /// The scheme this app answers on, so the container can come back.
        public let callbackScheme: String

        public init(variant: Variant, archiveURL: URL, callbackScheme: String = "kagistore") {
            self.variant = variant
            self.archiveURL = archiveURL
            self.callbackScheme = callbackScheme
        }

        /// The URL the container app is opened with.
        public var url: URL? {
            guard Self.isSupportedArchiveURL(archiveURL),
                Self.isValidScheme(callbackScheme)
            else { return nil }
            var components = URLComponents()
            components.scheme = variant.scheme
            components.host = "install"
            components.queryItems = [
                URLQueryItem(name: "url", value: archiveURL.absoluteString),
                URLQueryItem(name: "callback", value: callbackScheme),
            ]
            return components.url
        }

        private static func isSupportedArchiveURL(_ url: URL) -> Bool {
            if url.isFileURL { return true }
            guard url.scheme?.lowercased() == "https",
                let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            else { return false }
            return components.host?.isEmpty == false
                && components.user == nil && components.password == nil
        }

        private static func isValidScheme(_ value: String) -> Bool {
            let allowed = CharacterSet(charactersIn:
                "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789+.-")
            return !value.isEmpty && value.unicodeScalars.allSatisfy(allowed.contains)
        }
    }

    public enum Failure: Error, LocalizedError, Equatable {
        case noContainerInstalled
        case archiveMissing(String)
        case notAnIPA(String)
        case handoffURLUnavailable

        public var errorDescription: String? {
            switch self {
            case .noContainerInstalled:
                return "No LiveContainer install was found on this device."
            case .archiveMissing(let name):
                return "\(name) is no longer in the workspace."
            case .notAnIPA(let name):
                return "\(name) is not a .ipa package."
            case .handoffURLUnavailable:
                return "The handoff link could not be built."
            }
        }
    }

    public init() {}

    /// Chooses the container to hand off to: the first variant whose scheme the
    /// system says is installed.
    public static func preferredVariant(installedSchemes: [String]) -> Variant? {
        Variant.allCases.first { installedSchemes.contains($0.scheme) }
    }

    /// Builds the handoff for an archive.
    public func handoff(
        archiveURL: URL, installedSchemes: [String], callbackScheme: String = "kagistore"
    ) throws -> Handoff {
        guard archiveURL.pathExtension.lowercased() == "ipa" else {
            throw Failure.notAnIPA(archiveURL.lastPathComponent)
        }
        guard let variant = Self.preferredVariant(installedSchemes: installedSchemes) else {
            throw Failure.noContainerInstalled
        }
        let handoff = Handoff(
            variant: variant, archiveURL: archiveURL, callbackScheme: callbackScheme)
        guard handoff.url != nil else { throw Failure.handoffURLUnavailable }
        return handoff
    }

    /// The text the "My Apps › In LiveContainer" row shows about the slot limit.
    public static let slotExplanation =
        "A free Apple ID can install three apps. An app inside LiveContainer uses one of those "
        + "slots only once, so the rest of your library lives in that slot with it."

    /// One app installed inside a container, discovered from its manifest.
    public struct InstalledGuestApp: Sendable, Equatable, Hashable, Identifiable {
        public let bundleIdentifier: String
        public let displayName: String
        public let version: String
        /// The container the app lives in (`LiveContainer`, `LiveContainer2`, …).
        public let hostContainer: String

        public var id: String { "\(hostContainer)/\(bundleIdentifier)" }

        public init(
            bundleIdentifier: String, displayName: String, version: String, hostContainer: String
        ) {
            self.bundleIdentifier = bundleIdentifier
            self.displayName = displayName
            self.version = version
            self.hostContainer = hostContainer
        }
    }

    /// Groups discovered guest apps by container, sorted so the inventory reads
    /// the same on every launch.
    public static func inventory(from manifests: [GuestAppManifest]) -> [InstalledGuestApp] {
        manifests.map {
            InstalledGuestApp(
                bundleIdentifier: $0.bundleIdentifier, displayName: $0.displayName,
                version: $0.version, hostContainer: $0.hostContainer)
        }
        .sorted { lhs, rhs in
            lhs.hostContainer == rhs.hostContainer
                ? lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName)
                    == .orderedAscending
                : lhs.hostContainer < rhs.hostContainer
        }
    }
}
