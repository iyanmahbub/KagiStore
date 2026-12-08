// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Launch behavior selected for a container profile.
public enum VirtualContainerLaunchMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case jitRequired
    case jitless

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .jitRequired: "JIT Enabled"
        case .jitless: "JIT-less"
        }
    }

    public var requiresJIT: Bool { self == .jitRequired }
}

/// Metadata for one isolated app-container workspace.
public struct VirtualContainerProfile: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var name: String
    public let isDefault: Bool
    public var launchMode: VirtualContainerLaunchMode
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        isDefault: Bool = false,
        launchMode: VirtualContainerLaunchMode = .jitRequired,
        createdAt: Date = .now
    ) {
        self.id = id
        self.name = name
        self.isDefault = isDefault
        self.launchMode = launchMode
        self.createdAt = createdAt
    }

    /// A distinct Keychain service name for credentials owned by this profile.
    public func keychainServiceName(applicationService: String) -> String {
        "\(applicationService).container-profile.\(id.uuidString.lowercased())"
    }
}

/// Persists profiles while retaining the original sandbox directory as the default profile.
@MainActor
public final class VirtualContainerProfileStore {
    public enum StoreError: LocalizedError, Equatable {
        case invalidName
        case duplicateName
        case profileLimitReached(Int)
        case defaultProfileCannotBeRemoved
        case unknownProfile
        case invalidStore

        public var errorDescription: String? {
            switch self {
            case .invalidName: "Profile names must contain 1–32 non-control characters."
            case .duplicateName: "A profile with that name already exists."
            case .profileLimitReached(let limit): "This workspace supports up to \(limit) profiles."
            case .defaultProfileCannotBeRemoved: "The original container profile cannot be removed."
            case .unknownProfile: "The selected container profile no longer exists."
            case .invalidStore: "The container profile index is invalid or unreadable."
            }
        }
    }

    public static let maximumProfiles = 12

    private let metadataURL: URL
    private let legacyRootDirectory: URL
    private let fileManager: FileManager

    public init(metadataURL: URL, legacyRootDirectory: URL, fileManager: FileManager = .default) {
        self.metadataURL = metadataURL
        self.legacyRootDirectory = legacyRootDirectory
        self.fileManager = fileManager
    }

    /// Returns saved profiles, creating the default profile on first use.
    public func load() throws -> [VirtualContainerProfile] {
        guard fileManager.fileExists(atPath: metadataURL.path) else {
            let initial = [VirtualContainerProfile(name: "Personal", isDefault: true)]
            try save(initial)
            return initial
        }
        do {
            let data = try Data(contentsOf: metadataURL)
            let profiles = try JSONDecoder().decode([VirtualContainerProfile].self, from: data)
            guard !profiles.isEmpty,
                  profiles.filter(\.isDefault).count == 1,
                  Set(profiles.map(\.id)).count == profiles.count,
                  profiles.allSatisfy({ Self.normalizedName($0.name) != nil }) else {
                throw StoreError.invalidStore
            }
            return profiles
        } catch let error as StoreError {
            throw error
        } catch {
            throw StoreError.invalidStore
        }
    }

    @discardableResult
    public func createProfile(
        name: String,
        launchMode: VirtualContainerLaunchMode = .jitRequired
    ) throws -> VirtualContainerProfile {
        var profiles = try load()
        guard profiles.count < Self.maximumProfiles else {
            throw StoreError.profileLimitReached(Self.maximumProfiles)
        }
        guard let normalized = Self.normalizedName(name) else { throw StoreError.invalidName }
        guard !profiles.contains(where: { $0.name.caseInsensitiveCompare(normalized) == .orderedSame }) else {
            throw StoreError.duplicateName
        }

        let profile = VirtualContainerProfile(name: normalized, launchMode: launchMode)
        let directory = containerDirectory(for: profile)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        profiles.append(profile)
        do {
            try save(profiles)
        } catch {
            try? fileManager.removeItem(at: directory)
            throw error
        }
        return profile
    }

    public func renameProfile(id: UUID, to name: String) throws -> [VirtualContainerProfile] {
        var profiles = try load()
        guard let normalized = Self.normalizedName(name) else { throw StoreError.invalidName }
        guard let index = profiles.firstIndex(where: { $0.id == id }) else { throw StoreError.unknownProfile }
        guard !profiles.indices.contains(where: { otherIndex in
            otherIndex != index && profiles[otherIndex].name.caseInsensitiveCompare(normalized) == .orderedSame
        }) else {
            throw StoreError.duplicateName
        }
        profiles[index].name = normalized
        try save(profiles)
        return profiles
    }

    public func setLaunchMode(
        _ mode: VirtualContainerLaunchMode,
        for profileID: UUID
    ) throws -> [VirtualContainerProfile] {
        var profiles = try load()
        guard let index = profiles.firstIndex(where: { $0.id == profileID }) else {
            throw StoreError.unknownProfile
        }
        profiles[index].launchMode = mode
        try save(profiles)
        return profiles
    }

    /// Removes a non-default profile and its guest files; default-profile data stays in place.
    public func removeProfile(id: UUID) throws -> [VirtualContainerProfile] {
        var profiles = try load()
        guard let profile = profiles.first(where: { $0.id == id }) else { throw StoreError.unknownProfile }
        guard !profile.isDefault else { throw StoreError.defaultProfileCannotBeRemoved }
        let directory = containerDirectory(for: profile)
        if fileManager.fileExists(atPath: directory.path) {
            try fileManager.removeItem(at: directory)
        }
        profiles.removeAll { $0.id == id }
        try save(profiles)
        return profiles
    }

    /// Resolves an isolated profile root, preserving legacy guest data for the default profile.
    public func containerDirectory(for profile: VirtualContainerProfile) -> URL {
        guard !profile.isDefault else { return legacyRootDirectory }
        return legacyRootDirectory
            .appendingPathComponent("Profiles", isDirectory: true)
            .appendingPathComponent(profile.id.uuidString, isDirectory: true)
    }

    private func save(_ profiles: [VirtualContainerProfile]) throws {
        try fileManager.createDirectory(
            at: metadataURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let data = try JSONEncoder().encode(profiles)
        try data.write(to: metadataURL, options: .atomic)
    }

    private static func normalizedName(_ name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...32).contains(trimmed.count),
              trimmed.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else {
            return nil
        }
        return trimmed
    }
}
