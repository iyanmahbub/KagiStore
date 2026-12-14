// Copyright (c) KagiStore. All rights reserved.

import Foundation
import SwiftData

/// Vault entry for one imported tweak artifact.
@Model
public final class StoredTweak {
    @Attribute(.unique) public var id: UUID
    public var name: String
    public var fileURL: URL
    public var isEnabled: Bool
    public var kindRaw: String
    public var sizeBytes: Int64
    public var architectures: [String]
    public var dependencies: [String]
    public var requiresSubstrateLoader: Bool
    public var importedAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        fileURL: URL,
        isEnabled: Bool = true,
        kindRaw: String? = nil,
        sizeBytes: Int64 = 0,
        architectures: [String] = [],
        dependencies: [String] = [],
        requiresSubstrateLoader: Bool = false,
        importedAt: Date = .now
    ) {
        self.id = id
        self.name = name
        self.fileURL = fileURL
        self.isEnabled = isEnabled
        self.kindRaw = kindRaw ?? fileURL.pathExtension.lowercased()
        self.sizeBytes = sizeBytes
        self.architectures = architectures
        self.dependencies = dependencies
        self.requiresSubstrateLoader = requiresSubstrateLoader
        self.importedAt = importedAt
    }
}

/// Reusable signing preset without secret material.
@Model
public final class StoredSigningPreset {
    @Attribute(.unique) public var id: UUID
    public var name: String
    public var certificateID: UUID?
    public var randomizeBundleIdentifier: Bool

    public init(id: UUID = UUID(), name: String, certificateID: UUID? = nil, randomizeBundleIdentifier: Bool = false) {
        self.id = id
        self.name = name
        self.certificateID = certificateID
        self.randomizeBundleIdentifier = randomizeBundleIdentifier
    }
}
