import Foundation

/// JSON checkpoints per job, written atomically under a directory.
///
/// Checkpoints are what recovery reads: each record carries the job's
/// last known state and step so an interrupted run resumes instead of
/// restarting. Job identifiers are treated as file names and refused
/// when they could escape the directory.
public actor JobCheckpointStore {
    public struct Checkpoint: Codable, Equatable, Sendable {
        public let jobID: String
        public let state: JobState
        public let step: Int
        public let updatedAt: Date

        public init(jobID: String, state: JobState, step: Int,
                    updatedAt: Date = Date()) {
            self.jobID = jobID
            self.state = state
            self.step = step
            self.updatedAt = updatedAt
        }
    }

    public enum CheckpointError: Error, Equatable {
        case unsafeJobID(String)
    }

    private let directory: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(directory: URL) {
        self.directory = directory
    }

    public func save(_ checkpoint: Checkpoint) throws {
        let url = try fileURL(for: checkpoint.jobID)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        let data = try encoder.encode(checkpoint)
        try data.write(to: url, options: .atomic)
    }

    public func load(jobID: String) throws -> Checkpoint? {
        let url = try fileURL(for: jobID)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try decoder.decode(Checkpoint.self, from: data)
    }

    public func all() throws -> [Checkpoint] {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil) else {
            return []
        }
        return try files
            .filter { $0.pathExtension == "json" }
            .compactMap { url in
                guard let data = try? Data(contentsOf: url) else {
                    return nil
                }
                return try decoder.decode(Checkpoint.self, from: data)
            }
            .sorted { $0.jobID < $1.jobID }
    }

    public func remove(jobID: String) throws {
        let url = try fileURL(for: jobID)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    private func fileURL(for jobID: String) throws -> URL {
        guard !jobID.isEmpty,
              !jobID.contains("/"),
              !jobID.contains("\\"),
              jobID != "..",
              !jobID.hasPrefix(".") else {
            throw CheckpointError.unsafeJobID(jobID)
        }
        return directory.appendingPathComponent(jobID + ".json")
    }
}
