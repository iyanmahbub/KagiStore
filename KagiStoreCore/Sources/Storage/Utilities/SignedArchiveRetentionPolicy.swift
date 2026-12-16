// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Shared UserDefaults keys used by Settings and signing automation.
public enum SettingsStorageKeys {
    public static let signedArchiveRetentionPolicy = "signingRules.signedArchiveRetentionPolicy"
}

/// Retention limit for superseded, app-managed signed archive files.
public enum SignedArchiveRetentionPolicy: String, CaseIterable, Identifiable, Sendable {
    case keepLatest1 = "Keep Latest 1"
    case keepLatest3 = "Keep Latest 3"
    case keepAll = "Keep All"

    public static let defaultPolicy: Self = .keepLatest3

    public var id: String { rawValue }

    public var retainedArchiveCount: Int? {
        switch self {
        case .keepLatest1: 1
        case .keepLatest3: 3
        case .keepAll: nil
        }
    }
}

/// A value-only description of a signed archive considered by the pruning planner.
public struct SignedArchiveRetentionArtifact: Equatable, Sendable {
    public let recordID: UUID
    public let originKind: String
    public let bundleIdentifier: String
    public let cloneSuffix: String?
    public let signedAt: Date?
    public let addedAt: Date
    public let archiveURL: URL?
    public let isActiveOrPinned: Bool
    public let isReferencedByActiveJob: Bool

    public init(
        recordID: UUID,
        originKind: String,
        bundleIdentifier: String,
        cloneSuffix: String? = nil,
        signedAt: Date? = nil,
        addedAt: Date,
        archiveURL: URL?,
        isActiveOrPinned: Bool = false,
        isReferencedByActiveJob: Bool = false
    ) {
        self.recordID = recordID
        self.originKind = originKind
        self.bundleIdentifier = bundleIdentifier
        self.cloneSuffix = cloneSuffix
        self.signedAt = signedAt
        self.addedAt = addedAt
        self.archiveURL = archiveURL
        self.isActiveOrPinned = isActiveOrPinned
        self.isReferencedByActiveJob = isReferencedByActiveJob
    }

    fileprivate var retentionDate: Date { signedAt ?? addedAt }
    fileprivate var identity: String { Self.normalizedIdentity(bundleIdentifier, cloneSuffix: cloneSuffix) }

    private static func normalizedIdentity(_ bundleIdentifier: String, cloneSuffix: String?) -> String {
        let normalized = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let cloneRange = normalized.range(of: ".clone.") {
            let base = String(normalized[..<cloneRange.lowerBound])
            let suffix = String(normalized[cloneRange.upperBound...])
                .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
            return suffix.isEmpty ? base : "\(base).clone.\(suffix)"
        }
        if let cloneSuffix {
            let suffix = cloneSuffix.trimmingCharacters(in: CharacterSet(charactersIn: ". ")).lowercased()
            if !suffix.isEmpty { return "\(normalized).clone.\(suffix)" }
        }
        return normalized
    }
}

/// Pure planner: returns only superseded signed archive records safe to remove under the policy.
public enum SignedArchiveRetentionPlanner {
    public static func recordsToPrune(
        from artifacts: [SignedArchiveRetentionArtifact],
        policy: SignedArchiveRetentionPolicy
    ) -> [SignedArchiveRetentionArtifact] {
        guard let limit = policy.retainedArchiveCount else { return [] }
        let groups = Dictionary(grouping: artifacts.filter {
            $0.originKind == "signed" && $0.archiveURL != nil
        }, by: \.identity)

        return groups.values.flatMap { group -> [SignedArchiveRetentionArtifact] in
            let newestFirst = group.sorted {
                if $0.retentionDate != $1.retentionDate {
                    return $0.retentionDate > $1.retentionDate
                }
                return $0.recordID.uuidString < $1.recordID.uuidString
            }
            guard newestFirst.count > 1 else { return [] }
            let fileReferenceCounts = Dictionary(
                grouping: newestFirst,
                by: { $0.archiveURL?.standardizedFileURL.path ?? "" }
            )
            .mapValues(\.count)
            return newestFirst.enumerated().compactMap { index, artifact -> SignedArchiveRetentionArtifact? in
                guard let archiveURL = artifact.archiveURL,
                      fileReferenceCounts[archiveURL.standardizedFileURL.path] == 1,
                      index >= limit,
                      !artifact.isActiveOrPinned,
                      !artifact.isReferencedByActiveJob else { return nil }
                return artifact
            }
        }
        .sorted { $0.recordID.uuidString < $1.recordID.uuidString }
    }
}
