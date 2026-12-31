//
//  CoreSigningExecutionJournal.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// In-memory execution journal for Core's staged signing transaction.
///
/// The journal records monotonic stage transitions and the lifecycle of
/// temporary/output artifacts. It contains paths and operation states only;
/// it never stores certificate, private-key, profile, or package contents.
struct CoreSigningExecutionJournal: Sendable {
    enum StageState: String, Sendable, Equatable {
        case planned
        case running
        case completed
        case failed
        case cancelled
    }

    enum ArtifactState: String, Sendable, Equatable {
        case planned
        case created
        case committed
        case removed
        case preserved
        case absent
        case cleanupFailed
    }

    struct StageRecord: Sendable {
        let stage: CoreSigningPlan.Stage
        var state: StageState
        var detail: String?
    }

    struct ArtifactRecord: Sendable {
        let url: URL
        let role: String
        var state: ArtifactState
        var detail: String?
    }

    private(set) var stages: [StageRecord]
    private(set) var artifacts: [ArtifactRecord]

    init(plan: CoreSigningPlan) {
        stages = plan.stages.map {
            StageRecord(stage: $0, state: .planned, detail: nil)
        }
        artifacts = []
    }

    mutating func begin(_ stage: CoreSigningPlan.Stage) {
        update(stage, state: .running, detail: nil)
    }

    mutating func complete(
        _ stage: CoreSigningPlan.Stage,
        detail: String? = nil
    ) {
        update(stage, state: .completed, detail: detail)
    }

    mutating func failCurrent(with error: any Error) {
        guard let index = stages.lastIndex(where: { $0.state == .running }) else { return }
        stages[index].state = error is CancellationError ? .cancelled : .failed
        stages[index].detail = error.localizedDescription
    }

    mutating func recordArtifact(
        _ url: URL,
        role: String,
        state: ArtifactState = .planned,
        detail: String? = nil
    ) {
        let path = url.standardizedFileURL.path
        if let index = artifacts.firstIndex(where: {
            $0.url.standardizedFileURL.path == path && $0.role == role
        }) {
            artifacts[index].state = state
            artifacts[index].detail = detail
        } else {
            artifacts.append(
                ArtifactRecord(url: url, role: role, state: state, detail: detail))
        }
    }

    mutating func updateArtifact(
        _ url: URL,
        role: String,
        state: ArtifactState,
        detail: String? = nil
    ) {
        recordArtifact(url, role: role, state: state, detail: detail)
    }

    var summary: String {
        let stageSummary = stages.map {
            "\($0.stage.rawValue)=\($0.state.rawValue)"
                + ($0.detail.map { " [\($0)]" } ?? "")
        }.joined(separator: ", ")
        let artifactSummary = artifacts.map {
            "\($0.role)=\($0.state.rawValue) (\($0.url.lastPathComponent))"
                + ($0.detail.map { " [\($0)]" } ?? "")
        }.joined(separator: ", ")
        return "stages{\(stageSummary)} artifacts{\(artifactSummary)}"
    }

    private mutating func update(
        _ stage: CoreSigningPlan.Stage,
        state: StageState,
        detail: String?
    ) {
        guard let index = stages.firstIndex(where: { $0.stage == stage }) else { return }
        stages[index].state = state
        stages[index].detail = detail
    }
}
