//
//  DownloadsView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import UIKit
import KagiStoreKit

/// The download and install queue.
struct DownloadsView: View {
    @EnvironmentObject private var downloadStore: DownloadStore
    @EnvironmentObject private var environment: AppEnvironment
    @Environment(\.dismiss) private var dismiss

    @State private var showLinkQR = false
    @State private var focusedRowID: String?
    @State private var showingMissingActivity = false
    @State private var replacementItem: DownloadStore.Item?
    @State private var showingReplacementConfirmation = false
    @State private var replacementReviewURLs: [URL]?
    @State private var replacementReviewText = ""
    @State private var replacementCandidateSHA256: String?
    @State private var replacementCurrentSHA256: String?
    @State private var replacementReviewEligible = false
    @State private var replacementReviewError: String?
    @State private var proceedingFromReplacementReview = false

    let initialActivityID: String?
    let showsDoneButton: Bool

    init(initialActivityID: String? = nil, showsDoneButton: Bool = true) {
        self.initialActivityID = initialActivityID
        self.showsDoneButton = showsDoneButton
    }

    var body: some View {
        ZStack {
            screenBackground()
            VStack(spacing: 12) {
                HStack {
                    Text("Downloads")
                        .font(.headline)
                    Spacer()
                    Button("Clear") {
                        downloadStore.clearFinished()
                    }
                    if showsDoneButton {
                        Button("Done") { dismiss() }
                    }
                }
                .padding(.horizontal)
                .padding(.top, 8)

                if let notice = downloadStore.installQueueNotice {
                    Label(notice, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(Theme.warning)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                        .cardStyle()
                        .padding(.horizontal)
                }
                if let notice = downloadStore.signingHistoryNotice {
                    Label(notice, systemImage: "clock.badge.exclamationmark")
                        .font(.caption)
                        .foregroundStyle(Theme.warning)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                        .cardStyle()
                        .padding(.horizontal)
                }
                if let link = environment.lastInstallLink {
                    installLinkCard(link)
                }
                if downloadStore.items.isEmpty && downloadStore.signingHistory.isEmpty {
                    EmptyStateView(
                        icon: "arrow.down.circle",
                        title: "No downloads",
                        message: "Packages you fetch from Store and installs you start appear here with progress and history.")
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 10) {
                                if !downloadStore.items.isEmpty {
                                    SectionHeader(title: "Downloads and installs")
                                    ForEach(downloadStore.items) { item in
                                        DownloadRow(item: item) { action in
                                            handle(action, for: item)
                                        }
                                        .id(Self.downloadRowID(item.id))
                                        .overlay {
                                            if focusedRowID == Self.downloadRowID(item.id) {
                                                RoundedRectangle(cornerRadius: 18)
                                                    .stroke(Theme.accent, lineWidth: 3)
                                            }
                                        }
                                    }
                                }
                                if !downloadStore.signingHistory.isEmpty {
                                    SectionHeader(title: "Signing history")
                                        .padding(.top, 8)
                                    ForEach(downloadStore.signingHistory) { record in
                                        SigningHistoryActivityRow(record: record) {
                                            downloadStore.deleteSigningHistoryRecord(record.id)
                                        }
                                        .id(Self.signingRowID(record.id))
                                        .overlay {
                                            if focusedRowID == Self.signingRowID(record.id) {
                                                RoundedRectangle(cornerRadius: 18)
                                                    .stroke(Theme.accent, lineWidth: 3)
                                            }
                                        }
                                    }
                                }
                            }
                            .padding()
                        }
                        .onAppear { resolveActivity(using: proxy) }
                        .onChange(of: downloadStore.items) { _, _ in resolveActivity(using: proxy) }
                        .onChange(of: downloadStore.signingHistory) { _, _ in resolveActivity(using: proxy) }
                        .onChange(of: downloadStore.isSigningHistoryLoaded) { _, _ in resolveActivity(using: proxy) }
                    }
                }
            }
        }
        .alert("Activity unavailable", isPresented: $showingMissingActivity) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("This activity is no longer in the retained history. It may have been cleared or aged out.")
        }
        .alert(
            "Replacement review unavailable",
            isPresented: Binding(
                get: { replacementReviewError != nil },
                set: { if !$0 { replacementReviewError = nil } })
        ) {
            Button("OK", role: .cancel) { replacementReviewError = nil }
        } message: {
            Text(replacementReviewError ?? "")
        }
        .sheet(
            isPresented: Binding(
                get: { replacementReviewURLs != nil },
                set: { isPresented in
                    guard !isPresented else { return }
                    replacementReviewURLs = nil
                    if proceedingFromReplacementReview {
                        proceedingFromReplacementReview = false
                    } else {
                        cancelReplacementReview()
                    }
                })
        ) {
            // The stores go on the presented view, so the branch is wrapped
            // in a `Group`: `.kagiEnvironment()` after an `if` statement
            // would apply to the statement, and the type checker reports
            // that much later as "unable to type-check in reasonable time".
            Group {
                if let replacementReviewURLs {
                    NavigationStack {
                        IPAInspectionView(packageURLs: replacementReviewURLs)
                            .toolbar {
                                ToolbarItem(placement: .topBarLeading) {
                                    Button("Cancel") { cancelReplacementReview() }
                                }
                                ToolbarItem(placement: .topBarTrailing) {
                                    Button("Continue to confirmation") {
                                        proceedingFromReplacementReview = true
                                        self.replacementReviewURLs = nil
                                        showingReplacementConfirmation = true
                                    }
                                    .disabled(!replacementReviewEligible)
                                }
                            }
                    }
                }
            }
            .kagiEnvironment()
        }
        .confirmationDialog(
            "Replace the existing Library package?",
            isPresented: $showingReplacementConfirmation,
            titleVisibility: .visible
        ) {
            Button("Replace after review", role: .destructive) {
                guard let item = replacementItem,
                    case .finished(let url) = item.state,
                    let candidateDigest = replacementCandidateSHA256,
                    let currentDigest = replacementCurrentSHA256,
                    replacementReviewEligible
                else { return }
                Task {
                    await environment.storeCompletedDownloadInLibrary(
                        id: item.id, at: url, replaceExisting: true,
                        expectedPackageSHA256: candidateDigest,
                        expectedExistingSHA256: currentDigest)
                    replacementItem = nil
                    clearReplacementReviewState()
                }
            }
            .disabled(!replacementReviewEligible)
            Button("Cancel", role: .cancel) { cancelReplacementReview() }
        } message: {
            Text(
                replacementReviewText
                    + "\n\nThe candidate will be validated again, its digest and the current retained digest will be rechecked, and the previous archive and provenance remain in lineage. This does not assert device compatibility or signing authorization."
            )
        }

    }

    private static func downloadRowID(_ id: UUID) -> String { "download-\(id.uuidString)" }
    private static func signingRowID(_ id: UUID) -> String { "signing-\(id.uuidString)" }

    private func resolveActivity(using proxy: ScrollViewProxy) {
        guard let initialActivityID else { return }
        let target = ActivityRowResolver.resolve(
            initialActivityID,
            downloadIDs: Set(downloadStore.items.map(\.id)),
            signingHistoryIDs: Set(downloadStore.signingHistory.map(\.id)),
            signingHistoryLoaded: downloadStore.isSigningHistoryLoaded)
        let rowID: String
        switch target {
        case .download(let id): rowID = Self.downloadRowID(id)
        case .signing(let id): rowID = Self.signingRowID(id)
        case .waitingForSigningHistory: return
        case .missing, .invalid:
            showingMissingActivity = true
            return
        }
        guard focusedRowID != rowID else { return }
        focusedRowID = rowID
        withAppAnimation(.easeInOut(duration: 0.25)) {
            proxy.scrollTo(rowID, anchor: .center)
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if focusedRowID == rowID { focusedRowID = nil }
        }
    }

    private func requestLibraryAdoption(for item: DownloadStore.Item) async {
        guard case .finished(let url) = item.state else { return }
        guard isSafeDownloadPackage(url),
            let info = await environment.libraryStore.inspectPackageInBackground(at: url)
        else {
            Task { await environment.storeCompletedDownloadInLibrary(id: item.id, at: url) }
            return
        }
        if item.expectedBundleIdentifier != nil || item.expectedVersion != nil {
            guard let expectedBundleIdentifier = item.expectedBundleIdentifier,
                let expectedVersion = item.expectedVersion
            else {
                Task { await environment.storeCompletedDownloadInLibrary(id: item.id, at: url) }
                return
            }
            if !ExpectedPackageIdentity(
                bundleIdentifier: expectedBundleIdentifier,
                version: expectedVersion
            ).matches(bundleIdentifier: info.bundleIdentifier, version: info.versionString) {
                Task { await environment.storeCompletedDownloadInLibrary(id: item.id, at: url) }
                return
            }
        }
        let existing = environment.libraryStore.entries.first {
            $0.bundleIdentifier == info.bundleIdentifier
        }
        if let existing,
            !(await environment.libraryStore.hasIdenticalPackage(
                bundleIdentifier: info.bundleIdentifier, to: url))
        {
            await prepareReplacementReview(
                item: item, candidateURL: url,
                candidateInfo: info, currentEntry: existing)
        } else {
            Task { await environment.storeCompletedDownloadInLibrary(id: item.id, at: url) }
        }
    }

    private func prepareReplacementReview(
        item: DownloadStore.Item, candidateURL: URL,
        candidateInfo: AppBundleInfo, currentEntry: LibraryEntry
    ) async {
        guard let currentURL = currentEntry.packageURL,
            currentURL.isFileURL,
            ["ipa", "tipa"].contains(currentURL.pathExtension.lowercased()),
            let currentValues = try? currentURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
            currentValues.isRegularFile == true, currentValues.isSymbolicLink != true,
            currentURL.standardizedFileURL.resolvingSymlinksInPath().path.hasPrefix(
                AppEnvironment.workspaceDirectory.standardizedFileURL.resolvingSymlinksInPath().path + "/")
        else {
            failReplacementReview(
                item: item, candidateURL: candidateURL,
                message: "The current Library archive is missing or outside managed storage. No replacement was attempted.")
            return
        }

        let validator = IPAPackageIntegrityValidator()
        let candidateValidation = await validator.validateInBackground(candidateURL)
        guard candidateValidation.status == .valid || candidateValidation.status == .warnings,
            let candidateReport = candidateValidation.inspection,
            candidateReport.bundleIdentifier == candidateInfo.bundleIdentifier,
            candidateReport.packageSHA256.count == 64
        else {
            failReplacementReview(
                item: item, candidateURL: candidateURL,
                message: "The update candidate did not pass full IPA integrity and identity validation. The current package was preserved.")
            return
        }
        let candidateDetails = try? await Task.detached(priority: .utility) {
            let digest = try InstallPipeline.artifactSHA256(at: candidateURL).lowercased()
            let manifest = try? PackageAnalysisService.manifest(for: candidateURL, report: candidateReport)
            return (digest, manifest)
        }.value
        let currentDetails = try? await Task.detached(priority: .utility) {
            let report = try IPAInspectionService().inspect(currentURL)
            let digest = try InstallPipeline.artifactSHA256(at: currentURL).lowercased()
            let manifest = try? PackageAnalysisService.manifest(for: currentURL, report: report)
            return (report, digest, manifest)
        }.value
        guard let candidateDetails, let currentDetails,
            candidateDetails.0.caseInsensitiveCompare(candidateReport.packageSHA256) == .orderedSame,
            currentDetails.1.caseInsensitiveCompare(currentDetails.0.packageSHA256) == .orderedSame,
            let candidateManifest = candidateDetails.1,
            let currentManifest = currentDetails.2
        else {
            failReplacementReview(
                item: item, candidateURL: candidateURL,
                message: "Package contents or manifests changed or could not be fully inspected. Reinspect both files before updating.")
            return
        }

        do {
            let comparison = try await PackageComparisonService.compareInBackground(
                .init(
                    report: currentDetails.0, packageURL: currentURL,
                    sourceProvenance: currentEntry.sourceProvenance, manifest: currentManifest),
                .init(
                    report: candidateReport, packageURL: candidateURL,
                    sourceProvenance: item.librarySourceProvenance, manifest: candidateManifest))
            let currentEvidence = PackageConflictAnalyzer.PackageEvidence(
                entry: currentEntry, report: currentDetails.0, manifest: currentManifest,
                verifiedFileSHA256: currentDetails.1, displayLabel: "Current · \(currentEntry.name)")
            let candidateEvidence = PackageConflictAnalyzer.PackageEvidence(
                report: candidateReport, manifest: candidateManifest,
                verifiedFileSHA256: candidateDetails.0, displayLabel: "Update · \(candidateInfo.displayName)")
            let assessment = PackageConflictAnalyzer.assessReplacement(
                current: currentEvidence, candidate: candidateEvidence,
                integrityStatus: candidateValidation.status, comparison: comparison)
            guard assessment.canContinueToConfirmation else {
                let guidance = assessment.findings.prefix(4).map(\.recommendedAction).joined(separator: " ")
                failReplacementReview(
                    item: item, candidateURL: candidateURL,
                    message: guidance.isEmpty
                        ? "The candidate is blocked by replacement safety review."
                        : guidance)
                return
            }
            replacementItem = item
            replacementCandidateSHA256 = candidateDetails.0
            replacementCurrentSHA256 = currentDetails.1
            replacementReviewEligible =
                comparison.metadataDifferences.count < 4_096
                && !comparison.graphAnalysisIncomplete
            let metadata = comparison.metadataDifferences.prefix(8).map(\.field)
            let components = comparison.componentDifferences.prefix(8).map {
                "\($0.change.rawValue) \($0.category) · \($0.path)"
            }
            let findings = assessment.findings.prefix(5).map {
                "\($0.severity.rawValue): \($0.explanation) Next: \($0.recommendedAction)"
            }
            replacementReviewText = [
                "\(currentEntry.name) · \(currentEntry.versionString) → \(candidateInfo.versionString)",
                "Current SHA-256 \(currentDetails.1)",
                "Candidate SHA-256 \(candidateDetails.0)",
                "Architecture and entitlement metadata differences: \(metadata.isEmpty ? "none observed" : metadata.joined(separator: ", "))",
                "Bundle, extension, dependency and executable changes: \(components.isEmpty ? "none observed" : components.joined(separator: "; "))",
                "Comparison completeness: \(comparison.graphAnalysisIncomplete ? "incomplete; replacement confirmation disabled" : "bounded comparison completed")",
                "\(findings.joined(separator: "\\n"))",
            ].joined(separator: "\\n")
            guard replacementReviewEligible else {
                replacementReviewError =
                    "The package graph comparison is incomplete. The existing archive remains unchanged; retry after reviewing complete package inputs."
                replacementItem = nil
                environment.libraryManagementStore.record(
                    .replacePackage, outcome: .failed,
                    packageIdentifier: currentEntry.bundleIdentifier, packageSHA256: candidateDetails.0,
                    sourceName: candidateURL.lastPathComponent,
                    detail: "Replacement review requires a complete bounded comparison.", retryEligible: true)
                return
            }
            replacementReviewURLs = [currentURL, candidateURL]
        } catch {
            failReplacementReview(
                item: item, candidateURL: candidateURL,
                message: "Package comparison failed: \(error.localizedDescription)")
        }
    }

    private func failReplacementReview(
        item: DownloadStore.Item, candidateURL: URL, message: String
    ) {
        replacementReviewEligible = false
        replacementReviewError = message
        environment.downloadStore.recordLibraryImportFailure(message, id: item.id)
        environment.libraryManagementStore.record(
            .replacePackage, outcome: .failed,
            packageIdentifier: item.expectedBundleIdentifier,
            sourceName: candidateURL.lastPathComponent,
            detail: message, retryEligible: true)
    }

    private func clearReplacementReviewState() {
        replacementItem = nil
        replacementReviewURLs = nil
        replacementReviewEligible = false
        replacementCandidateSHA256 = nil
        replacementCurrentSHA256 = nil
        replacementReviewText = ""
        proceedingFromReplacementReview = false
        showingReplacementConfirmation = false
    }

    private func cancelReplacementReview() {
        if let item = replacementItem {
            environment.libraryManagementStore.record(
                .replacePackage,
                outcome: .cancelled, packageIdentifier: item.expectedBundleIdentifier,
                packageSHA256: replacementCandidateSHA256,
                sourceName: item.title,
                detail: "The user cancelled replacement review. The existing retained package and candidate download were preserved.",
                retryEligible: true)
        }
        replacementItem = nil
        replacementReviewURLs = nil
        replacementReviewEligible = false
        replacementCandidateSHA256 = nil
        replacementCurrentSHA256 = nil
        replacementReviewText = ""
        proceedingFromReplacementReview = false
        showingReplacementConfirmation = false
    }

    private func isSafeDownloadPackage(_ url: URL) -> Bool {
        let workspace = AppEnvironment.workspaceDirectory.standardizedFileURL
            .resolvingSymlinksInPath()
        let downloads = workspace.appendingPathComponent("Downloads", isDirectory: true)
            .standardizedFileURL.resolvingSymlinksInPath()
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
        guard url.isFileURL,
            ["ipa", "tipa"].contains(url.pathExtension.lowercased()),
            downloads.path.hasPrefix(workspace.path + "/"),
            resolved.path.hasPrefix(downloads.path + "/"),
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        else { return false }
        return values.isRegularFile == true && values.isSymbolicLink != true
    }

    /// Copy-and-scan fallback for the most recent over-the-air install link.
    private func installLinkCard(_ link: URL) -> some View {
        HStack(alignment: .top, spacing: 12) {
            if showLinkQR {
                QRCodeImage(text: link.absoluteString, side: 92)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text("Last install link")
                    .font(.subheadline.weight(.semibold))
                Text(link.absoluteString)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
            Button {
                UIPasteboard.general.string = link.absoluteString
            } label: {
                Image(systemName: "doc.on.doc")
            }
            .buttonStyle(.bordered)
            .accessibilityLabel("Copy link")
            Button {
                showLinkQR.toggle()
            } label: {
                Image(systemName: showLinkQR ? "xmark" : "qrcode")
            }
            .buttonStyle(.bordered)
            .accessibilityLabel(showLinkQR ? "Hide QR code" : "Show QR code")
        }
        .font(.subheadline)
        .cardStyle()
        .padding(.horizontal)
        .padding(.top, 8)
    }

    enum RowAction {
        case pause, resume, retry, cancel, storeInLibrary, openLibraryEntry
    }

    private func handle(_ action: RowAction, for item: DownloadStore.Item) {
        switch action {
        case .pause: downloadStore.pause(id: item.id)
        case .resume: downloadStore.resume(id: item.id)
        case .retry: downloadStore.retry(id: item.id)
        case .cancel: downloadStore.cancel(id: item.id)
        case .storeInLibrary:
            Task { await requestLibraryAdoption(for: item) }
        case .openLibraryEntry:
            guard let identifier = item.libraryBundleIdentifier else { return }
            environment.pendingLibraryDetail = identifier
            environment.pendingRoute = .library
            dismiss()
        }
    }
}

