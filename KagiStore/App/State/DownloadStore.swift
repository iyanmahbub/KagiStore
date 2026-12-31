//
//  DownloadStore.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import SwiftUI
import KagiStoreKit
#if canImport(ActivityKit) && os(iOS)
    @preconcurrency import ActivityKit
#endif

/// Bridges the download queue and the install pipeline into one observable
/// list for the Downloads screen.
@MainActor
final class DownloadStore: ObservableObject {
    /// One visible row.
    struct Item: Identifiable, Equatable {
        let id: UUID
        let title: String
        var createdAt: Date = Date()
        var state: DownloadState
        /// Present for install jobs rather than plain downloads.
        var installProgress: InstallProgress?
        let isInstall: Bool
        /// Shared batch identifier for correct partial-completion reporting.
        var signingBatchID: UUID? = nil
        var signingBatchItemID: UUID? = nil
        /// Transfer rate over the recent sampling window, bytes per second.
        var speed: Double?
        /// Estimated seconds left at the current rate, when known.
        var eta: TimeInterval?
        /// Retry is available only while the original in-memory request exists.
        var canRetry = false
        /// Set for pipeline rows; queue completion is not necessarily device installation.
        var deliveryChannel: InstallRequest.Channel? = nil
        /// Transport-neutral guidance from the attempt, not persisted to disk.
        var installDiagnostic: InstallDiagnostic? = nil
        /// Stage, evidence, obstacle and recovery for this installation attempt.
        var installOperation: InstallOperation? = nil
        /// Precise completion semantics for the selected delivery channel.
        var completionNotice: String? = nil
        /// Set only after the completed IPA is indexed in the Library.
        var libraryBundleIdentifier: String? = nil
        /// The exact package was already present; no Library replacement occurred.
        var libraryPackageWasAlreadyPresent = false
        /// Import/index error; the completed download remains available to retry.
        var libraryImportError: String? = nil
        /// Canonical source-feed provenance, not the possibly signed artifact URL.
        var libraryOrigin: LibraryEntry.Origin? = nil
        var librarySourceProvenance: LibraryEntry.SourceProvenance? = nil
        var expectedBundleIdentifier: String? = nil
        var expectedVersion: String? = nil
        var releaseChannel: String? = nil
        /// Persisted terminal outcome retained when the runtime state is reconstructed.
        var restoredHistoryState: String? = nil
    }

    struct SigningBatchSummary: Identifiable {
        let id: UUID
        let total: Int
        let succeeded: Int
        let failed: Int
        let cancelled: Int
        let active: Int

        var isComplete: Bool { active == 0 }
        var isSuccessful: Bool { isComplete && total > 0 && succeeded == total }
        var statusText: String {
            if !isComplete {
                return "\(succeeded) of \(total) complete · \(active) remaining"
            }
            if isSuccessful {
                return "All \(total) packages signed"
            }
            return "Partial batch · \(succeeded) signed, \(failed) failed, \(cancelled) cancelled"
        }
    }

    /// Bound persisted operation history while leaving active rows untouched.
    private static let historyLimit = 500

    private enum HistoryState: String, Codable {
        case finished
        case failed
        case cancelled
        case interrupted
        case completed
    }

    private struct HistoryRecord: Codable {
        let id: UUID
        let title: String
        var createdAt: Date? = nil
        let state: HistoryState
        let destination: URL?
        let isInstall: Bool
        let deliveryChannel: InstallRequest.Channel?
        let signingBatchID: UUID?
        let signingBatchItemID: UUID?
        var libraryBundleIdentifier: String? = nil
        var libraryPackageWasAlreadyPresent: Bool? = nil
        var libraryImportError: String? = nil
        var libraryOrigin: LibraryEntry.Origin? = nil
        var librarySourceProvenance: LibraryEntry.SourceProvenance? = nil
        var expectedBundleIdentifier: String? = nil
        var expectedVersion: String? = nil
        var releaseChannel: String? = nil
    }

    @Published private(set) var items: [Item] = [] {
        didSet { rebuildSearchActivitySnapshot() }
    }
    @Published private(set) var installQueueNotice: String?
    @Published private(set) var signingHistory: [SigningHistoryRecord] = [] {
        didSet { rebuildSearchActivitySnapshot() }
    }
    /// Changes only when queue rows or signing history alter searchable activity.
    @Published private(set) var searchActivityRevision: UInt64 = 0
    private(set) var searchActivitySnapshot: [SearchActivityRecord] = []
    @Published private(set) var isSigningHistoryLoaded = false
    @Published private(set) var signingHistoryNotice: String?
    @Published private(set) var signingBatchNotice: String?
    /// App composition may hand a completed plain download to an opted-in
    /// follow-up workflow; queue ownership remains in this store.
    var onCompletedDownload: ((URL, String) -> Void)?

    private let manager: DownloadManager
    private let log: StoreLog
    private let historyURL: URL
    private let novaDNSDynamicEnabled: @MainActor () -> Bool
    private let novaDNSDynamicClient: NovaDNSDynamicClient
    private let installRetryPolicy: RetryPolicy
    private var novaDNSDynamicTasks: [UUID: Task<Void, Never>] = [:]
    private var installQueue: InstallQueue?
    private var signingHistoryStore: SigningHistoryStore?
    private var recordedSigningHistoryIDs: Set<UUID> = []
    private var signingBatchOrder: [UUID] = []
    private var installRequests: [UUID: InstallRequest] = [:]
    private var installAttempts: [UUID: Int] = [:]
    private var observed: Set<UUID> = []
    private var reservedDownloadDestinations: Set<URL> = []
    private var interruptedHistoryIDs: Set<UUID> = []
    private var completedHistoryIDs: Set<UUID> = []
    /// Recent progress samples per download, for rate estimation.
    private var samples: [UUID: [(date: Date, received: Int64)]] = [:]
    #if canImport(ActivityKit) && os(iOS)
        private var liveActivities: [UUID: Activity<DownloadActivityAttributes>] = [:]
    #endif

    init(
        manager: DownloadManager, log: StoreLog = .shared,
        historyURL: URL? = nil,
        novaDNSDynamicEnabled: @escaping @MainActor () -> Bool = { false },
        novaDNSDynamicClient: NovaDNSDynamicClient = NovaDNSDynamicClient(),
        installRetryPolicy: RetryPolicy = RetryPolicy()
    ) {
        self.manager = manager
        self.log = log
        self.novaDNSDynamicEnabled = novaDNSDynamicEnabled
        self.novaDNSDynamicClient = novaDNSDynamicClient
        self.installRetryPolicy = installRetryPolicy
        self.historyURL =
            historyURL
            ?? AppEnvironment.workspaceDirectory
            .appendingPathComponent("download-history.json")
        restoreHistory()
        rebuildSearchActivitySnapshot()
        #if canImport(ActivityKit) && os(iOS)
            liveActivities = [:]
            let previousActivities = Activity<DownloadActivityAttributes>.activities
            Task {
                for activity in previousActivities {
                    let old = activity.content.state
                    let interrupted = DownloadActivityAttributes.ContentState(
                        title: old.title,
                        detail: "Interrupted",
                        progress: old.progress,
                        receivedBytes: old.receivedBytes,
                        totalBytes: old.totalBytes,
                        speedBytesPerSecond: nil,
                        isInstall: old.isInstall)
                    await activity.end(
                        ActivityContent(state: interrupted, staleDate: nil),
                        dismissalPolicy: .immediate)
                }
            }
        #endif
    }

