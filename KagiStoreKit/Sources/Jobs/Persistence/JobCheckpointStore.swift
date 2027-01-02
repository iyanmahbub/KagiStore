//
//  JobCheckpointStore.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// JSON checkpoints per job, written atomically under a directory.
///
/// Checkpoints are what recovery reads: each record carries the job's
/// last known state and step. Interrupted work is eligible for requeue only
/// when its owner records an explicit safe continuation point. Job IDs are
/// treated as file names and refused when they could escape the directory.
public actor JobCheckpointStore {
    public struct Checkpoint: Codable, Equatable, Sendable {
        public let jobID: String
        public let state: JobState
        public let step: Int
        /// Explicit continuation offset that the job owner has declared
        /// safe to resume without replaying a destructive step.
        public let safeResumeStep: Int?
        /// Non-secret UI label retained so interrupted work can be shown
        /// without persisting the request or credentials needed to replay it.
        public let title: String?
        public let updatedAt: Date
        /// What the installation operation had reached, when the job is one.
        /// Absent for jobs that are not installations and for records written
        /// before this field existed.
        public let operation: OperationSnapshot?

        public init(
            jobID: String, state: JobState, step: Int,
            safeResumeStep: Int? = nil,
            title: String? = nil,
            operation: OperationSnapshot? = nil,
            updatedAt: Date = Date()
        ) {
            self.jobID = jobID
            self.state = state
            self.step = step
            self.safeResumeStep = safeResumeStep
            self.title = title
            self.operation = operation
            self.updatedAt = updatedAt
        }

        /// The installation-relevant part of a checkpoint.
        ///
        /// Deliberately small and secret-free: identity of the target, the stage,
        /// timestamps, the failure's obstacle name, how many attempts ran, the
        /// version a device reported, and the final outcome. No request, URL,
        /// password, token, certificate or pairing payload is stored here.
        public struct OperationSnapshot: Codable, Equatable, Sendable {
            public let bundleIdentifier: String?
            public let deviceUDID: String?
            public let route: String?
            /// `InstallOperationState` raw value; stored as text so the journal
            /// stays readable and does not depend on the enum's stability.
            public let stage: String
            public let startedAt: Date
            public let updatedAt: Date
            /// The obstacle's stable name, or `unmapped` when none matched.
            public let obstacle: String?
            public let recoveryAction: String?
            public let recoveryAttempts: Int
            public let deviceReportedVersion: String?
            public let outcome: String?

            public init(
                bundleIdentifier: String?,
                deviceUDID: String?,
                route: String?,
                stage: String,
                startedAt: Date,
                updatedAt: Date,
                obstacle: String? = nil,
                recoveryAction: String? = nil,
                recoveryAttempts: Int = 0,
                deviceReportedVersion: String? = nil,
                outcome: String? = nil
            ) {
                self.bundleIdentifier = bundleIdentifier
                self.deviceUDID = deviceUDID
                self.route = route
                self.stage = stage
                self.startedAt = startedAt
                self.updatedAt = updatedAt
                self.obstacle = obstacle
                self.recoveryAction = recoveryAction
                self.recoveryAttempts = recoveryAttempts
                self.deviceReportedVersion = deviceReportedVersion
                self.outcome = outcome
            }

            /// Whether an interrupted operation at this stage was already past a
            /// step that must not be replayed without checking its prerequisites.
            public var needsPrerequisiteCheck: Bool {
                switch stage {
                case "signing", "verifyingPackage", "prepared", "handingOff", "handedOff",
                    "awaitingDeviceEvidence":
                    return true
                default:
                    return false
                }
            }
        }
    }

    public enum CheckpointError: Error, Equatable {
        case unsafeJobID(String)
        case unsafeCheckpointFile(String)
        case unsafeDirectory
        case invalidStep(String)
    }

    private let directory: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(directory: URL) {
        self.directory = directory
    }

    public func save(_ checkpoint: Checkpoint) throws {
        try validateStep(checkpoint)
        try validateDirectory()
        let url = try fileURL(for: checkpoint.jobID)
        try validateCheckpointFile(url)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        let data = try encoder.encode(checkpoint)
        try data.write(to: url, options: .atomic)
    }

    public func load(jobID: String) throws -> Checkpoint? {
        try validateDirectory()
        let url = try fileURL(for: jobID)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        try validateCheckpointFile(url)
        let data = try Data(contentsOf: url)
        let checkpoint = try decoder.decode(Checkpoint.self, from: data)
        try validateStep(checkpoint)
        guard
            try fileURL(for: checkpoint.jobID).standardizedFileURL
                == url.standardizedFileURL
        else {
            throw CheckpointError.unsafeJobID(checkpoint.jobID)
        }
        return checkpoint
    }

    public func all() throws -> [Checkpoint] {
        try validateDirectory()
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        let files = try FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil)
        return
            try files
            .filter {
                $0.pathExtension == "json"
                    && !$0.lastPathComponent.hasPrefix(".")
            }
            .map { url in
                try validateCheckpointFile(url)
                let data = try Data(contentsOf: url)
                let checkpoint = try decoder.decode(Checkpoint.self, from: data)
                try validateStep(checkpoint)
                guard
                    try fileURL(for: checkpoint.jobID).standardizedFileURL
                        == url.standardizedFileURL
                else {
                    throw CheckpointError.unsafeJobID(checkpoint.jobID)
                }
                return checkpoint
            }
            .sorted { $0.jobID < $1.jobID }
    }

    public func remove(jobID: String) throws {
        try validateDirectory()
        let url = try fileURL(for: jobID)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    private func validateStep(_ checkpoint: Checkpoint) throws {
        guard checkpoint.step >= 0,
            checkpoint.safeResumeStep.map({ $0 >= 0 && $0 <= checkpoint.step }) ?? true
        else {
            throw CheckpointError.invalidStep(checkpoint.jobID)
        }
        if let title = checkpoint.title,
            title.utf8.count > 240
                || title.unicodeScalars.contains(where: {
                    CharacterSet.controlCharacters.contains($0)
                })
        {
            throw CheckpointError.invalidStep(checkpoint.jobID)
        }
    }

    private func validateDirectory() throws {
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        let values = try directory.resourceValues(
            forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw CheckpointError.unsafeDirectory
        }
    }

    private func validateCheckpointFile(_ url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let values = try url.resourceValues(
            forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw CheckpointError.unsafeCheckpointFile(url.lastPathComponent)
        }
    }

    private func fileURL(for jobID: String) throws -> URL {
        guard !jobID.isEmpty,
            jobID.utf8.count <= 128,
            !jobID.contains("/"),
            !jobID.contains("\\"),
            jobID != "..",
            !jobID.hasPrefix("."),
            !jobID.unicodeScalars.contains(where: {
                CharacterSet.controlCharacters.contains($0)
            })
        else {
            throw CheckpointError.unsafeJobID(jobID)
        }
        return directory.appendingPathComponent(jobID + ".json")
    }
}