private struct SigningHistoryActivityRow: View {
    let record: SigningHistoryRecord
    let onDelete: () -> Void

    private var status: String {
        record.deliveryStatus?.displayName ?? record.outcome.rawValue.capitalized
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline) {
                Text(record.displayName ?? record.packageName)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                Spacer()
                Text(status)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(record.outcome == .succeeded ? Theme.success : Theme.warning)
            }
            HStack(spacing: 8) {
                if let version = record.version { Text("Version \(version)") }
                if let bundleIdentifier = record.bundleIdentifier { Text(bundleIdentifier) }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            Text(record.signedAt, style: .relative)
                .font(.caption2)
                .foregroundStyle(.tertiary)
            if let certificateName = record.certificateName {
                Label(certificateName, systemImage: "person.badge.key")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let failure = record.failureReason, record.outcome != .succeeded {
                Text(failure)
                    .font(.caption)
                    .foregroundStyle(Theme.warning)
            }
            HStack {
                Spacer()
                Button("Remove history record", systemImage: "trash", role: .destructive) {
                    onDelete()
                }
                .labelStyle(.iconOnly)
                .accessibilityLabel("Remove signing history record")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle()
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("signing-history-\(record.id.uuidString)")
    }
}

private struct DownloadRow: View {
    let item: DownloadStore.Item
    let onAction: (DownloadsView.RowAction) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: item.isInstall ? "shippingbox" : "arrow.down.circle")
                    .foregroundStyle(Theme.accent)
                Text(item.title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Spacer()
                statusPill
            }

            if let progress = item.installProgress {
                StageProgressBar(progress: progress)
                if let detail = progress.detail {
                    Text(detail)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            } else {
                switch item.state {
                case .running(let received, let total):
                    ProgressView(value: fraction(received: received, total: total))
                        .tint(Theme.accent)
                    HStack {
                        Text(Theme.byteCount(received))
                        Spacer()
                        if let speed = item.speed, speed > 0 {
                            Text("\(Theme.byteCount(Int64(speed)))/s")
                        }
                        if let eta = item.eta {
                            Text("\(format(eta: eta)) left")
                        } else if let total {
                            Text(Theme.byteCount(total))
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                case .paused(let received, let total):
                    ProgressView(value: fraction(received: received, total: total))
                        .tint(Theme.warning)
                    Text("Paused at \(Theme.byteCount(received))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                case .failed(let message):
                    VStack(alignment: .leading, spacing: 3) {
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(Theme.danger)
                        if item.installDiagnostic == nil,
                            let guidance = InstallFailureExplainer.guidance(for: message)
                        {
                            Text(guidance)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                case .verifying:
                    Text("Verifying package bytes…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                case .queued, .finished, .cancelled:
                    EmptyView()
                }
            }

            if let diagnostic = item.installDiagnostic {
                Text("Stopped during \(diagnostic.stage.displayName.lowercased()).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(diagnostic.recovery)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let operation = item.installOperation {
                LabeledContent("Stage", value: operation.state.title)
                    .font(.caption)
                LabeledContent("Evidence", value: operation.report.detail)
                    .font(.caption)
                if let obstacle = operation.obstacle {
                    Text(obstacle.title)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Theme.warning)
                    ForEach(obstacle.guidance.prefix(2), id: \.self) { step in
                        Text(step)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else if let recovery = operation.recovery {
                    Text(recovery.action.title)
                        .font(.caption.weight(.medium))
                }
                if let recovery = operation.recovery, operation.state == .failed {
                    Text(recovery.retryNote)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            if let expectedBundleIdentifier = item.expectedBundleIdentifier,
                let expectedVersion = item.expectedVersion
            {
                Label(
                    "Update candidate · \(expectedVersion) · \(item.releaseChannel ?? "stable")",
                    systemImage: "arrow.up.circle"
                )
                .font(.caption.weight(.medium))
                .foregroundStyle(Theme.accent)
                Text(
                    "Expected bundle: \(expectedBundleIdentifier). This source claim is checked against the inspected IPA before Library publication."
                )
                .font(.caption2)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                if let provenance = item.librarySourceProvenance {
                    Text("Release \(provenance.version) · source \(provenance.feedID.host ?? "publisher feed")")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            } else if item.expectedBundleIdentifier != nil || item.expectedVersion != nil {
                Label("Update identity metadata is incomplete; Library retention is blocked.", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(Theme.warning)
            }
            if let completionNotice = item.completionNotice {
                Text(completionNotice)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("install-completion-notice-\(item.id.uuidString)")
            }
            if let libraryImportError = item.libraryImportError {
                Label(libraryImportError, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(Theme.warning)
            }
            if !item.isInstall,
                case .finished(let downloadedURL) = item.state,
                ["ipa", "tipa"].contains(downloadedURL.pathExtension.lowercased())
            {
                if item.libraryBundleIdentifier != nil {
                    Label(
                        item.libraryPackageWasAlreadyPresent
                            ? "Exact package already stored in Library"
                            : "Stored in Library",
                        systemImage: "checkmark.folder.fill"
                    )
                    .font(.caption)
                    .foregroundStyle(Theme.success)
                    Button("Open in Library", systemImage: "books.vertical") {
                        onAction(.openLibraryEntry)
                    }
                    .buttonStyle(.bordered)
                } else {
                    Text("Downloaded; not yet stored in the Library.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button(
                        (item.expectedBundleIdentifier != nil || item.expectedVersion != nil)
                            ? (item.libraryImportError == nil ? "Validate & retain update" : "Retry update validation")
                            : (item.libraryImportError == nil ? "Store in Library" : "Retry Library storage"),
                        systemImage: "folder.badge.plus"
                    ) {
                        onAction(.storeInLibrary)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                }
            }
            if item.isInstall, item.deliveryChannel == .export,
                case .finished(let outputURL) = item.state
            {
                ShareLink(item: outputURL) {
                    Label("Share signed IPA", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.bordered)
            }

            if controlsVisible {
                HStack {
                    Spacer()
                    if !item.isInstall {
                        switch item.state {
                        case .running:
                            Button("Pause") { onAction(.pause) }
                                .buttonStyle(.bordered)
                        case .paused:
                            Button("Resume") { onAction(.resume) }
                                .buttonStyle(.borderedProminent)
                                .tint(Theme.accent)
                        default:
                            EmptyView()
                        }
                    }
                    if item.canRetry {
                        Button("Retry", systemImage: "arrow.clockwise") { onAction(.retry) }
                            .buttonStyle(.borderedProminent)
                            .tint(Theme.accent)
                    }
                    if isActive {
                        Button("Cancel", role: .destructive) { onAction(.cancel) }
                            .buttonStyle(.bordered)
                    }
                }
                .font(.subheadline)
            }
        }
        .cardStyle()
        .accessibilityElement(children: .contain)
    }

    private var isActive: Bool {
        item.state.isActive
    }

    private var controlsVisible: Bool {
        switch item.state {
        case .running, .paused:
            return true
        default:
            return item.canRetry || (item.isInstall && isActive)
        }
    }

    private func format(eta: TimeInterval) -> String {
        let seconds = max(0, Int(eta.rounded()))
        if seconds >= 3600 {
            return String(
                format: "%d:%02d:%02d", seconds / 3600,
                (seconds % 3600) / 60, seconds % 60)
        }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    private func fraction(received: Int64, total: Int64?) -> Double? {
        guard let total, total > 0 else { return nil }
        return Double(received) / Double(total)
    }

    @ViewBuilder
    private var statusPill: some View {
        switch item.state {
        case .queued:
            StatusPill(text: "queued", color: .secondary)
        case .running:
            StatusPill(text: "downloading", color: Theme.accent)
        case .paused:
            StatusPill(text: "paused", color: Theme.warning)
        case .verifying:
            StatusPill(text: "verifying", color: Theme.accent)
        case .finished:
            if item.isInstall {
                switch item.deliveryChannel {
                case .some(.ota):
                    StatusPill(text: "OTA handoff", color: Theme.success)
                case .some(.export):
                    StatusPill(text: "exported", color: Theme.success)
                case .some(.tunnel):
                    if item.completionNotice?.hasPrefix("InstallationProxy confirmed") == true {
                        StatusPill(text: "installed on device", color: Theme.success)
                    } else {
                        StatusPill(text: "verify device", color: Theme.warning)
                    }
                case .none:
                    StatusPill(text: "verify result", color: Theme.warning)
                }
            } else if item.libraryBundleIdentifier != nil {
                StatusPill(text: "stored in Library", color: Theme.success)
            } else {
                StatusPill(text: "downloaded", color: Theme.accent)
            }
        case .failed:
            StatusPill(text: "failed", color: Theme.danger)
        case .cancelled:
            StatusPill(text: "cancelled", color: .secondary)
        }
    }
}
