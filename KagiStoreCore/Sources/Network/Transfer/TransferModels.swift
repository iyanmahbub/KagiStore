// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Local destination selected for incoming files from the Wi-Fi transfer server.
public enum TransferUploadDestination: String, Codable, CaseIterable, Hashable, Identifiable, Sendable {
    case library
    case tweakVault

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .library: "Library Inbox"
        case .tweakVault: "Tweak Vault"
        }
    }

    public var detail: String {
        switch self {
        case .library:
            "Received app archives, backup files, and signing materials are saved in the Library Inbox."
        case .tweakVault:
            "Received tweak packages and framework folders are saved in the Tweak Vault."
        }
    }

    /// File extensions exposed by the browser portal for this destination.
    public var allowedExtensions: Set<String> {
        switch self {
        case .library:
            ["ipa", "deb", "dylib", "framework", "kgbackup", "kagibackup", "p12", "mobileprovision"]
        case .tweakVault:
            ["deb", "dylib", "framework", "bundle", "appex"]
        }
    }

    /// Allows supported files and nested contents of supported framework, bundle, or appex folders.
    public func allowsUpload(relativePath: String) -> Bool {
        let components = relativePath
            .replacingOccurrences(of: "\\", with: "/")
            .split(separator: "/", omittingEmptySubsequences: true)
            .map { $0.lowercased() }
        guard let fileName = components.last else { return false }
        let fileExtension = URL(fileURLWithPath: fileName).pathExtension.lowercased()
        if allowedExtensions.contains(fileExtension) { return true }
        let allowedBundleDirectoryExtensions = ["framework", "bundle", "appex"]
            .filter(allowedExtensions.contains)
        return components.dropLast().contains { folder in
            allowedBundleDirectoryExtensions.contains { folder.hasSuffix(".\($0)") }
        }
    }
}

/// Optional Basic Authentication credentials for browser uploads and WebDAV operations.
public struct TransferCredentials: Sendable, Equatable {
    public let username: String
    public let password: String

    public init(username: String, password: String) {
        self.username = username
        self.password = password
    }
}

/// LAN endpoint returned when the transfer listener becomes ready.
public struct TransferServerAddress: Sendable, Equatable {
    public let host: String
    public let port: UInt16

    public var url: URL? {
        var components = URLComponents()
        components.scheme = "http"
        components.host = host
        components.port = Int(port)
        components.path = "/"
        return components.url
    }
}
