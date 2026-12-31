//
//  ProviderInstallOperation.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CryptoKit
import Foundation
import KagiStoreKit

/// Serializes one provider-side InstallationProxy operation and exposes only
/// bounded progress/status metadata to the containing app.
actor ProviderInstallOperation {
    private enum OperationError: Error {
        case recoveryJournalUnavailable
    }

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
    private var remoteStagingPath: String?
    private var deviceUDID: String?
    private var task: Task<Void, Never>?
    private let journal: RemotePairingInstallRecoveryJournal?
    private var journalIsValid = true

    init(journal: RemotePairingInstallRecoveryJournal? = RemotePairingInstallRecoveryJournal()) {
        self.journal = journal
    }

    func restore(for session: RemoteServiceDiscoveryDeviceSession) {
        guard let journal else {
            journalIsValid = false
            operationID = nil
            deviceUDID = session.deviceUDID
            state = "recovery-unavailable"
            remoteStagingPath = nil
            progressFraction = nil
            progressStage = nil
            message = "The shared recovery journal is unavailable."
            return
        }
        do {
            guard let entry = try journal.load(deviceUDID: session.deviceUDID) else {
                operationID = nil
                deviceUDID = session.deviceUDID
                state = "idle"
                progressFraction = nil
                progressStage = nil
                remoteStagingPath = nil
                message = nil
                journalIsValid = true
                return
            }
            operationID = entry.operationID
            deviceUDID = entry.deviceUDID
            state =
                ["installing", "cancelling"].contains(entry.state)
                ? "interrupted" : entry.state
            progressFraction = entry.progressFraction
            progressStage = entry.progressStage
            remoteStagingPath = entry.remoteStagingPath
            message = entry.message
            journalIsValid = true
            if state == "interrupted" {
                var interrupted = entry
                interrupted.state = "interrupted"
                interrupted.message =
                    "The provider stopped before a terminal installation result was recorded. Verify the app on the device before retrying."
                self.message = interrupted.message
                try journal.save(interrupted)
            }
        } catch {
            journalIsValid = false
            operationID = nil
            deviceUDID = session.deviceUDID
            state = "recovery-unavailable"
            remoteStagingPath = nil
            progressFraction = nil
            progressStage = nil
            message = "The shared recovery journal is unreadable; device installation is disabled."
        }
    }

    func start(
        id: UUID,
        session: RemoteServiceDiscoveryDeviceSession,
        packageURL: URL,
        bundleIdentifier: String?
    ) throws -> Bool {
        // An interrupted operation is not a safe predecessor for a new
        // install, even when no remote staging path was recorded: the device
        // may already have accepted InstallationProxy's Install command.
        // Only a fresh/known terminal state may be replaced in the journal.
        guard ["idle", "installed", "failed", "cancelled", "abandoned"].contains(state)
        else { return false }
        guard journalIsValid, let journal else {
            throw OperationError.recoveryJournalUnavailable
        }
        let entry = RemotePairingInstallRecoveryJournal.Entry(
            operationID: id,
            deviceUDID: session.deviceUDID,
            stagedFileName: packageURL.lastPathComponent,
            artifactSHA256: try Self.digest(of: packageURL),
            bundleIdentifier: bundleIdentifier)
        try journal.save(entry)
        operationID = id
        deviceUDID = session.deviceUDID
        remoteStagingPath = nil
        state = "installing"
        progressFraction = 0
        message = nil
        progressStage = "Preparing transfer"
        task = Task { [operation = self] in
            do {
                let installResult = try await session.installPackage(
                    at: packageURL,
                    progress: { update in
                        guard let value = update.percentComplete,
                            value.isFinite, (0...100).contains(value)
                        else { return }
                        let stage = update.stage ?? "Installing"
                        let rawFraction = value / 100
                        let overallFraction =
                            stage == "Uploading package"
                            ? rawFraction * 0.35
                            : 0.35 + rawFraction * 0.65
                        Task {
                            await operation.update(
                                id: id, stage: stage, fraction: overallFraction)
                        }
                    },
                    stagingPath: { path in
                        await operation.recordStagingPath(id: id, path: path)
                    })
                if installResult.stagingFileRemoved {
                    await operation.clearStagingPath(id: id)
                }
                try? FileManager.default.removeItem(at: packageURL)
                await operation.finish(id: id, state: "installed", message: nil)
            } catch is CancellationError {
                // Cancelling the host-side stream does not prove that the
                // device stopped InstallationProxy. Keep any remote staging
                // path and record an interrupted outcome until the device can
                // be reconciled; never report local task cancellation as a
                // confirmed device-side terminal state.
                try? FileManager.default.removeItem(at: packageURL)
                await operation.finish(
                    id: id,
                    state: "interrupted",
                    message:
                        "Cancellation was requested, but device-side completion was not confirmed. Verify the app on the device before retrying."
                )
            } catch let error as RemoteServiceDiscoveryInstallationProxyClient.InstallError {
                try? FileManager.default.removeItem(at: packageURL)
                if case .outcomeUnknown(let detail) = error {
                    // InstallationProxy may still be consuming the remote IPA.
                    // Do not classify a lost post-Install response as terminal
                    // failure: recovery must retain the staging path and block
                    // another install until the user/device resolves the state.
                    await operation.finish(
                        id: id,
                        state: "interrupted",
                        message: "The device install outcome is unknown: \(detail). Verify the app on the device before retrying.")
                } else {
                    await operation.finish(
                        id: id, state: "failed",
                        message: String(describing: error).prefix(512).description)
                }
            } catch {
                try? FileManager.default.removeItem(at: packageURL)
                await operation.finish(
                    id: id, state: "failed",
                    message: String(error.localizedDescription.prefix(512)))
            }
        }
        return true
    }

    func cleanupInterruptedStaging(
        using session: RemoteServiceDiscoveryDeviceSession
    ) async -> Bool {
        guard let journal else { return true }
        let loaded: RemotePairingInstallRecoveryJournal.Entry?
        do {
            loaded = try journal.load(deviceUDID: session.deviceUDID)
        } catch {
            return false
        }
        guard let entry = loaded, let remoteStagingPath = entry.remoteStagingPath else {
            return true
        }
        guard entry.deviceUDID.caseInsensitiveCompare(session.deviceUDID) == .orderedSame,
            ["failed", "cancelled", "installed", "abandoned"].contains(state)
        else {
            // An interrupted operation may still be consuming the remote IPA.
            // Keep its exact path in the journal and block a new install until
            // a terminal device outcome is established.
            return false
        }

        do {
            try await session.removeStagedPackage(at: remoteStagingPath)
            self.remoteStagingPath = nil
            persist(state: state, message: message)
            return true
        } catch {
            // Keep the exact path in the journal for the next authenticated session.
            return false
        }
    }

    private func clearStagingPath(id: UUID) {
        guard operationID == id, state == "installing" else { return }
        remoteStagingPath = nil
        persist(state: state, message: nil)
    }

    private func recordStagingPath(id: UUID, path: String?) {
        guard operationID == id, state == "installing" else { return }
        remoteStagingPath = path
        persist(state: state, message: message)
    }

    /// Resolves an interrupted operation only after an explicit user
    /// confirmation that InstallationProxy is no longer running on-device.
    /// This never upgrades the unknown install outcome to success.
    func resolveInterrupted(
        id: UUID,
        session: RemoteServiceDiscoveryDeviceSession
    ) async throws -> Snapshot {
        guard operationID == id, state == "interrupted", task == nil,
            deviceUDID?.caseInsensitiveCompare(session.deviceUDID) == .orderedSame
        else { throw OperationError.recoveryJournalUnavailable }

        state = "abandoned"
        message =
            "The user confirmed that no installation is still running. The final install outcome remains unknown; verify the app on the device."
        persist(state: state, message: message)
        guard journalIsValid else { throw OperationError.recoveryJournalUnavailable }

        if !(await cleanupInterruptedStaging(using: session)) {
            message =
                "The install outcome remains unknown. Remote staging cleanup is pending and will be retried on the next authenticated session."
            persist(state: state, message: message)
        }
        return snapshot(for: id)
    }

    func canInstall() -> Bool {
        journal != nil && journalIsValid
            && ["idle", "installed", "failed", "cancelled", "abandoned"].contains(state)
    }

    func isBusy() -> Bool {
        state == "installing" || state == "cancelling"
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
        persist(state: state, message: "Cancellation requested.")
        task?.cancel()
    }

    func cancelCurrentAndWait() async {
        guard let activeTask = task else { return }
        if state == "installing" {
            state = "cancelling"
            persist(state: state, message: "Provider shutdown requested cancellation.")
        }
        activeTask.cancel()
        await activeTask.value
    }

    func cancel(id: UUID) {
        guard operationID == id, state == "installing" else { return }
        state = "cancelling"
        persist(state: state, message: "Cancellation requested.")
        task?.cancel()
    }

    private func update(id: UUID, stage: String, fraction: Double) {
        guard operationID == id, state == "installing" else { return }
        progressStage = String(stage.prefix(80))
        progressFraction = max(progressFraction ?? 0, min(max(fraction, 0), 1))
        persist(state: state, message: message)
    }

    private func finish(id: UUID, state: String, message: String?) {
        guard operationID == id else { return }
        self.state = state
        self.message = message
        if state == "installed" { progressFraction = 1 }
        task = nil
        persist(state: state, message: message)
    }

    private func persist(state: String, message: String?) {
        guard let journal, let currentID = operationID, let deviceUDID else {
            journalIsValid = false
            return
        }
        do {
            guard var updated = try journal.load(deviceUDID: deviceUDID),
                updated.operationID == currentID
            else {
                journalIsValid = false
                self.message =
                    self.message
                    ?? "The recovery journal no longer matches this device operation."
                // If the remote staging path cannot be durably recorded, stop
                // the active transfer. Continuing could leave an untracked IPA
                // on the device with no safe recovery/cleanup reference.
                task?.cancel()
                return
            }
            updated.state = state
            updated.progressFraction = progressFraction ?? updated.progressFraction
            updated.progressStage = progressStage ?? updated.progressStage
            updated.remoteStagingPath = remoteStagingPath
            updated.message = message
            try journal.save(updated)
        } catch {
            journalIsValid = false
            self.message =
                self.message
                ?? "The recovery journal could not be updated. This operation may require manual device verification."
            // Fail closed if persistence fails while the install task is
            // active; its cancellation path preserves remote staging.
            task?.cancel()
        }
    }

    private static func digest(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = CryptoKit.SHA256()
        while let data = try handle.read(upToCount: 1_048_576), !data.isEmpty {
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
