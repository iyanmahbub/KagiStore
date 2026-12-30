//
//  ProviderInstallOperation.swift
//  KagiStorePacketTunnel
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import KagiStoreKit

/// Serializes one provider-side InstallationProxy operation and exposes only
/// bounded progress/status metadata to the containing app.
actor ProviderInstallOperation {
    struct Snapshot: Sendable {
        let operationID: UUID?
        let state: String
        let progressFraction: Double?
        let message: String?
        let progressStage: String?
    }

    private var operationID: UUID?
    private var state = "idle"
    private var progressFraction: Double?
    private var message: String?
    private var progressStage: String?
    private var task: Task<Void, Never>?

    func start(
        id: UUID,
        session: RemoteServiceDiscoveryDeviceSession,
        packageURL: URL
    ) -> Bool {
        guard state != "installing", state != "cancelling" else { return false }
        operationID = id
        state = "installing"
        progressFraction = 0
        message = nil
        progressStage = "Preparing transfer"
        task = Task { [weak self] in
            do {
                _ = try await session.installPackage(at: packageURL) { update in
                    guard let value = update.percentComplete,
                        value.isFinite, (0...100).contains(value)
                    else { return }
                    let stage = update.stage ?? "Installing"
                    let rawFraction = value / 100
                    let overallFraction = stage == "Uploading package"
                        ? rawFraction * 0.35
                        : 0.35 + rawFraction * 0.65
                    Task {
                        await self?.update(
                            id: id, stage: stage, fraction: overallFraction)
                    }
                }
                try? FileManager.default.removeItem(at: packageURL)
                await self?.finish(id: id, state: "installed", message: nil)
            } catch is CancellationError {
                try? FileManager.default.removeItem(at: packageURL)
                await self?.finish(id: id, state: "cancelled", message: "The device installation was cancelled.")
            } catch {
                try? FileManager.default.removeItem(at: packageURL)
                await self?.finish(
                    id: id, state: "failed",
                    message: String(error.localizedDescription.prefix(512)))
            }
        }
        return true
    }

    func snapshot(for id: UUID) -> Snapshot {
        guard operationID == id else {
            return Snapshot(
                operationID: id, state: "unknown",
                progressFraction: nil, message: "No matching install operation exists.",
                progressStage: nil)
        }
        return Snapshot(
            operationID: id, state: state,
            progressFraction: progressFraction, message: message,
            progressStage: progressStage)
    }

    func cancelCurrent() {
        guard state == "installing" else { return }
        state = "cancelling"
        task?.cancel()
    }

    func cancelCurrentAndWait() async {
        guard let activeTask = task else { return }
        if state == "installing" { state = "cancelling" }
        activeTask.cancel()
        await activeTask.value
    }

    func cancel(id: UUID) {
        guard operationID == id, state == "installing" else { return }
        state = "cancelling"
        task?.cancel()
    }

    private func update(id: UUID, stage: String, fraction: Double) {
        guard operationID == id, state == "installing" else { return }
        progressStage = String(stage.prefix(80))
        progressFraction = max(progressFraction ?? 0, min(max(fraction, 0), 1))
    }

    private func finish(id: UUID, state: String, message: String?) {
        guard operationID == id else { return }
        self.state = state
        self.message = message
        if state == "installed" { progressFraction = 1 }
        task = nil
    }
}
