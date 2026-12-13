// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Parsed Mach-O `LC_LOAD_DYLIB` inspection report for a tweak binary.
public struct MachODependencyReport: Codable, Equatable, Hashable, Sendable {
    public var architectures: [String]
    public var installName: String?
    public var linkedLibraries: [String]
    public var rpaths: [String]
    public var requiresSubstrateLoader: Bool

    public init(
        architectures: [String],
        installName: String? = nil,
        linkedLibraries: [String],
        rpaths: [String],
        requiresSubstrateLoader: Bool
    ) {
        self.architectures = architectures
        self.installName = installName
        self.linkedLibraries = linkedLibraries
        self.rpaths = rpaths
        self.requiresSubstrateLoader = requiresSubstrateLoader
    }
}

/// Platform and OS version declared by one Mach-O slice's build load command.
public struct MachOBuildMetadata: Codable, Equatable, Hashable, Sendable {
    public let architecture: String
    public let platform: String
    public let minimumOSVersion: String
    public let sdkVersion: String?

    public init(architecture: String, platform: String, minimumOSVersion: String, sdkVersion: String?) {
        self.architecture = architecture
        self.platform = platform
        self.minimumOSVersion = minimumOSVersion
        self.sdkVersion = sdkVersion
    }
}

/// Candidate tweak artifact discovered inside an imported `.ipa` archive.
public struct ExtractedTweakArtifact: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var kind: TweakArtifactKind
    public var stagedURL: URL
    public var relativeBundlePath: String
    public var sizeBytes: Int64
    public var dependencies: [String]

    public init(
        id: UUID = UUID(),
        name: String,
        kind: TweakArtifactKind,
        stagedURL: URL,
        relativeBundlePath: String,
        sizeBytes: Int64,
        dependencies: [String] = []
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.stagedURL = stagedURL
        self.relativeBundlePath = relativeBundlePath
        self.sizeBytes = sizeBytes
        self.dependencies = dependencies
    }
}

/// File format classification for imported or extracted tweaks.
public enum TweakArtifactKind: String, Codable, CaseIterable, Hashable, Sendable {
    case deb
    case dylib
    case framework
    case bundle
    case appex

    public var displayTitle: String {
        switch self {
        case .deb: "Debian Package (.deb)"
        case .dylib: "Dynamic Library (.dylib)"
        case .framework: "Framework (.framework)"
        case .bundle: "Resource Bundle (.bundle)"
        case .appex: "App Extension (.appex)"
        }
    }
}