    /// Rebuilds the immutable search projection only when its source collections change.
    /// Paths, download URLs and raw diagnostics are intentionally excluded.
    private func rebuildSearchActivitySnapshot() {
        var byID: [String: SearchActivityRecord] = [:]
        for item in items {
            let provenance = item.librarySourceProvenance
            let searchableText = [
                item.title, item.libraryBundleIdentifier,
                provenance?.appRecordID, provenance?.version,
            ].compactMap { $0 }.joined(separator: " ")
            byID[item.id.uuidString] = SearchActivityRecord(
                id: item.id.uuidString,
                title: item.title,
                searchableText: searchableText,
                status: Self.searchActivityStatus(item),
                updatedAt: item.createdAt)
        }
        for record in signingHistory {
            let title = record.displayName ?? record.packageName
            let searchableText = [
                record.packageName, record.displayName, record.bundleIdentifier,
                record.version, record.sourceProvenance?.feedID.host,
                record.sourceProvenance?.appRecordID, record.sourceProvenance?.version,
                record.sourceProvenance?.linkID, record.certificateName, record.presetName,
                record.deliveryStatus?.displayName,
            ].compactMap { $0 }.joined(separator: " ")
            let status = [record.outcome.rawValue, record.deliveryStatus?.displayName]
                .compactMap { $0 }.joined(separator: " · ")
            byID[record.id.uuidString] = SearchActivityRecord(
                id: record.id.uuidString, title: title, searchableText: searchableText,
                status: status, updatedAt: record.signedAt)
        }
        searchActivitySnapshot = byID.values.sorted {
            if $0.updatedAt != $1.updatedAt {
                return ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast)
            }
            return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
        }
        searchActivityRevision &+= 1
    }

    private static func searchActivityStatus(_ item: Item) -> String {
        switch item.state {
        case .queued: return "Queued"
        case .running: return "In progress"
        case .paused: return "Paused"
        case .verifying: return "Verifying package"
        case .finished:
            guard item.isInstall else {
                return item.libraryBundleIdentifier == nil ? "Downloaded" : "Stored in Library"
            }
            switch item.deliveryChannel {
            case .some(.export): return "Signed IPA exported · not installed"
            case .some(.ota): return "OTA handoff accepted · installation unconfirmed"
            case .some(.tunnel):
                return item.completionNotice?.hasPrefix("InstallationProxy confirmed") == true
                    ? "Installed on paired device" : "Device installation unconfirmed"
            case .none: return "Delivery stage finished · verify result"
            }
        case .failed:
            switch item.restoredHistoryState {
            case "completed": return "Completed previously · verify result"
            case "interrupted": return "Interrupted · not replayed"
            default: return "Failed"
            }
        case .cancelled: return "Cancelled"
        }
    }

    /// Rows currently transferring or waiting.
    var activeCount: Int {
        items.filter { $0.state.isActive }.count
    }

    var signingBatchSummaries: [SigningBatchSummary] {
        Self.makeBatchSummaries(items: items, order: signingBatchOrder)
    }

    static func makeBatchSummaries(items: [Item], order: [UUID]) -> [SigningBatchSummary] {
        let grouped = Dictionary(
            grouping: items.compactMap { item -> (UUID, Item)? in
                guard let batchID = item.signingBatchID else { return nil }
                return (batchID, item)
            }, by: { $0.0 })
        return order.reversed().compactMap { batchID in
            guard let attempts = grouped[batchID]?.map(\.1), !attempts.isEmpty else { return nil }
            let byLogicalItem = Dictionary(grouping: attempts) {
                $0.signingBatchItemID ?? $0.id
            }
            let finalAttempts = byLogicalItem.values.compactMap(\.last)
            let succeeded = finalAttempts.filter {
                if case .finished = $0.state { return true }; return false
            }.count
            let failed = finalAttempts.filter {
                if case .failed = $0.state { return true }; return false
            }.count
            let cancelled = finalAttempts.filter { $0.state == .cancelled }.count
            let active = finalAttempts.filter { $0.state.isActive }.count
            return SigningBatchSummary(
                id: batchID, total: finalAttempts.count,
                succeeded: succeeded, failed: failed,
                cancelled: cancelled, active: active)
        }
    }

    static func failedRetryIDs(in items: [Item], batchID: UUID) -> [UUID] {
        items.compactMap { item in
            guard item.signingBatchID == batchID, item.canRetry,
                case .failed = item.state
            else { return nil }
            return item.id
        }
    }

    func retryFailedSigningBatch(_ batchID: UUID) {
        let failedIDs = Self.failedRetryIDs(in: items, batchID: batchID)
        failedIDs.forEach { retry(id: $0) }
    }

    var hasFailures: Bool {
        items.contains {
            if case .failed = $0.state { return true }
            return false
        }
    }

    func configureInstallQueue(_ queue: InstallQueue) {
        installQueue = queue
    }

    func configureSigningHistory(_ store: SigningHistoryStore) {
        signingHistoryStore = store
    }

    func reportSigningBatchIssue(_ message: String) {
        signingBatchNotice = message
    }

    func loadSigningHistory() async {
        guard let signingHistoryStore else {
            isSigningHistoryLoaded = true
            return
        }
        do {
            signingHistory = try await signingHistoryStore.load()
            signingHistoryNotice = await signingHistoryStore.statusMessage()
        } catch {
            signingHistoryNotice =
                await signingHistoryStore.statusMessage()
                ?? "Signing history could not be loaded safely."
        }
        isSigningHistoryLoaded = true
    }

    func deleteSigningHistoryRecord(_ id: UUID) {
        guard let signingHistoryStore else { return }
        Task { [weak self] in
            do {
                try await signingHistoryStore.remove(ids: [id])
                let updated = try await signingHistoryStore.snapshot()
                await MainActor.run {
                    self?.signingHistory = updated
                    self?.signingHistoryNotice = nil
                }
            } catch {
                await MainActor.run {
                    self?.signingHistoryNotice = "Signing history could not be updated safely."
                }
            }
        }
    }

    func clearSigningHistory() {
        guard let signingHistoryStore else { return }
        Task { [weak self] in
            do {
                try await signingHistoryStore.clear()
                await MainActor.run {
                    self?.signingHistory = []
                    self?.signingHistoryNotice = nil
                }
            } catch {
                await MainActor.run {
                    self?.signingHistoryNotice = "Signing history could not be cleared."
                }
            }
        }
    }

    /// Performs startup recovery before new installs are admitted and
    /// publishes any interruption or persistence warning for the UI.
    func prepareInstallQueue() async {
        guard let installQueue else { return }
        await installQueue.prepareForStartup()
        installQueueNotice = await installQueue.statusMessage()
        let recovered = await installQueue.recoveredJobs()
        var insertedRecoveredRow = false
        for record in recovered {
            guard let id = UUID(uuidString: record.id),
                !items.contains(where: { $0.id == id })
            else { continue }
            let message: String
            switch record.state {
            case .completed:
                if let operation = record.operation,
                    operation.stage == InstallOperationState.deviceReported.rawValue,
                    let bundleIdentifier = operation.bundleIdentifier,
                    let version = operation.deviceReportedVersion
                {
                    message = "The paired device app listing confirmed \(bundleIdentifier) \(version)."
                } else {
                    message = "This install completed in a previous session. Verify the package and device state before retrying."
                }
                completedHistoryIDs.insert(id)
            case .failed:
                message = "This install failed in a previous session. Review it and submit again if needed."
            case .cancelled:
                message = "This install was cancelled in a previous session."
            case .interrupted, .queued, .preparing, .running, .verifying, .retryPending:
                message = "This install was interrupted by the previous session and was not replayed. Review it and submit again."
                interruptedHistoryIDs.insert(id)
            }
            let recoveredOperation = Self.recoveredInstallOperation(
                record: record, id: id)
            items.append(
                Item(
                    id: id, title: record.title,
                    state: .failed(message), installProgress: nil,
                    isInstall: true, speed: nil, eta: nil,
                    canRetry: false,
                    installOperation: recoveredOperation,
                    completionNotice: recoveredOperation == nil
                        ? nil : record.operation?.outcome))
            insertedRecoveredRow = true
        }
        if insertedRecoveredRow { persistHistory() }
    }

    private static func recoveredInstallOperation(
        record: JobRecoveryCoordinator.RecoveredJob,
        id: UUID
    ) -> InstallOperation? {
        guard let snapshot = record.operation else { return nil }
        let parsedState = InstallOperationState(rawValue: snapshot.stage) ?? .failed
        let state: InstallOperationState
        let evidence: InstallEvidence
        if parsedState == .deviceReported,
            let bundleIdentifier = snapshot.bundleIdentifier,
            let version = snapshot.deviceReportedVersion,
            !version.isEmpty
        {
            state = .deviceReported
            evidence = .deviceReported(bundleIdentifier: bundleIdentifier, version: version)
        } else if parsedState == .deviceReported {
            // A device-reported stage without its bundle/version evidence is not
            // sufficient to restore an installed claim.
            state = .failed
            evidence = .none
        } else {
            state = parsedState
            evidence = .none
        }
        return InstallOperation(
            id: id,
            title: record.title,
            bundleIdentifier: snapshot.bundleIdentifier,
            deviceUDID: snapshot.deviceUDID,
            route: snapshot.route,
            startedAt: snapshot.startedAt,
            state: state,
            evidence: evidence,
            attempts: max(1, snapshot.recoveryAttempts + 1))
    }

    func hasConfirmedDeviceInstallHistory(operationID: UUID) -> Bool {
        guard let item = items.first(where: { $0.id == operationID }),
            let operation = item.installOperation
        else { return false }
        return operation.state == .deviceReported
            && operation.deviceReportedVersion != nil
    }

    /// Commits an interrupted install as completed only after the live
    /// provider journal and a fresh device app listing agree on target + bundle.
    func confirmRecoveredDeviceInstall(
        operationID: UUID,
        deviceUDID: String,
        bundleIdentifier: String,
        version: String
    ) async -> Bool {
        await prepareInstallQueue()
        guard let installQueue,
            let index = items.firstIndex(where: { $0.id == operationID })
        else { return false }

        var recoveredOperation = InstallOperation(
            id: operationID,
            title: items[index].title,
            bundleIdentifier: bundleIdentifier,
            deviceUDID: deviceUDID,
            route: InstallRequest.Channel.tunnel.rawValue,
            state: .awaitingDeviceEvidence)
        guard
            recoveredOperation.recordDeviceReport(
                bundleIdentifier: bundleIdentifier, version: version)
        else { return false }

        do {
            let confirmed = try await installQueue.confirmRecoveredDeviceInstall(
                operationID: operationID,
                deviceUDID: deviceUDID,
                bundleIdentifier: bundleIdentifier,
                version: version)
            guard confirmed else { return false }

            var item = items[index]
            item.installOperation = recoveredOperation
            item.completionNotice =
                "InstallationProxy completed and the live device app listing reports \(bundleIdentifier) \(version)."
            items[index] = item
            completedHistoryIDs.insert(operationID)
            interruptedHistoryIDs.remove(operationID)
            persistHistory()
            installQueueNotice = await installQueue.statusMessage()
            return true
        } catch {
            installQueueNotice =
                "The recovered installation could not be committed to history: \(error.localizedDescription)"
            return false
        }
    }

    /// Rebuilds visible rows for queue entries accepted by safe startup recovery.
    func restorePersistentDownloads() async {
        for (request, state) in await manager.snapshot() where !items.contains(where: { $0.id == request.id }) {
            let title = request.displayTitle ?? request.suggestedName
            items.append(
                Item(
                    id: request.id, title: title, state: state, installProgress: nil,
                    isInstall: false, speed: nil, eta: nil,
                    libraryOrigin: request.libraryOrigin,
                    librarySourceProvenance: request.sourceProvenance,
                    expectedBundleIdentifier: request.expectedBundleIdentifier,
                    expectedVersion: request.expectedVersion,
                    releaseChannel: request.releaseChannel))
            await observe(id: request.id, title: title)
        }
    }

    /// Starts a plain download with progress observation.
    ///
    /// Returns the integrity refusal when the transfer never started. The row
    /// still appears — carrying the reason — because a tap that vanishes is
    /// indistinguishable from a broken button, but the caller gets the refusal
    /// so the surface the user tapped can explain it there.
    @discardableResult
    func enqueueDownload(
        url: URL, title: String,
        expectedChecksum: String? = nil,
        expectedSize: Int64? = nil,
        releaseChannel: String? = nil,
        libraryOrigin: LibraryEntry.Origin? = nil,
        librarySourceProvenance: LibraryEntry.SourceProvenance? = nil,
        expectedBundleIdentifier: String? = nil,
        expectedVersion: String? = nil
    ) async -> DownloadIntegrityPolicy.Refusal? {
        let destination = reserveDownloadDestination(named: url.lastPathComponent)
        let request = DownloadRequest(
            url: url, destination: destination,
            expectedChecksum: expectedChecksum,
            expectedSize: expectedSize, displayTitle: title,
            libraryOrigin: libraryOrigin,
            sourceProvenance: librarySourceProvenance,
            releaseChannel: releaseChannel,
            expectedBundleIdentifier: expectedBundleIdentifier,
            expectedVersion: expectedVersion)
        // The queue refuses a digest-less source row on its own; asking here as
        // well keeps the refusal attached to the surface that started it.
        if case .refused(let refusal) = DownloadIntegrityPolicy.standard.verdict(for: request) {
            reservedDownloadDestinations.remove(destination)
            items.append(
                Item(
                    id: request.id, title: title, state: .failed(refusal.detail),
                    installProgress: nil, isInstall: false, speed: nil, eta: nil,
                    libraryOrigin: libraryOrigin,
                    librarySourceProvenance: librarySourceProvenance,
                    expectedBundleIdentifier: expectedBundleIdentifier,
                    expectedVersion: expectedVersion,
                    releaseChannel: releaseChannel))
            return refusal
        }
        let id = await manager.enqueue(request)
        if let existing = items.first(where: { $0.id == id }) {
            // The actor admitted an identical source/release request. Preserve
            // its original title/provenance and show one actionable row.
            reservedDownloadDestinations.remove(destination)
            await observe(id: id, title: existing.title)
            return nil
        }
        items.append(
            Item(
                id: id, title: title, state: .queued,
                installProgress: nil, isInstall: false, speed: nil, eta: nil,
                libraryOrigin: libraryOrigin,
                librarySourceProvenance: librarySourceProvenance,
                expectedBundleIdentifier: expectedBundleIdentifier,
                expectedVersion: expectedVersion,
                releaseChannel: releaseChannel))
        await observe(id: id, title: title)
        return nil
    }

    private func reserveDownloadDestination(named name: String) -> URL {
        let directory = AppEnvironment.workspaceDirectory
            .appendingPathComponent("Downloads", isDirectory: true)
        let proposedName = URL(fileURLWithPath: name).lastPathComponent
        let safeName =
            proposedName.isEmpty || proposedName == "." || proposedName == ".."
            ? "download.bin" : proposedName
        let original = directory.appendingPathComponent(safeName)
        guard
            FileManager.default.fileExists(atPath: original.path)
                || reservedDownloadDestinations.contains(original)
        else {
            reservedDownloadDestinations.insert(original)
            return original
        }
        let ext = original.pathExtension
        let stem = original.deletingPathExtension().lastPathComponent
        var suffix = 2
        while true {
            let candidateName =
                ext.isEmpty
                ? "\(stem)-\(suffix)"
                : "\(stem)-\(suffix).\(ext)"
            let candidate = directory.appendingPathComponent(candidateName)
            if !FileManager.default.fileExists(atPath: candidate.path),
                !reservedDownloadDestinations.contains(candidate)
            {
                reservedDownloadDestinations.insert(candidate)
                return candidate
            }
            suffix += 1
        }
    }

    /// Stages selected IPA files independently and submits them to the one
    /// shared, serial InstallQueue using the export channel. Every package gets
    /// its own workspace, output transaction, progress row, retry, and history.
    func startBatchSigning(
        packages: [BatchSigningPackage], preset: SigningPreset? = nil,
        policy: SigningPolicySnapshot? = nil
    ) async {
        let errors = BatchSigningPlanValidation.errors(for: packages)
        guard errors.isEmpty else {
            signingBatchNotice = errors.joined(separator: "\n")
            return
        }
        await startBatchSigning(
            from: packages.map(\.sourceURL), preset: preset, policy: policy,
            edits: nil, injections: [], injectionOptions: InjectionOptions(),
            appGroups: nil, entitlementOverrides: [:], packageConfigurations: packages)
    }

    func startBatchSigning(
        from urls: [URL], preset: SigningPreset? = nil,
        policy: SigningPolicySnapshot? = nil,
        edits: PackageEditOptions? = nil,
        injections: [URL] = [],
        injectionOptions: InjectionOptions = InjectionOptions(),
        appGroups: Set<String>? = nil,
        entitlementOverrides: [String: Any] = [:],
        packageConfigurations: [BatchSigningPackage] = []
    ) async {
        signingBatchNotice = nil
        if !packageConfigurations.isEmpty {
            let planErrors = BatchSigningPlanValidation.errors(for: packageConfigurations)
            guard planErrors.isEmpty,
                packageConfigurations.map(\.sourceURL) == urls
            else {
                signingBatchNotice =
                    planErrors.isEmpty
                    ? "The batch package review no longer matches the selected files. "
                        + "Review it again before signing."
                    : planErrors.joined(separator: "\n")
                return
            }
        }
        guard !urls.isEmpty else {
            signingBatchNotice = "Select at least one IPA file."
            return
        }
        guard urls.count <= 30 else {
            signingBatchNotice = "A signing batch can contain at most 30 packages."
            return
        }
        guard !packageConfigurations.isEmpty || urls.count == 1 else {
            signingBatchNotice =
                "Multi-package signing requires the independent package review. "
                + "Open Signing Mode and prepare a reviewed batch."
            return
        }
        let batchID = UUID()
        signingBatchOrder.append(batchID)
        var submitted = 0
        var rejected = 0
        var cancelled = 0
        for (packageIndex, sourceURL) in urls.enumerated() {
            let package = packageConfigurations.isEmpty ? nil : packageConfigurations[packageIndex]
            let title = package?.displayName ?? sourceURL.lastPathComponent
            if Task.isCancelled {
                appendBatchCancellation(
                    title: title, batchID: batchID,
                    reason: "Batch preparation was cancelled before this package was staged.")
                cancelled += 1
                continue
            }
            guard sourceURL.isFileURL,
                ["ipa", "tipa"].contains(sourceURL.pathExtension.lowercased())
            else {
                appendBatchRejection(
                    title: title, batchID: batchID,
                    reason: "Choose a local IPA or TIPA file.")
                rejected += 1
                continue
            }

            let batchJobID = UUID()
            let workspace = AppEnvironment.workspaceDirectory
                .appendingPathComponent("SigningRuns", isDirectory: true)
                .appendingPathComponent(batchJobID.uuidString, isDirectory: true)
            let inputExtension = sourceURL.pathExtension.lowercased()
            let stagedInput = workspace.appendingPathComponent("input.\(inputExtension)")
            let accessing = sourceURL.startAccessingSecurityScopedResource()
            defer {
                if accessing { sourceURL.stopAccessingSecurityScopedResource() }
            }
            do {
                let values = try sourceURL.resourceValues(forKeys: [
                    .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
                ])
                guard values.isRegularFile == true, values.isSymbolicLink != true,
                    let size = values.fileSize, size > 0,
                    size <= 2 * 1_073_741_824
                else {
                    throw StoreError.preconditionFailed(
                        "The selected package is not a safe regular file or exceeds the 2 GiB import limit.")
                }
                let fileManager = FileManager.default
                let workspaceRoot = workspace.deletingLastPathComponent()
                try fileManager.createDirectory(
                    at: workspaceRoot, withIntermediateDirectories: true)
                let rootValues = try workspaceRoot.resourceValues(forKeys: [
                    .isDirectoryKey, .isSymbolicLinkKey,
                ])
                guard rootValues.isDirectory == true,
                    rootValues.isSymbolicLink != true,
                    !fileManager.fileExists(atPath: workspace.path)
                else {
                    throw StoreError.preconditionFailed(
                        "A safe, unique signing workspace could not be reserved.")
                }
                try fileManager.createDirectory(
                    at: workspace, withIntermediateDirectories: false)
                let workspaceValues = try workspace.resourceValues(forKeys: [
                    .isDirectoryKey, .isSymbolicLinkKey,
                ])
                guard workspaceValues.isDirectory == true,
                    workspaceValues.isSymbolicLink != true
                else {
                    throw StoreError.preconditionFailed(
                        "The signing workspace is not a safe directory.")
                }
                let sourceDigest = try await Task.detached(priority: .utility) {
                    try InstallPipeline.artifactSHA256(at: sourceURL)
                }.value
                if let package, !package.matchesReviewedSourceDigest(sourceDigest) {
                    throw StoreError.preconditionFailed(
                        "The package changed after batch review. "
                            + "Review the current file again before signing.")
                }
                try await BatchSigningStager.copyFile(from: sourceURL, to: stagedInput)
                let stagedValues = try stagedInput.resourceValues(forKeys: [
                    .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
                ])
                let stagedDigest = try await Task.detached(priority: .utility) {
                    try InstallPipeline.artifactSHA256(at: stagedInput)
                }.value
                let sourceDigestAfterStaging = try await Task.detached(priority: .utility) {
                    try InstallPipeline.artifactSHA256(at: sourceURL)
                }.value
                try Task.checkCancellation()
                let digestChecksPassed =
                    package?.matchesStagedSource(
                        sourceDigestBefore: sourceDigest,
                        sourceDigestAfter: sourceDigestAfterStaging,
                        stagedDigest: stagedDigest)
                    ?? (sourceDigestAfterStaging.caseInsensitiveCompare(sourceDigest) == .orderedSame
                        && stagedDigest.caseInsensitiveCompare(sourceDigest) == .orderedSame)
                guard stagedValues.isRegularFile == true,
                    stagedValues.isSymbolicLink != true,
                    stagedValues.fileSize == size,
                    digestChecksPassed
                else {
                    throw StoreError.preconditionFailed(
                        "The staged package did not match the selected file.")
                }
                let sourceInjections = package?.injections ?? injections
                let stagedInjections = try await Self.stageInjectionPayloads(
                    sourceInjections, into: workspace)
                try Task.checkCancellation()
                let signingPresetID = policy?.presetID ?? preset?.id
                let signingPresetName = policy?.presetName ?? preset?.name
                let request: InstallRequest
                if let package {
                    request = try package.makeInstallRequest(
                        stagedURL: stagedInput,
                        workspaceDirectory: workspace,
                        expectedSourceSHA256: sourceDigest,
                        stagedInjections: stagedInjections,
                        batchID: batchID,
                        batchItemID: batchJobID,
                        signingPresetID: signingPresetID,
                        signingPresetName: signingPresetName,
                        signingPolicy: policy,
                        deviceUDID: InstallTargetResolver.deviceUDID(
                            environment: AppEnvironment.shared))
                } else {
                    request = InstallRequest(
                        source: .local(stagedInput),
                        channel: .export,
                        entitlementOverrides: entitlementOverrides,
                        workspaceDirectory: workspace,
                        deviceUDID: InstallTargetResolver.deviceUDID(
                            environment: AppEnvironment.shared),
                        edits: edits,
                        injections: stagedInjections,
                        injectionOptions: injectionOptions,
                        appGroups: appGroups,
                        signingPresetID: signingPresetID,
                        signingPresetName: signingPresetName,
                        displayNameOverride: title,
                        signingBatchID: batchID,
                        signingBatchItemID: batchJobID,
                        signingPolicy: policy,
                        expectedSourceSHA256: sourceDigest)
                }
                await startInstall(request, title: "Batch signing · \(title)")
                submitted += 1
            } catch {
                try? FileManager.default.removeItem(at: workspace)
                if error is CancellationError || Task.isCancelled {
                    appendBatchCancellation(
                        title: title, batchID: batchID,
                        reason: "Batch preparation was cancelled while staging this package.")
                    cancelled += 1
                } else {
                    appendBatchRejection(
                        title: title, batchID: batchID,
                        reason: "Could not stage this package: \(error.localizedDescription)")
                    rejected += 1
                }
            }
        }
        signingBatchNotice =
            "Submitted \(submitted) package(s); \(rejected) could not be staged; "
            + "\(cancelled) cancelled before signing. "
            + "Per-item queue status determines the final batch outcome."
    }

    private static func stageInjectionPayloads(_ sources: [URL], into workspace: URL) async throws -> [URL] {
        guard !sources.isEmpty else { return [] }
        let root = workspace.appendingPathComponent("InjectionPayloads", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        var staged: [URL] = []
        for (index, source) in sources.enumerated() {
            try Task.checkCancellation()
            let accessing = source.startAccessingSecurityScopedResource()
            defer { if accessing { source.stopAccessingSecurityScopedResource() } }
            let sourceValues = try source.resourceValues(forKeys: [
                .isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey,
            ])
            guard sourceValues.isSymbolicLink != true else {
                throw StoreError.preconditionFailed("An injection payload is a symbolic link.")
            }
            let safeName = URL(fileURLWithPath: source.lastPathComponent).lastPathComponent
            guard !safeName.isEmpty, safeName != ".", safeName != ".." else {
                throw StoreError.preconditionFailed("An injection payload has an unsafe filename.")
            }
            let container = root.appendingPathComponent("payload-\(index)", isDirectory: true)
            try FileManager.default.createDirectory(at: container, withIntermediateDirectories: false)
            let destination = container.appendingPathComponent(
                safeName, isDirectory: sourceValues.isDirectory == true)
            if sourceValues.isRegularFile == true, let size = sourceValues.fileSize,
                size > 0, size <= 2 * 1_073_741_824
            {
                try await BatchSigningStager.copyFile(from: source, to: destination)
            } else if sourceValues.isDirectory == true {
                try await copyDirectoryCancellably(from: source, to: destination)
            } else {
                throw StoreError.preconditionFailed(
                    "Injection payloads must be readable regular files or directories under 2 GiB.")
            }
            staged.append(destination)
        }
        return staged
    }

    private static func copyDirectoryCancellably(from source: URL, to destination: URL) async throws {
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        guard
            let enumerator = FileManager.default.enumerator(
                at: source,
                includingPropertiesForKeys: [
                    .isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey,
                ],
                options: [])
        else {
            throw StoreError.preconditionFailed("The injection directory could not be enumerated safely.")
        }
        let sourceComponents = source.standardizedFileURL.pathComponents
        var totalBytes: Int64 = 0
        var entries = 0
        while let entry = enumerator.nextObject() as? URL {
            try Task.checkCancellation()
            entries += 1
            guard entries <= 10_000 else {
                throw StoreError.preconditionFailed("The injection directory contains too many files.")
            }
            let values = try entry.resourceValues(forKeys: [
                .isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey,
            ])
            guard values.isSymbolicLink != true else {
                throw StoreError.preconditionFailed("The injection directory contains a symbolic link.")
            }
            let components = Array(entry.standardizedFileURL.pathComponents.dropFirst(sourceComponents.count))
            guard !components.isEmpty, components.allSatisfy({ $0 != "." && $0 != ".." }) else {
                throw StoreError.preconditionFailed("The injection directory contains an unsafe path.")
            }
            let target = components.reduce(destination) {
                $0.appendingPathComponent($1, isDirectory: false)
            }
            if values.isDirectory == true {
                try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
            } else if values.isRegularFile == true, let size = values.fileSize, size >= 0 {
                totalBytes += Int64(size)
                guard totalBytes <= 2 * 1_073_741_824 else {
                    throw StoreError.preconditionFailed(
                        "The injection directory exceeds the 2 GiB staging limit.")
                }
                try FileManager.default.createDirectory(
                    at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try await BatchSigningStager.copyFile(from: entry, to: target)
            } else {
                throw StoreError.preconditionFailed(
                    "The injection directory contains an unsupported filesystem item.")
            }
        }
    }

    private func appendBatchCancellation(title: String, batchID: UUID, reason: String) {
        let id = UUID()
        items.append(
            Item(
                id: id, title: title, state: .cancelled,
                installProgress: nil, isInstall: true,
                signingBatchID: batchID, signingBatchItemID: id,
                speed: nil, eta: nil, canRetry: false))
        persistHistory()
        guard let signingHistoryStore else { return }
        let record = SigningHistoryRecord(
            id: id, packageName: title, outcome: .cancelled,
            failureReason: reason,
            recoverySuggestion:
                "Reopen the package picker and explicitly submit this package "
                + "if you still want it signed.",
            deliveryChannel: InstallRequest.Channel.export.rawValue,
            deliveryStatus: .cancelled,
            batchID: batchID,
            batchItemID: id)
        recordedSigningHistoryIDs.insert(id)
        Task { [weak self] in
            do {
                try await signingHistoryStore.append(record)
                self?.signingHistory = try await signingHistoryStore.snapshot()
            } catch {
                self?.signingHistoryNotice = "A cancelled batch item could not be saved to signing history."
            }
        }
    }

    private func appendBatchRejection(title: String, batchID: UUID, reason: String) {
        let id = UUID()
        items.append(
            Item(
                id: id, title: title,
                state: .failed(reason), installProgress: nil,
                isInstall: true, signingBatchID: batchID,
                signingBatchItemID: id,
                speed: nil, eta: nil, canRetry: false))
        persistHistory()
        guard let signingHistoryStore else { return }
        let record = SigningHistoryRecord(
            id: id, packageName: title, outcome: .failed,
            failureReason: reason,
            recoverySuggestion: "Confirm the file is a readable local IPA or TIPA and try selecting it again.",
            batchID: batchID,
            batchItemID: id)
        recordedSigningHistoryIDs.insert(id)
        Task { [weak self] in
            do {
                try await signingHistoryStore.append(record)
                let updated = try await signingHistoryStore.snapshot()
                guard let self else { return }
                self.signingHistory = updated
            } catch {
                self?.signingHistoryNotice = "A rejected package result could not be saved to signing history."
            }
        }
    }

    /// Runs a full install through the environment's pipeline.
    /// Records a deep-linked installation that never reached the queue.
    ///
    /// A rejected link used to disappear: the user followed a link, nothing
    /// downloaded, and no row said why. The row states the reason and is
    /// marked as an install that failed before any work started.
    func noteRejectedInstall(title: String, message: String) {
        items.insert(
            Item(
                id: UUID(), title: title.isEmpty ? "Install link" : title,
                state: .failed(message),
                installProgress: nil, isInstall: true,
                speed: nil, eta: nil),
            at: 0)
        persistHistory()
    }

    func startInstall(
        _ request: InstallRequest, title: String,
        retryAttempt: Int = 1,
        idempotencyKey: String? = nil,
        sourceProvenance: LibraryEntry.SourceProvenance? = nil
    ) async {
        guard let queue = installQueue else {
            let id = UUID()
            let message = "Installation services are not ready."
            let operation = failedOperation(
                id: id, title: title, request: request,
                obstacle: InstallObstacleMapper.map(
                    InstallFailure.channelUnavailable(message), at: .validating))
            items.append(
                Item(
                    id: id, title: title,
                    state: .failed(message),
                    installProgress: nil, isInstall: true,
                    signingBatchID: request.signingBatchID,
                    signingBatchItemID: request.signingBatchItemID,
                    speed: nil, eta: nil,
                    deliveryChannel: request.channel,
                    installOperation: operation,
                    librarySourceProvenance: sourceProvenance))
            recordSigningOutcome(
                id: id, request: request, title: title,
                result: nil, failureReason: message, cancelled: false)
            persistHistory()
            return
        }
        // Revalidate immediately before the request is queued: delivering an
        // unavailable channel would fail only after the download and signing work
        // had already run.
        if case .failure(let targetError) = InstallTargetResolver.validate(
            channel: request.channel, environment: .shared)
        {
            let id = UUID()
            let message = targetError.errorDescription ?? "The delivery channel is unavailable."
            let operation = failedOperation(
                id: id, title: title, request: request,
                obstacle: InstallObstacleMapper.map(targetError: targetError))
            items.append(
                Item(
                    id: id, title: title,
                    state: .failed(message),
                    installProgress: nil, isInstall: true,
                    signingBatchID: request.signingBatchID,
                    signingBatchItemID: request.signingBatchItemID,
                    speed: nil, eta: nil,
                    deliveryChannel: request.channel,
                    installOperation: operation,
                    librarySourceProvenance: sourceProvenance))
            recordSigningOutcome(
                id: id, request: request, title: title,
                result: nil, failureReason: message, cancelled: false)
            persistHistory()
            return
        }
        let jobID = await queue.submit(
            request, title: title,
            idempotencyKey: idempotencyKey,
            attempt: max(1, retryAttempt))
        installQueueNotice = await queue.statusMessage()
        guard !items.contains(where: { $0.id == jobID }) else { return }
        installRequests[jobID] = request
        installAttempts[jobID] = max(1, retryAttempt)
        items.append(
            Item(
                id: jobID, title: title, state: .queued,
                installProgress: InstallProgress(stage: .validating, fraction: 0),
                isInstall: true, signingBatchID: request.signingBatchID,
                signingBatchItemID: request.signingBatchItemID,
                speed: nil, eta: nil,
                deliveryChannel: request.channel,
                librarySourceProvenance: sourceProvenance))
        await observeInstall(queue: queue, id: jobID, title: title)
    }

    /// An operation that never reached the queue, recorded with its obstacle so
    /// the row can still say what stopped it and what to do next.
    private func failedOperation(
        id: UUID, title: String, request: InstallRequest,
        obstacle: RuntimeInstallObstacle
    ) -> InstallOperation {
        var operation = InstallOperation(
            id: id, title: title,
            bundleIdentifier: request.expectedBundleIdentifier,
            deviceUDID: request.deviceUDID,
            route: request.channel.rawValue)
        operation.fail(
            obstacle,
            recovery: InstallRecoveryPlan.plan(for: obstacle, attempts: 1))
        return operation
    }

    /// Applies a device listing to the installation operations.
    ///
    /// The listing is the only evidence that can mark an operation installed, and
    /// it is the same value the Library reconciled from. Returns the identifiers
    /// that the device's report settled.
    @discardableResult
    func applyDeviceListing(
        _ listing: DeviceAppListing,
        expectation: DeviceListingExpectation = DeviceListingExpectation(),
        now: Date = Date()
    ) async -> [UUID] {
        guard let queue = installQueue else { return [] }
        let updated = await queue.applyDeviceListing(
            listing, expectation: expectation, now: now)
        for id in updated {
            guard let operation = await queue.operation(for: id),
                let index = items.firstIndex(where: { $0.id == id })
            else { continue }
            items[index].installOperation = operation
        }
        return updated
    }

    private func requestNovaDNSActivation() async {
        do {
            let status = try await novaDNSDynamicClient.enablePPQ()
            log.info("novadns", "PPQ activation endpoint returned HTTP \(status).")
        } catch is CancellationError {
            log.notice("novadns", "PPQ activation request was cancelled; continuing with the standard install path.")
        } catch let error as NovaDNSDynamicClient.ClientError {
            switch error {
            case .httpStatus(let status):
                log.notice("novadns", "PPQ activation endpoint returned HTTP \(status); continuing with the standard install path.")
            case .invalidResponse:
                log.notice("novadns", "PPQ activation returned an invalid response; continuing with the standard install path.")
            }
        } catch {
            log.notice("novadns", "PPQ activation request failed; continuing with the standard install path.")
        }
    }

    private func startNovaDNSRefresh(for jobID: UUID) {
        guard novaDNSDynamicTasks[jobID] == nil else { return }
        novaDNSDynamicTasks[jobID] = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.novaDNSDynamicEnabled() else { break }
                await self.requestNovaDNSActivation()
                do {
                    try await Task.sleep(nanoseconds: 10_000_000_000)
                } catch {
                    break
                }
            }
        }
    }

    private func stopNovaDNSRefresh(for jobID: UUID) {
        novaDNSDynamicTasks.removeValue(forKey: jobID)?.cancel()
    }

    func pause(id: UUID) {
        guard items.first(where: { $0.id == id })?.isInstall != true else { return }
        Task { await manager.pause(id) }
    }

    func resume(id: UUID) {
        guard items.first(where: { $0.id == id })?.isInstall != true else { return }
        Task { await manager.resume(id) }
    }

    func libraryOrigin(for id: UUID) -> LibraryEntry.Origin? {
        items.first(where: { $0.id == id })?.libraryOrigin
    }

    func librarySourceProvenance(for id: UUID) -> LibraryEntry.SourceProvenance? {
        items.first(where: { $0.id == id })?.librarySourceProvenance
    }

    func expectedPackageIdentity(for id: UUID) -> (bundleIdentifier: String, version: String)? {
        guard let item = items.first(where: { $0.id == id }),
            let bundleIdentifier = item.expectedBundleIdentifier,
            let version = item.expectedVersion
        else { return nil }
        return (bundleIdentifier, version)
    }

    func hasExpectedPackageIdentityMetadata(for id: UUID) -> Bool {
        guard let item = items.first(where: { $0.id == id }) else { return false }
        return item.expectedBundleIdentifier != nil || item.expectedVersion != nil
    }

    /// Records that a completed download is represented by a Library entry.
    /// Newly retained packages update history to their Imports URL so clearing
    /// this row cannot orphan the Library copy.
    func recordLibraryPackage(
        id: UUID,
        bundleIdentifier: String,
        retainedURL: URL,
        alreadyPresent: Bool
    ) {
        guard let index = items.firstIndex(where: { $0.id == id }),
            !items[index].isInstall
        else { return }
        if !alreadyPresent { items[index].state = .finished(retainedURL) }
        items[index].libraryBundleIdentifier = bundleIdentifier
        items[index].libraryPackageWasAlreadyPresent = alreadyPresent
        items[index].libraryImportError = nil
        persistHistory()
    }

    /// Preserves a completed package and leaves the Library action retryable.
    func recordLibraryImportFailure(_ message: String, id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }),
            !items[index].isInstall
        else { return }
        items[index].libraryImportError = message
        persistHistory()
    }

    func cancel(id: UUID) {
        if items.first(where: { $0.id == id })?.isInstall == true,
            let installQueue
        {
            Task { await installQueue.cancel(id) }
        } else {
            Task { await manager.cancel(id) }
        }
    }

    /// Retries a failed/cancelled transfer or explicitly re-submits a failed
    /// install request. Install work is never replayed without a user action.
    func retry(id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }),
            items[index].canRetry
        else { return }
        if items[index].isInstall {
            guard let request = installRequests[id] else { return }
            let attempt = installAttempts[id] ?? 1
            guard installRetryPolicy.shouldRetry(attempt: attempt) else {
                items[index].canRetry = false
                return
            }
            guard let delay = installRetryPolicy.delay(beforeAttempt: attempt) else {
                items[index].canRetry = false
                return
            }
            let title = items[index].title
            let sourceProvenance = items[index].librarySourceProvenance
            items[index].canRetry = false
            Task { [weak self] in
                if delay > 0 {
                    do {
                        try await Task.sleep(
                            nanoseconds: UInt64(delay * 1_000_000_000))
                    } catch {
                        return
                    }
                }
                guard let self,
                    self.installRequests[id] != nil,
                    self.installAttempts[id] == attempt
                else { return }
                await self.startInstall(
                    request, title: "Retry · \(title)",
                    retryAttempt: attempt + 1,
                    sourceProvenance: sourceProvenance)
            }
            return
        }
        Task { [weak self] in
            guard let self else { return }
            guard await manager.retry(id) else {
                if let index = items.firstIndex(where: { $0.id == id }) {
                    items[index].canRetry = false
                }
                return
            }
            observed.remove(id)
            if let title = items.first(where: { $0.id == id })?.title {
                await observe(id: id, title: title)
            }
        }
    }

    func clearFinished() {
        let removedIDs = items.compactMap { item -> UUID? in
            switch item.state {
            case .finished, .failed, .cancelled: item.id
            default: nil
            }
        }
        items.removeAll { removedIDs.contains($0.id) }
        removedIDs.forEach {
            installRequests[$0] = nil
            installAttempts[$0] = nil
            interruptedHistoryIDs.remove($0)
            completedHistoryIDs.remove($0)
        }
        persistHistory()
        let manager = self.manager
        let installQueue = self.installQueue
        Task { [weak self] in
            await manager.clearFinished()
            guard let self, let installQueue else { return }
            await installQueue.clearFinished()
            self.installQueueNotice = await installQueue.statusMessage()
        }
    }

    // MARK: - Observation

    private func observe(id: UUID, title: String) async {
        guard !observed.contains(id) else { return }
        observed.insert(id)
        await manager.observe(id) { [weak self] _, state in
            Task { @MainActor in
                guard let self,
                    await self.manager.state(of: id) == state
                else { return }
                self.applyDownloadState(state, id: id, title: title)
            }
        }
    }

    private func applyDownloadState(_ state: DownloadState, id: UUID, title: String) {
        let wasFinished =
            items.first(where: { $0.id == id }).map { item in
                if case .finished = item.state { return true }
                return false
            } ?? false
        var speed: Double?
        var eta: TimeInterval?
        if case .running(let received, let total) = state {
            (speed, eta) = estimate(id: id, received: received, total: total)
        } else {
            samples[id] = nil
        }
        let canRetry: Bool
        switch state {
        case .failed, .cancelled: canRetry = true
        default: canRetry = false
        }
        if let index = items.firstIndex(where: { $0.id == id }) {
            items[index].state = state
            items[index].speed = speed
            items[index].eta = eta
            items[index].canRetry = canRetry
        } else {
            items.append(
                Item(
                    id: id, title: title, state: state,
                    installProgress: nil, isInstall: false,
                    speed: speed, eta: eta, canRetry: canRetry))
        }
        if case .finished(let url) = state {
            log.info("downloads", "Finished \(title)")
            if !wasFinished,
                items.first(where: { $0.id == id })?.expectedBundleIdentifier == nil
                    && items.first(where: { $0.id == id })?.expectedVersion == nil
            {
                onCompletedDownload?(url, title)
            }
        }
        if let item = items.first(where: { $0.id == id }) {
            updateLiveActivity(for: item)
        }
        if state.isActive {
            if interruptedHistoryIDs.insert(id).inserted { persistHistory() }
        } else {
            interruptedHistoryIDs.remove(id)
            persistHistory()
        }
    }

    /// Samples progress over the last few seconds and turns the slope
    /// into a rate; the ETA is whatever is left at that rate.
    private func estimate(
        id: UUID, received: Int64,
        total: Int64?
    ) -> (Double, TimeInterval?) {
        let now = Date()
        var window = samples[id] ?? []
        window.append((now, received))
        window.removeAll { now.timeIntervalSince($0.date) > 5 }
        samples[id] = window
        guard let first = window.first, window.count >= 2,
            now.timeIntervalSince(first.date) > 0.4
        else {
            return (0, nil)
        }
        let delta = Double(received - first.received)
        let rate = delta / now.timeIntervalSince(first.date)
        guard rate > 0 else { return (0, nil) }
        guard let total, received < total else { return (rate, nil) }
        return (rate, TimeInterval(Double(total - received) / rate))
    }

    private func observeInstall(queue: InstallQueue, id: UUID, title: String) async {
        await queue.observe(id) { [weak self] job in
            Task { @MainActor in
                self?.applyInstallState(job, id: id, title: title)
            }
        }
    }

    private func applyInstallState(_ job: InstallQueue.Job, id: UUID, title: String) {
        let signingRequest = installRequests[id]
        var signedResult: SigningResult? = job.signingResult
        var failureReason: String?
        var wasCancelled = false
        var failureDiagnostic = job.failureDiagnostic
        var completionNotice: String?
        let progress: InstallProgress?
        let state: DownloadState
        let canRetry: Bool
        switch job.state {
        case .waiting:
            progress = InstallProgress(stage: .validating, fraction: 0)
            state = .queued
            canRetry = false
        case .running(let update):
            progress = update
            state = .running(received: 0, total: nil)
            canRetry = false
            if update.stage == .delivering,
                let installRequest = installRequests[id],
                installRequest.channel != .export,
                novaDNSDynamicEnabled()
            {
                startNovaDNSRefresh(for: id)
            }
        case .succeeded(let result):
            signedResult = result
            progress = InstallProgress(stage: .finished, fraction: 1)
            switch result.deliveryResult {
            case .some(.exported(let exportedURL, _)),
                .some(.otaFallbackExported(let exportedURL, _, _)):
                state = .finished(exportedURL)
            default:
                state = .finished(result.outputURL)
            }
            completionNotice = Self.completionNotice(
                for: result.deliveryResult, channel: job.request.channel)
            failureDiagnostic = nil
            canRetry = false
            installRequests[id] = nil
            installAttempts[id] = nil
        case .failed(let message):
            failureReason = message
            progress = nil
            state = .failed(message)
            canRetry =
                installRequests[id] != nil
                && installRetryPolicy.shouldRetry(attempt: installAttempts[id] ?? 1)
                && failureDiagnostic?.retryDisposition == .manualRetry
        case .cancelled:
            wasCancelled = true
            progress = nil
            state = .cancelled
            canRetry =
                installRequests[id] != nil
                && installRetryPolicy.shouldRetry(attempt: installAttempts[id] ?? 1)
                && failureDiagnostic?.retryDisposition != .verifyBeforeRetry
        }
        if let index = items.firstIndex(where: { $0.id == id }) {
            items[index].state = state
            items[index].installProgress = progress
            items[index].canRetry = canRetry
            items[index].deliveryChannel = job.request.channel
            items[index].installDiagnostic = failureDiagnostic
            items[index].installOperation = job.operation
            items[index].completionNotice = completionNotice
        } else {
            items.append(
                Item(
                    id: id, title: title, state: state,
                    installProgress: progress, isInstall: true,
                    signingBatchID: job.request.signingBatchID,
                    speed: nil, eta: nil, canRetry: canRetry,
                    deliveryChannel: job.request.channel,
                    installDiagnostic: failureDiagnostic,
                    installOperation: job.operation,
                    completionNotice: completionNotice))
        }
        if let item = items.first(where: { $0.id == id }) {
            updateLiveActivity(for: item)
        }
        if state.isActive {
            if interruptedHistoryIDs.insert(id).inserted { persistHistory() }
        } else {
            stopNovaDNSRefresh(for: id)
            interruptedHistoryIDs.remove(id)
            persistHistory()
            recordSigningOutcome(
                id: id, request: signingRequest, title: title,
                result: signedResult, failureReason: failureReason,
                cancelled: wasCancelled,
                signingFailure: job.signingFailure,
                diagnostic: failureDiagnostic)
        }
        refreshInstallQueueNotice()
    }

    private static func completionNotice(
        for result: InstallDeliveryResult?, channel: InstallRequest.Channel
    ) -> String {
        switch result {
        case .some(.exported(_, _)):
            return "The signed IPA was copied to Files > On My iPhone > KagiStore > Exports. It has not been installed on a device."
        case .some(.otaHandoffOpened(_, _)):
            return "The iOS OTA handoff was opened. KagiStore cannot confirm that the device installed the app."
        case .some(.otaFallbackExported(_, _, let reason)):
            return
                "The OTA handoff could not be completed (\(reason)). A verified signed IPA was exported to Files > On My iPhone > KagiStore > Exports instead; it has not been installed."
        case .some(.deviceInstalled(let deviceUDID, _)):
            return "InstallationProxy confirmed installation on the paired device (\(deviceUDID))."
        case .none:
            switch channel {
            case .export:
                return "The signed output is available, but the Files export receipt is missing. Verify the file before sharing it."
            case .ota:
                return "The signed output is available, but iOS did not return an OTA handoff receipt. Installation is not confirmed."
            case .tunnel:
                return
                    "A prior device-delivery record has no device-authoritative installation receipt. Verify the app on the device; this build cannot confirm installation."
            }
        }
    }

    private func recordSigningOutcome(
        id: UUID, request: InstallRequest?, title: String,
        result: SigningResult?, failureReason: String?, cancelled: Bool,
        signingFailure: SigningRunFailure? = nil,
        diagnostic: InstallDiagnostic? = nil
    ) {
        guard let signingHistoryStore, recordedSigningHistoryIDs.insert(id).inserted else { return }
        let outcome: SigningHistoryRecord.Outcome =
            result != nil ? .succeeded : (cancelled ? .cancelled : .failed)
        let effectiveFailure = cancelled ? nil : failureReason
        let historyFailure =
            effectiveFailure
            ?? (diagnostic?.retryDisposition == .verifyBeforeRetry ? diagnostic?.summary : nil)
        let recoverySuggestion =
            diagnostic?.recovery
            ?? (effectiveFailure == nil
                ? nil
                : "Review the diagnostic, confirm the package and signing profile, then retry this item if appropriate.")
        let deliveryStatus: SigningHistoryRecord.DeliveryStatus
        switch result?.deliveryResult {
        case .some(.exported(_, _)), .some(.otaFallbackExported(_, _, _)):
            deliveryStatus = .exported
        case .some(.otaHandoffOpened(_, _)):
            deliveryStatus = .otaHandoffAccepted
        case .some(.deviceInstalled(_, _)):
            deliveryStatus = .deviceInstallConfirmed
        case .none where cancelled:
            deliveryStatus = .cancelled
        case .none where failureReason != nil && diagnostic?.stage == .delivering:
            deliveryStatus = .failed
        case .none where result != nil:
            deliveryStatus = .signedArtifact
        case .none where failureReason != nil:
            deliveryStatus = .notStarted
        case .none:
            deliveryStatus = .interrupted
        }
        let failedBackend = signingFailure?.attemptedBackends.last
        let sourceProvenance = items.first(where: { $0.id == id })?.librarySourceProvenance
        let backendNote =
            result?.warnings.isEmpty == false
            ? result?.warnings.joined(separator: " · ")
            : signingFailure.map { failure in
                "Attempted: "
                    + failure.attemptedBackends.map(\.displayName).joined(separator: " → ")
                    + ". " + failure.failures.joined(separator: " · ")
            }
        var assignmentMap = request?.profileAssignments ?? [:]
        if let result, assignmentMap[result.bundleIdentifier] == nil {
            assignmentMap[result.bundleIdentifier] = result.profileUUID
        }
        let profileAssignments = assignmentMap.map {
            SigningHistoryRecord.BundleProfileAssignment(
                bundleIdentifier: $0.key, profileUUID: $0.value)
        }
        let appBundleInventory = Set(Array(assignmentMap.keys) + [result?.bundleIdentifier].compactMap { $0 })
            .sorted()
        var requestedEntitlementKeys: [String] = []
        if let request, let values = try? request.entitlementOverrides.propertyListValues() {
            requestedEntitlementKeys = Array(values.keys)
        }
        if let appGroups = request?.appGroups, !appGroups.isEmpty {
            requestedEntitlementKeys.append("com.apple.security.application-groups")
        }
        let failureText = [failureReason, diagnostic?.summary, diagnostic?.recovery, backendNote]
            .compactMap { $0 }.joined(separator: " ")
        let verificationStatus: SigningHistoryRecord.VerificationStatus
        if result != nil {
            verificationStatus = .verified
        } else if failureText.localizedCaseInsensitiveContains("verification failed")
            || failureText.localizedCaseInsensitiveContains("signature verification")
        {
            verificationStatus = .failed
        } else {
            verificationStatus = .notCompleted
        }
        let stagedArtifactRecovery: SigningHistoryRecord.StagedArtifactRecoveryStatus? =
            failureText.localizedCaseInsensitiveContains("recoverable staged artifact remains")
            ? .retainedForRecovery : nil
        let record = SigningHistoryRecord(
            id: id,
            packageName: request?.displayName ?? title,
            displayName: result?.displayName,
            outcome: outcome,
            backendID: result?.backendID ?? failedBackend?.rawValue,
            backendName: result?.backendName ?? failedBackend?.displayName,
            executedBackendID: result?.executedBackendID ?? signingFailure?.executedBackend?.rawValue,
            executedBackendName: result?.executedBackendName ?? signingFailure?.executedBackend?.displayName,
            backendNote: backendNote,
            certificateFingerprint: result?.certificateFingerprint,
            certificateName: result?.certificateName,
            profileUUID: result?.profileUUID,
            profileAssignments: profileAssignments,
            appBundleInventory: appBundleInventory,
            signedImageCount: result?.signedImageCount,
            inputPackageSHA256: request?.expectedSourceSHA256,
            requestedEntitlementKeys: requestedEntitlementKeys,
            codeDirectoryVerification: verificationStatus,
            cmsVerification: verificationStatus,
            resourceSealVerification: verificationStatus,
            entitlementAuthorizationVerification: verificationStatus,
            stagedArtifactRecovery: stagedArtifactRecovery,
            bundleIdentifier: result?.bundleIdentifier ?? sourceProvenance?.appRecordID,
            version: result?.version ?? sourceProvenance?.version,
            sourceProvenance: sourceProvenance,
            failureStage: diagnostic?.stage.displayName,
            failureReason: historyFailure,
            recoverySuggestion: recoverySuggestion,
            deliveryChannel: request?.channel.rawValue,
            deliveryStatus: deliveryStatus,
            deliveryArtifactSHA256: result?.deliveryResult?.artifactSHA256,
            presetID: result?.presetID ?? request?.signingPresetID,
            presetName: result?.presetName ?? request?.signingPresetName,
            batchID: request?.signingBatchID,
            batchItemID: request?.signingBatchItemID)
        Task { [weak self] in
            do {
                try await signingHistoryStore.append(record)
                let updated = try await signingHistoryStore.snapshot()
                let notice = await signingHistoryStore.statusMessage()
                guard let self else { return }
                self.signingHistory = updated
                self.signingHistoryNotice = notice
            } catch {
                guard let self else { return }
                self.signingHistoryNotice = "A signing result could not be saved to history. The signed output status is unchanged."
            }
        }
    }

    private func refreshInstallQueueNotice() {
        guard let installQueue else { return }
        Task { [weak self] in
            let message = await installQueue.statusMessage()
            guard let self else { return }
            self.installQueueNotice = message
        }
    }

    // MARK: - Persistent terminal history

    private func restoreHistory() {
        guard let data = try? Data(contentsOf: historyURL),
            let history = try? JSONDecoder().decode([HistoryRecord].self, from: data)
        else { return }
        signingBatchOrder = history.compactMap(\.signingBatchID).reduce(into: []) { result, id in
            if !result.contains(id) { result.append(id) }
        }
        items = history.compactMap { entry in
            let restoredState: DownloadState
            switch entry.state {
            case .finished:
                guard let destination = entry.destination else { return nil }
                restoredState = .finished(destination)
            case .failed:
                restoredState = .failed("This item failed before the previous app session ended.")
            case .cancelled:
                restoredState = .cancelled
            case .interrupted:
                interruptedHistoryIDs.insert(entry.id)
                restoredState = .failed(
                    "This item was interrupted by the previous app session and was not replayed. Submit it again if needed.")
            case .completed:
                completedHistoryIDs.insert(entry.id)
                restoredState = .failed(
                    "This install completed in a previous session. Verify its result before retrying.")
            }
            return Item(
                id: entry.id, title: entry.title, createdAt: entry.createdAt ?? .distantPast, state: restoredState,
                installProgress: nil, isInstall: entry.isInstall,
                signingBatchID: entry.signingBatchID,
                signingBatchItemID: entry.signingBatchItemID,
                speed: nil, eta: nil, canRetry: false,
                deliveryChannel: entry.deliveryChannel,
                completionNotice: entry.isInstall && entry.state == .finished
                    ? "A previous delivery stage completed. Verify the exported file or target device; device installation is not confirmed."
                    : nil,
                libraryBundleIdentifier: entry.libraryBundleIdentifier,
                libraryPackageWasAlreadyPresent: entry.libraryPackageWasAlreadyPresent ?? false,
                libraryImportError: entry.libraryImportError,
                libraryOrigin: entry.libraryOrigin,
                librarySourceProvenance: entry.librarySourceProvenance,
                expectedBundleIdentifier: entry.expectedBundleIdentifier,
                expectedVersion: entry.expectedVersion,
                releaseChannel: entry.releaseChannel,
                restoredHistoryState: entry.state.rawValue)
        }
    }

    private func persistHistory() {
        let records = items.compactMap { item -> HistoryRecord? in
            switch item.state {
            case .finished(let destination):
                return HistoryRecord(
                    id: item.id, title: item.title, createdAt: item.createdAt, state: .finished,
                    destination: destination, isInstall: item.isInstall,
                    deliveryChannel: item.deliveryChannel,
                    signingBatchID: item.signingBatchID,
                    signingBatchItemID: item.signingBatchItemID,
                    libraryBundleIdentifier: item.libraryBundleIdentifier,
                    libraryPackageWasAlreadyPresent: item.libraryPackageWasAlreadyPresent,
                    libraryImportError: item.libraryImportError,
                    libraryOrigin: item.libraryOrigin,
                    librarySourceProvenance: item.librarySourceProvenance,
                    expectedBundleIdentifier: item.expectedBundleIdentifier,
                    expectedVersion: item.expectedVersion,
                    releaseChannel: item.releaseChannel)
            case .failed:
                // Do not persist raw server errors; they may contain source URLs.
                let state: HistoryState =
                    completedHistoryIDs.contains(item.id)
                    ? .completed
                    : (interruptedHistoryIDs.contains(item.id) ? .interrupted : .failed)
                return HistoryRecord(
                    id: item.id, title: item.title, createdAt: item.createdAt, state: state,
                    destination: nil, isInstall: item.isInstall,
                    deliveryChannel: item.deliveryChannel,
                    signingBatchID: item.signingBatchID,
                    signingBatchItemID: item.signingBatchItemID,
                    libraryOrigin: item.libraryOrigin,
                    librarySourceProvenance: item.librarySourceProvenance,
                    expectedBundleIdentifier: item.expectedBundleIdentifier,
                    expectedVersion: item.expectedVersion,
                    releaseChannel: item.releaseChannel)
            case .cancelled:
                return HistoryRecord(
                    id: item.id, title: item.title, createdAt: item.createdAt, state: .cancelled,
                    destination: nil, isInstall: item.isInstall,
                    deliveryChannel: item.deliveryChannel,
                    signingBatchID: item.signingBatchID,
                    signingBatchItemID: item.signingBatchItemID,
                    libraryOrigin: item.libraryOrigin,
                    librarySourceProvenance: item.librarySourceProvenance,
                    expectedBundleIdentifier: item.expectedBundleIdentifier,
                    expectedVersion: item.expectedVersion,
                    releaseChannel: item.releaseChannel)
            case .queued, .running, .paused, .verifying:
                return HistoryRecord(
                    id: item.id, title: item.title, createdAt: item.createdAt, state: .interrupted,
                    destination: nil, isInstall: item.isInstall,
                    deliveryChannel: item.deliveryChannel,
                    signingBatchID: item.signingBatchID,
                    signingBatchItemID: item.signingBatchItemID,
                    libraryOrigin: item.libraryOrigin,
                    librarySourceProvenance: item.librarySourceProvenance,
                    expectedBundleIdentifier: item.expectedBundleIdentifier,
                    expectedVersion: item.expectedVersion,
                    releaseChannel: item.releaseChannel)
            }
        }
        do {
            try FileManager.default.createDirectory(
                at: historyURL.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            let retained = Array(records.suffix(Self.historyLimit))
            let data = try JSONEncoder().encode(retained)
            try data.write(to: historyURL, options: .atomic)
        } catch {
            log.error("downloads", "Download history could not be saved.")
        }
    }

    // MARK: - Live Activities

    private func updateLiveActivity(for item: Item) {
        #if canImport(ActivityKit) && os(iOS)
            let activityState = activityContent(for: item)
            let content = ActivityContent(
                state: activityState,
                staleDate: Date().addingTimeInterval(60))
            let isActive: Bool
            switch item.state {
            case .queued: isActive = liveActivities[item.id] != nil
            case .running, .paused, .verifying: isActive = true
            case .finished, .failed, .cancelled: isActive = false
            }
            let activitiesEnabled = ActivityAuthorizationInfo().areActivitiesEnabled
            Task { [weak self] in
                guard let self else { return }
                if let activity = liveActivities[item.id] {
                    if isActive {
                        if activitiesEnabled { await activity.update(content) }
                    } else {
                        await activity.end(content, dismissalPolicy: .after(Date().addingTimeInterval(300)))
                        liveActivities[item.id] = nil
                    }
                } else if isActive && activitiesEnabled {
                    do {
                        let activity = try Activity.request(
                            attributes: DownloadActivityAttributes(id: item.id),
                            content: content,
                            pushType: nil)
                        liveActivities[item.id] = activity
                    } catch {
                        log.notice("downloads", "Live Activity could not be started.")
                    }
                }
            }
        #endif
    }

    #if canImport(ActivityKit) && os(iOS)
        private func activityContent(for item: Item) -> DownloadActivityAttributes.ContentState {
            let detail: String
            let progress: Double?
            var received: Int64?
            var total: Int64?
            switch item.state {
            case .queued:
                detail = "Queued"
                progress = item.installProgress?.fraction
            case .running(let bytes, let expected):
                detail =
                    item.installProgress?.detail
                    ?? item.installProgress?.stage.displayName
                    ?? (item.isInstall ? "Installing" : "Downloading")
                progress = item.installProgress?.fraction ?? item.state.fraction
                received = item.installProgress?.bytesReceived ?? bytes
                total = item.installProgress?.bytesExpected ?? expected
            case .paused(let bytes, let expected):
                detail = "Paused"
                progress = item.state.fraction
                received = bytes
                total = expected
            case .verifying:
                detail = "Verifying"
                progress = 1
            case .finished:
                detail = "Complete"
                progress = 1
            case .failed:
                detail = "Failed"
                progress = nil
            case .cancelled:
                detail = "Cancelled"
                progress = nil
            }
            return DownloadActivityAttributes.ContentState(
                title: item.title,
                detail: detail,
                progress: progress,
                receivedBytes: received,
                totalBytes: total,
                speedBytesPerSecond: item.speed,
                isInstall: item.isInstall)
        }

    #endif
}
