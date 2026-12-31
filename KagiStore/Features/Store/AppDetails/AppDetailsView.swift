//
//  AppDetailsView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// Resolves the exact visible publication without falling back when a chosen
/// feed or link disappears during refresh.
enum AppDetailsPublicationSelection {
    static func resolve(
        _ candidates: [SourceCatalog.Publication],
        selectedPublicationID: String?,
        selectedSourceFeedURL: URL?
    ) -> SourceCatalog.Publication? {
        if let selectedPublicationID {
            return candidates.first { $0.id == selectedPublicationID }
        }
        if let selectedSourceFeedURL {
            let sourceCandidates = candidates.filter { $0.source.id == selectedSourceFeedURL }
            return sourceCandidates.count == 1 ? sourceCandidates[0] : nil
        }
        return candidates.count == 1 ? candidates[0] : nil
    }
}

/// App detail sheet: description, versions, and install entry points.
struct AppDetailsView: View {
    let app: StoreApp
    private let embedsNavigationStack: Bool

    @EnvironmentObject private var sourceStore: SourceStore
    @EnvironmentObject private var libraryStore: LibraryStore
    @EnvironmentObject private var downloadStore: DownloadStore
    @EnvironmentObject private var signingStore: SigningStore
    @EnvironmentObject private var packageOptionsStore: PackageOptionsStore
    @Environment(\.dismiss) private var dismiss

    @State private var selectedVersion: AppVersion?
    @State private var selectedSourceFeedURL: URL?
    @State private var selectedPublicationID: String?
    @State private var deliveryChannel: InstallRequest.Channel = .export
    @State private var isInstalling = false
    @State private var isDownloadingForLibrary = false
    @State private var showPackageOptions = false
    @State private var isDescriptionExpanded = false
    /// The inspector's reading of this app's retained package, when there is
    /// one. `nil` means nothing has been inspected, never "clean".
    @State private var inspectedBundle: AppBundleInfo?

    init(
        app: StoreApp,
        initialSourceFeedURL: URL? = nil,
        embedsNavigationStack: Bool = true
    ) {
        self.app = app
        self.embedsNavigationStack = embedsNavigationStack
        _selectedSourceFeedURL = State(initialValue: initialSourceFeedURL)
    }

    private var sources: [AppSource] {
        sourceStore.sources(publishing: app.bundleIdentifier)
    }

    private var chosenVersion: AppVersion {
        selectedVersion ?? app.latestVersion ?? AppVersion(versionString: "0", links: [])
    }

    /// Every feed/link publication for the selected version, in source/feed order.
    /// Candidate identity excludes signed retrieval URL query parameters.
    private var sourceCandidates: [SourceCatalog.Publication] {
        sourceStore.catalog.publications(
            bundleIdentifier: app.bundleIdentifier,
            version: chosenVersion)
    }

    private var selectedSourceCandidate: SourceCatalog.Publication? {
        AppDetailsPublicationSelection.resolve(
            sourceCandidates,
            selectedPublicationID: selectedPublicationID,
            selectedSourceFeedURL: selectedSourceFeedURL)
    }

    private var shouldShowPublicationPicker: Bool {
        sourceCandidates.count > 1
            || (selectedSourceCandidate == nil && !sourceCandidates.isEmpty
                && (selectedPublicationID != nil || selectedSourceFeedURL != nil))
    }

    private var installableLink: AppDownloadLink? {
        guard chosenVersion.parsedVersion.isValid,
            let link = selectedSourceCandidate?.link,
            link.platform == .device,
            link.url.scheme?.lowercased() == "https"
        else { return nil }
        return link
    }

    private var selectedSourceProvenance: LibraryEntry.SourceProvenance? {
        guard let candidate = selectedSourceCandidate, installableLink != nil else { return nil }
        return LibraryEntry.SourceProvenance(
            feedID: candidate.source.id,
            appRecordID: candidate.app.bundleIdentifier,
            version: candidate.version.versionString,
            linkID: candidate.linkID)
    }

    private var currentOSVersion: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
    }

    /// The publisher's whole window, not only its floor: a build published for
    /// an older iOS installs here and then misbehaves, and saying so is the
    /// difference between a warning and a surprise.
    private var compatibilityVerdict: StoreCompatibility.Verdict {
        StoreCompatibility.evaluate(
            minimumOSVersion: chosenVersion.minOSVersion,
            maximumOSVersion: chosenVersion.maxOSVersion,
            deviceVersion: currentOSVersion)
    }

    private var compatibilitySummary: String {
        if let warning = compatibilityVerdict.warning { return warning }
        guard let minimumOS = chosenVersion.minOSVersion else {
            return "Minimum iOS version not published"
        }
        return VersionNumber(minimumOS) <= VersionNumber(currentOSVersion)
            ? "Compatible with iOS \(currentOSVersion)"
            : "Requires iOS \(minimumOS) or later"
    }

    private func publicationLabel(_ publication: SourceCatalog.Publication) -> String {
        let size = publication.link.size.map { Theme.byteCount($0) } ?? "size unavailable"
        let channel = publication.version.channel.map { " · \($0.capitalized)" } ?? ""
        return
            "\(publication.source.name) · \(publication.app.name) · \(publication.recordLabel) · \(publication.link.platform.rawValue.capitalized) · \(size)\(channel)"
    }

    private var linkAvailabilityMessage: String {
        guard chosenVersion.parsedVersion.isValid else {
            return "This source release has a missing or malformed version and cannot be queued as an update."
        }
        if selectedSourceCandidate == nil,
            selectedPublicationID != nil || selectedSourceFeedURL != nil
        {
            return sourceCandidates.isEmpty
                ? "The selected source no longer publishes this version. Choose another repository or version."
                : "The selected publication changed or disappeared. Choose the exact source and link again."
        }
        if selectedSourceCandidate == nil, sourceCandidates.count > 1 {
            return "Choose the exact source feed and download link before continuing."
        }
        guard let publication = selectedSourceCandidate else {
            return "No exact feed publication was found for this version."
        }
        guard publication.link.platform == .device else {
            return "The selected feed link is for a simulator or tweak package, not a device IPA."
        }
        guard publication.link.url.scheme?.lowercased() == "https" else {
            return "This feed link is not HTTPS, so download and signing actions are disabled."
        }
        return "No installable device IPA is available for this version."
    }

    private var isSelectedVersionUpdate: Bool {
        guard
            let existing = libraryStore.entries.first(where: {
                $0.bundleIdentifier == app.bundleIdentifier
            }), chosenVersion.parsedVersion.isValid
        else { return false }
        return chosenVersion.parsedVersion > existing.updateComparisonVersion
    }

    private var hasSigningInputs: Bool {
        signingStore.hasUsableIdentity
            && signingStore.hasProfileForSigning(bundleIdentifier: app.bundleIdentifier)
    }

    private var latestAppHistory: SigningHistoryRecord? {
        downloadStore.signingHistory.first {
            $0.bundleIdentifier == app.bundleIdentifier
        }
    }

    private var managementFacts: AppManagementFacts {
        let libraryEntry = libraryStore.entries.first {
            $0.bundleIdentifier == app.bundleIdentifier
        }
        let matchingDownloads = downloadStore.items.filter { item in
            item.libraryBundleIdentifier == app.bundleIdentifier
                || item.librarySourceProvenance?.appRecordID == app.bundleIdentifier
        }
        let latestDownload = matchingDownloads.last
        let operation: AppManagementOperation? = latestDownload.flatMap { item in
            if item.isInstall { return nil }
            switch item.state {
            case .queued: return .queued
            case .running, .paused, .verifying: return .downloading
            case .failed: return .failed
            case .cancelled: return .cancelled
            case .finished: return .downloaded
            }
        }
        let history = latestAppHistory
        let signing: AppManagementSigning? = {
            if let latestDownload, latestDownload.isInstall {
                switch latestDownload.state {
                case .queued, .running, .paused, .verifying: return .inProgress
                case .failed: return .failed
                case .cancelled, .finished: break
                }
            }
            if libraryEntry?.status == .signing { return .inProgress }
            if libraryEntry?.status == .failed { return .failed }
            if libraryEntry?.status == .ready { return .signed }
            if libraryEntry?.status == .imported { return .required }
            if history?.outcome == .failed { return .failed }
            if history?.outcome == .succeeded { return .signed }
            return nil
        }()
        let delivery: AppManagementDelivery? = {
            if libraryEntry?.status == .installing { return .installationPendingConfirmation }
            switch history?.deliveryStatus {
            case .some(.exported): return .exported
            case .some(.otaHandoffAccepted): return .otaHandoffCompleted
            case .some(.deviceInstallRequested): return .installationPendingConfirmation
            case .some(.deviceInstallConfirmed): return .deviceConfirmedInstalled
            default: return nil
            }
        }()
        let confirmedInstalled =
            libraryEntry?.status == .installed
            && libraryEntry?.installedVersionString != nil
            || history?.deliveryStatus == .deviceInstallConfirmed
        let hasUpdate =
            libraryEntry.map { entry in
                VersionNumber(app.latestVersion?.versionString ?? chosenVersion.versionString)
                    > VersionNumber(
                        entry.packageURL == nil
                            ? (entry.installedVersionString ?? entry.versionString)
                            : entry.versionString)
            } ?? false
        let localPackageAvailable =
            libraryEntry?.packageURL.map {
                FileManager.default.fileExists(atPath: $0.path)
                    && ["ipa", "tipa"].contains($0.pathExtension.lowercased())
            } ?? false
        let activityID = latestDownload?.id.uuidString ?? history?.id.uuidString
        let isExactPackageAvailable = sourceCandidates.contains { candidate in
            candidate.link.platform == .device
                && candidate.link.url.scheme?.lowercased() == "https"
        }
        let sourceURL =
            selectedSourceCandidate?.source.id
            ?? (selectedSourceFeedURL.flatMap { selected in
                sources.first(where: { $0.id == selected })?.id
            })
            ?? sources.first?.id
        let canAddToLibrary: Bool
        if let latestDownload, case .finished(let url) = latestDownload.state {
            canAddToLibrary =
                ["ipa", "tipa"].contains(url.pathExtension.lowercased())
                && FileManager.default.fileExists(atPath: url.path)
        } else {
            canAddToLibrary = false
        }
        return AppManagementFacts(
            bundleIdentifier: app.bundleIdentifier,
            isPublished: true,
            sourceAvailable: !sources.isEmpty,
            exactDevicePackageAvailable: isExactPackageAvailable,
            isInLibrary: libraryEntry != nil,
            localPackageAvailable: localPackageAvailable,
            operation: operation,
            signing: signing,
            delivery: delivery,
            hasUpdate: hasUpdate,
            libraryPackageOutdated: libraryEntry?.packageURL != nil && hasUpdate,
            deviceConfirmedInstalled: confirmedInstalled,
            hasSigningInputs: hasSigningInputs,
            hasActivity: activityID != nil,
            canOpen: false,
            canAddToLibrary: canAddToLibrary,
            canRemoveFromLibrary: libraryEntry != nil,
            canRetry: latestDownload?.canRetry == true,
            canCancel: latestDownload?.state.isActive == true,
            sourceURL: sourceURL,
            activityID: activityID)
    }

    private var managementSnapshot: AppManagementSnapshot {
        AppManagementStateResolver.resolve(managementFacts)
    }

    private var managementActions: Set<AppManagementAction> {
        Set(AppManagementActionResolver.resolve(managementFacts).map(\.action))
    }

    @ViewBuilder
    var body: some View {
        if embedsNavigationStack {
            NavigationStack {
                detailContent
            }
        } else {
            detailContent
        }
    }

    private var detailContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.section) {
                header
                metricsSection
                metadataSection
                capabilitiesSection
                if !app.screenshots.isEmpty {
                    screenshotsSection
                }
                if let latestAppHistory {
                    acquisitionSection(latestAppHistory)
                }
                if let description = app.appDescription, !description.isEmpty {
                    descriptionSection(description)
                }
                versionsSection
                if let releaseNotes = chosenVersion.localizedDescription,
                    !releaseNotes.isEmpty
                {
                    whatsNewSection(releaseNotes)
                }
                if !appNews.isEmpty {
                    appNewsSection
                }
                if !developerApps.isEmpty {
                    developerAppsSection
                }
                if !recommendations.isEmpty {
                    recommendationsSection
                }
                sourcesSection
            }
            .padding()
        }
        .screenBackground()
        .navigationTitle(app.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showPackageOptions = true
                } label: {
                    Label("Package options", systemImage: "slider.horizontal.3")
                        .labelStyle(.iconOnly)
                        .foregroundStyle(
                            packageOptionsStore.isCustomized
                                ? Theme.accent : Color.secondary)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Done") { dismiss() }
            }
        }
        .sheet(isPresented: $showPackageOptions) {
            PackageOptionsSheet()
                .kagiEnvironment()
        }
        .safeAreaInset(edge: .bottom) {
            installBar
        }
        .onAppear {
            selectedVersion = app.latestVersion
        }
        // Reading the retained package is inspection work, not layout: it
        // happens in a task, for apps that actually have a package, and a
        // failure leaves the card saying "not inspected" instead of failing
        // the screen.
        .task(id: retainedPackageURL) {
            guard let url = retainedPackageURL else {
                inspectedBundle = nil
                return
            }
            inspectedBundle = await libraryStore.inspectPackageInBackground(at: url)
        }
        .onChange(of: selectedVersion?.versionString) { _, _ in
            selectedPublicationID = nil
        }
    }

    // MARK: - Sections

    /// The Library's copy of this app, matched on bundle identifier.
    private var libraryEntry: LibraryEntry? {
        libraryStore.entries.first { $0.bundleIdentifier == app.bundleIdentifier }
    }

    private var retainedPackageURL: URL? { libraryEntry?.packageURL }

    private var header: some View {
        HStack(spacing: 16) {
            AppIconView(url: app.iconURL, size: 84)
            VStack(alignment: .leading, spacing: 6) {
                Text(app.name)
                    .font(.title2.weight(.bold))
                    .lineLimit(2)
                if let subtitle = app.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                if let developer = app.developerName, !developer.isEmpty {
                    Text(developer)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 8) {
                    StatusPill(text: app.category.displayName, color: Theme.accentSoft)
                    if let state = managementSnapshot.primaryState {
                        StatusPill(text: state.label, color: Theme.accentSoft)
                    }
                    Text(chosenVersion.versionString)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            Spacer(minLength: 8)
            acquirePill
        }
    }

    /// The pillar control, where Apple keeps it: in the header beside the name.
    ///
    /// It reads the same `AppManagementFacts` as the rest of the page, so the
    /// pill and the state list below can never tell two different stories.
    private var acquirePill: StoreAcquirePill {
        StoreAcquirePill(phase: acquirePhase, title: isSelectedVersionUpdate ? "UPDATE" : "GET") {
            if acquirePhase == .open {
                dismiss()
            } else {
                startInstall()
            }
        }
    }

    private var acquirePhase: StoreAcquirePill.Phase {
        let facts = managementFacts
        if facts.canOpen || facts.deviceConfirmedInstalled
            || managementSnapshot.contains(.deviceConfirmedInstalled)
        {
            return .open
        }
        if isInstalling || isDownloadingForLibrary
            || managementSnapshot.contains(.downloading)
            || managementSnapshot.contains(.signingInProgress)
        {
            // The ring follows the transfer's own byte counter when the queue
            // has one for this app; before the first sample arrives it stays a
            // spinner rather than drawing a ring at an invented angle.
            return .working(progress: liveDownloadFraction)
        }
        return .get
    }

    /// This app's own transfer, as a fraction in `0...1`.
    ///
    /// Matching is by the package identity the queue recorded — the expected
    /// bundle identifier for an install job, or the Library identifier once it
    /// has landed — so another app's download can never move this ring.
    private var liveDownloadFraction: Double? {
        let identifier = app.bundleIdentifier
        let candidates = downloadStore.items.filter { item in
            item.state.isActive
                && (item.expectedBundleIdentifier == identifier
                    || item.libraryBundleIdentifier == identifier)
        }
        guard let item = candidates.first else { return nil }
        return item.installProgress?.fraction ?? item.state.fraction
    }

    // MARK: - Facts

    /// The metrics Apple keeps under the app's name.
    private var metricsSection: some View {
        let version = chosenVersion.versionString
        let size = selectedSourceCandidate?.link.size
        let checksum = selectedSourceCandidate?.link.checksum ?? chosenVersion.preferredLink?.checksum
        let hasChecksum = !(checksum ?? "").isEmpty
        let metrics: [StoreMetricsStrip.Metric] = [
            .init(label: "Version", value: version),
            .init(label: "Size", value: size.map { Theme.byteCount($0) } ?? "Not published"),
            .init(
                label: "SHA-256",
                value: hasChecksum ? "Published" : "Not published",
                detail: hasChecksum ? Self.shortDigest(checksum) : nil,
                isWarning: !hasChecksum),
            .init(
                label: "Sources",
                value: sources.count == 1 ? "1 source" : "\(sources.count) sources"),
        ]
        return StoreMetricsStrip(metrics: metrics)
    }

    private static func shortDigest(_ digest: String?) -> String? {
        guard let digest, digest.count >= 16, VerifiedArchiveHash.isWellFormed(digest) else {
            return nil
        }
        return "\(digest.prefix(8))…\(digest.suffix(8))"
    }

    /// App Privacy's shape, filled from the inspector when a package exists and
    /// from the feed when it does not.
    private var capabilitiesSection: some View {
        let report = inspectedBundle
        let minimumOS = report?.minimumOSVersion ?? chosenVersion.minOSVersion
        let linkedLibraries = report?.linkedLibraries?.count ?? 0
        let extensions = report?.extensions.count ?? 0
        var rows: [StoreCapabilitiesCard.Row] = []

        rows.append(
            .init(
                title: "Escape scan",
                value: linkedLibraries > 0
                    ? "\(linkedLibraries) injected librar\(linkedLibraries == 1 ? "y" : "ies") linked outside the system paths. The gate runs again before install."
                    : (report == nil
                        ? "Not inspected yet. The escape gate runs on the package before any install."
                        : "No injected libraries outside the system paths were found."),
                systemImage: "lock.shield.fill",
                source: report == nil ? .policy : .inspected,
                isWarning: linkedLibraries > 0))

        rows.append(
            .init(
                title: "Bundle extensions",
                value: report == nil
                    ? "Unknown until the package is inspected."
                    : (extensions == 0
                        ? "None: a single app bundle."
                        : "\(extensions) nested extension\(extensions == 1 ? "" : "s") signed with the app."),
                systemImage: "square.stack.3d.up.fill",
                source: report == nil ? .feed : .inspected))

        rows.append(
            .init(
                title: "Minimum iOS",
                value: minimumOS ?? "Not published by the feed or the package.",
                systemImage: "iphone.gen3",
                source: minimumOS == nil ? .feed : (report?.minimumOSVersion != nil ? .inspected : .feed),
                isWarning: minimumOS == nil))

        let encryptionVerdict: String
        var encryptionIsWarning = false
        switch report?.isEncrypted {
        case .some(true):
            encryptionVerdict = "FairPlay-encrypted: the scan cannot read inside, and sealing needs a decrypted copy."
            encryptionIsWarning = true
        case .some(false):
            encryptionVerdict = "Not encrypted; the binaries were readable."
        case .none:
            encryptionVerdict = "Unknown until the package is inspected."
        }
        rows.append(
            .init(
                title: "Encryption",
                value: encryptionVerdict,
                systemImage: "checkmark.seal.fill",
                source: report == nil ? .feed : .inspected,
                isWarning: encryptionIsWarning))

        let liveContainerVerdict: String
        switch report?.isEncrypted {
        case .some(false):
            liveContainerVerdict = "Compatible: LiveContainer runs unencrypted guest apps."
        case .some(true):
            liveContainerVerdict = "Not covered: LiveContainer cannot run a FairPlay-encrypted binary."
        case .none:
            liveContainerVerdict = "Unknown until the package is inspected."
        }
        rows.append(
            .init(
                title: "LiveContainer",
                value: liveContainerVerdict,
                systemImage: "shippingbox.and.arrow.backward.fill",
                source: report == nil ? .feed : .inspected))

        return StoreCapabilitiesCard(
            rows: rows,
            footnote: report == nil
                ? "Import this app into your Library to read its entitlements, extensions, encryption and linked libraries."
                : nil)
    }

    private var metadataSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "App Information")
            VStack(alignment: .leading, spacing: 7) {
                LabeledContent("Bundle ID", value: app.bundleIdentifier)
                    .textSelection(.enabled)
                LabeledContent("Version", value: chosenVersion.versionString)
                if let minimumOS = chosenVersion.minOSVersion {
                    LabeledContent("Minimum iOS", value: minimumOS)
                } else {
                    LabeledContent("Minimum iOS", value: "Not published")
                }
                LabeledContent("Compatibility", value: compatibilitySummary)
                LabeledContent(
                    "Selected source",
                    value: selectedSourceCandidate?.source.name ?? "No exact publication")
                LabeledContent(
                    "Available from",
                    value: sources.count == 1 ? "1 source" : "\(sources.count) sources")
                LabeledContent("Build number", value: "Not published in supported feed metadata")
                if let size = selectedSourceCandidate?.link.size {
                    LabeledContent("Download size", value: Theme.byteCount(size))
                } else {
                    LabeledContent("Download size", value: "Not published")
                }
                Text("Architecture metadata is not available in the supported feed model.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .font(.subheadline)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardStyle()
        }
    }

    private var screenshotsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Screenshots")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(Array(app.screenshots.prefix(12).enumerated()), id: \.offset) { item in
                        AppScreenshotView(url: item.element)
                            .accessibilityLabel("App screenshot")
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private func acquisitionSection(_ record: SigningHistoryRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Your Recent Activity")
            VStack(alignment: .leading, spacing: 4) {
                Text(record.deliveryStatus?.displayName ?? record.outcome.rawValue.capitalized)
                    .font(.subheadline.weight(.semibold))
                HStack(spacing: 8) {
                    if let version = record.version {
                        Text("Version \(version)")
                    }
                    Text(record.signedAt, style: .relative)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                Text(activityExplanation(for: record))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let provenance = record.sourceProvenance {
                    Text(
                        "Source \(provenance.feedID.host ?? provenance.feedID.absoluteString) · \(provenance.appRecordID) · \(provenance.version)"
                    )
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .textSelection(.enabled)
                }
                if let failure = record.failureReason {
                    Text(failure)
                        .font(.caption)
                        .foregroundStyle(Theme.warning)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardStyle()
        }
    }

    private func activityExplanation(for record: SigningHistoryRecord) -> String {
        switch record.deliveryStatus {
        case .some(.exported):
            "A signed IPA was exported. This does not mean it was installed."
        case .some(.otaHandoffAccepted):
            "iOS accepted the OTA handoff. Installation is not confirmed."
        case .some(.signedArtifact):
            "A signed artifact is available; no delivery confirmation was recorded."
        case .some(.deviceInstallRequested):
            "A device installation was requested, but confirmation is pending."
        case .some(.deviceInstallConfirmed):
            "The device confirmed this installation."
        case .some(.failed):
            "Signing succeeded or was attempted, but delivery failed."
        case .some(.cancelled):
            "This signing or delivery attempt was cancelled."
        case .some(.interrupted):
            "This attempt was interrupted and was not resumed automatically."
        case .some(.notStarted), .none:
            "The signing workflow did not record a delivery result."
        }
    }

    private func descriptionSection(_ description: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "About")
            Text(description)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineSpacing(3)
                .lineLimit(isDescriptionExpanded ? nil : 5)
            if description.count > 160 {
                Button(isDescriptionExpanded ? "Show less" : "Show more") {
                    isDescriptionExpanded.toggle()
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Theme.accent)
            }
            if let website = app.websiteURL {
                Link(destination: website) {
                    Label(
                        website.host ?? website.absoluteString,
                        systemImage: "safari"
                    )
                    .font(.subheadline)
                }
            }
        }
    }

    /// News stories the feeds attach to this bundle identifier.
    private var appNews: [SourceNewsItem] {
        sourceStore.catalog.news().filter {
            $0.appIdentifier == app.bundleIdentifier
        }
    }

    private var appNewsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "News")
            ForEach(appNews.prefix(5), id: \.self) { item in
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                    if let caption = item.caption {
                        Text(caption)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                    }
                    HStack(spacing: 8) {
                        if let date = item.date {
                            Text(Theme.shortDate(date))
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        if let url = item.url {
                            Link("Read more", destination: url)
                                .font(.caption2.weight(.medium))
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .cardStyle()
            }
        }
    }

    private var developerApps: [SourceCatalog.Entry] {
        guard let developer = app.developerName?.trimmingCharacters(in: .whitespacesAndNewlines),
            !developer.isEmpty
        else { return [] }
        return sourceStore.catalog.entries.filter { entry in
            guard entry.app.bundleIdentifier != app.bundleIdentifier,
                let candidate = entry.app.developerName?.trimmingCharacters(in: .whitespacesAndNewlines)
            else { return false }
            return candidate.localizedCaseInsensitiveCompare(developer) == .orderedSame
        }
    }

    private var developerAppsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "More from \(app.developerName ?? "Developer")")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(developerApps, id: \.app.bundleIdentifier) { entry in
                        NavigationLink {
                            AppDetailsView(
                                app: entry.app, initialSourceFeedURL: preferredSourceFeedURL(for: entry), embedsNavigationStack: false
                            )
                            .kagiEnvironment()
                        } label: {
                            VStack(alignment: .leading, spacing: 7) {
                                AppIconView(url: entry.app.iconURL, size: 62)
                                Text(entry.app.name)
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(2)
                            }
                            .frame(width: 108, alignment: .leading)
                            .padding(10)
                            .cardStyle()
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var recommendations: [SourceCatalog.Entry] {
        sourceStore.catalog.relatedEntries(for: app, limit: 8)
    }

    /// Keep the current publisher context when a recommended app is also
    /// available from that feed; otherwise prefer another feed already used
    /// by this app before falling back to the catalog's stable source order.
    private func preferredSourceFeedURL(for entry: SourceCatalog.Entry) -> URL? {
        guard !entry.sources.isEmpty else { return nil }
        if let selectedSourceFeedURL, entry.sources.contains(selectedSourceFeedURL) {
            return selectedSourceFeedURL
        }
        let currentSourceIDs = Set(sources.map(\.id))
        return entry.sources.first(where: currentSourceIDs.contains) ?? entry.sources.first
    }

    private var recommendationsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "You Might Also Like")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(recommendations, id: \.app.bundleIdentifier) { entry in
                        NavigationLink {
                            AppDetailsView(
                                app: entry.app, initialSourceFeedURL: preferredSourceFeedURL(for: entry), embedsNavigationStack: false
                            )
                            .kagiEnvironment()
                        } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                AppIconView(url: entry.app.iconURL, size: 64)
                                Text(entry.app.name)
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                Text(entry.app.category.displayName)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(width: 112, alignment: .leading)
                            .padding(10)
                            .background(
                                Theme.cardBackground,
                                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                            )
                            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("View recommended app, \(entry.app.name)")
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private func whatsNewSection(_ notes: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "What's New")
            Text(notes)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .cardStyle()
        }
    }

    private var versionsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Versions")
            ForEach(app.versions, id: \.self) { version in
                Button {
                    selectedVersion = version
                    selectedSourceFeedURL = nil
                    selectedPublicationID = nil
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(version.versionString)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                            HStack(spacing: 6) {
                                if let channel = version.channel {
                                    Text(channel.capitalized)
                                        .fontWeight(.semibold)
                                }
                                if let date = version.date {
                                    Text(Theme.shortDate(date))
                                }
                                if let minimumOS = version.minOSVersion {
                                    Text("iOS \(minimumOS)+")
                                }
                                if let link = version.preferredLink {
                                    Text(platformName(link.platform))
                                }
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let size = version.preferredLink?.size {
                            Text(Theme.byteCount(size))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if version == chosenVersion {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(Theme.accent)
                        }
                    }
                    .cardStyle()
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func platformName(_ platform: AppDownloadLink.Platform) -> String {
        switch platform {
        case .device: "Device"
        case .simulator: "Simulator"
        case .tweak: "Tweak"
        }
    }

    private var sourcesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Available from")
            ForEach(sources) { source in
                HStack {
                    Image(systemName: "antenna.radiowaves.left.and.right")
                        .foregroundStyle(Theme.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(source.name)
                            .font(.subheadline)
                        Text(source.id.host ?? source.id.absoluteString)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                }
                .cardStyle()
            }
        }
    }

    private var installBar: some View {
        VStack(spacing: 8) {
            if shouldShowPublicationPicker {
                Picker(
                    "Source and download link",
                    selection: Binding(
                        get: { selectedSourceCandidate?.id ?? "" },
                        set: { publicationID in
                            guard !publicationID.isEmpty else {
                                selectedPublicationID = nil
                                selectedSourceFeedURL = nil
                                return
                            }
                            selectedPublicationID = publicationID
                            selectedSourceFeedURL =
                                sourceCandidates.first {
                                    $0.id == publicationID
                                }?.source.id
                        })
                ) {
                    Text("Choose a source and link").tag("")
                    ForEach(sourceCandidates) { candidate in
                        Text(publicationLabel(candidate)).tag(candidate.id)
                    }
                }
                .pickerStyle(.menu)
                .accessibilityLabel("Choose exact source feed and download link for this version")
            }
            Picker("Delivery", selection: $deliveryChannel) {
                Text("Export IPA").tag(InstallRequest.Channel.export)
                Text("OTA handoff").tag(InstallRequest.Channel.ota)
                Text("Paired device").tag(InstallRequest.Channel.tunnel)
            }
            .pickerStyle(.segmented)
            PrimaryButton(
                title: isInstalling ? "Starting…" : installTitle,
                systemImage: deliveryChannel == .export
                    ? "square.and.arrow.down"
                    : (deliveryChannel == .ota ? "arrow.up.forward.app" : "iphone.and.arrow.down"),
                isEnabled: !isInstalling && !isDownloadingForLibrary
                    && installableLink != nil && managementActions.contains(.sign)
                    && (deliveryChannel != .tunnel || InstallTargetResolver.storedDeviceUDID() != nil)
            ) {
                startInstall()
            }
            Button {
                startDownloadForLibrary()
            } label: {
                if isDownloadingForLibrary {
                    Label("Queuing download…", systemImage: "arrow.down.circle")
                } else {
                    Label(
                        isSelectedVersionUpdate
                            ? "Download update to Downloads"
                            : "Download IPA for Library",
                        systemImage: "folder.badge.plus")
                }
            }
            .buttonStyle(.bordered)
            .disabled(
                isInstalling || isDownloadingForLibrary || installableLink == nil
                    || !managementActions.contains(.download))
            if installableLink == nil {
                Text(linkAvailabilityMessage)
                    .font(.caption)
                    .foregroundStyle(Theme.warning)
            }
            Text("A plain download is not yet a Library entry. When it finishes, store it from Downloads; signing is a separate action.")
                .font(.caption2)
                .foregroundStyle(.secondary)
            if !signingStore.hasUsableIdentity {
                Text("Import a usable signing identity in Profile → Certificates to enable signing and delivery.")
                    .font(.caption)
                    .foregroundStyle(Theme.warning)
            } else if !signingStore.hasProfileForSigning(bundleIdentifier: app.bundleIdentifier) {
                Text("Import a valid provisioning profile for this app and signing identity in Profile → Certificates.")
                    .font(.caption)
                    .foregroundStyle(Theme.warning)
            }
            Text(
                deliveryChannel == .export
                    ? "Downloads, signs and exports the IPA to Files. It is not installed on a device."
                    : (deliveryChannel == .ota
                        ? "Downloads and signs, then opens iOS's OTA handoff. KagiStore cannot confirm installation."
                        : "Downloads and signs, then installs through the authenticated RemotePairing device session. A saved device record and confirmed peer fingerprint are required.")
            )
            .font(.caption2)
            .foregroundStyle(.secondary)
            if let link = installableLink {
                Text(Theme.byteCount(link.size))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding()
        .adaptiveMaterialBackground(SurfaceMaterials.bar)
    }

    private var installTitle: String {
        let action =
            isSelectedVersionUpdate
            ? "Update"
            : (managementSnapshot.contains(.inLibrary) ? "Re-download" : "Get")
        return deliveryChannel == .export
            ? "\(action) · Sign & Export"
            : "\(action) · Sign & OTA Handoff"
    }

    private func startDownloadForLibrary() {
        guard let link = installableLink,
            link.url.scheme?.lowercased() == "https"
        else { return }
        isDownloadingForLibrary = true
        let libraryOrigin = selectedSourceCandidate.map { LibraryEntry.Origin.source($0.source.id) }
        let provenance = selectedSourceProvenance
        Task {
            let refusal = await downloadStore.enqueueDownload(
                url: link.url,
                title: "Download · \(app.name) · \(chosenVersion.versionString)",
                expectedChecksum: link.checksum,
                expectedSize: link.size,
                releaseChannel: chosenVersion.channel ?? "stable",
                libraryOrigin: libraryOrigin,
                librarySourceProvenance: provenance,
                expectedBundleIdentifier: isSelectedVersionUpdate
                    ? app.bundleIdentifier : nil,
                expectedVersion: isSelectedVersionUpdate
                    ? chosenVersion.versionString : nil)
            if let refusal {
                sourceStore.noteDownloadRefusal(title: app.name, refusal: refusal)
            }
            isDownloadingForLibrary = false
            dismiss()
        }
    }

    private func startInstall() {
        guard let link = installableLink,
            hasSigningInputs
        else { return }
        isInstalling = true
        let custom = packageOptionsStore
        let request = InstallRequest(
            source: .remote(link.url),
            channel: deliveryChannel,
            entitlementOverrides: custom.installEntitlementOverrides,
            workspaceDirectory: AppEnvironment.workspaceDirectory,
            deviceUDID: InstallTargetResolver.storedDeviceUDID(),
            edits: custom.installEdits,
            injections: custom.injections(forBundleIdentifier: app.bundleIdentifier),
            injectionOptions: custom.injectionOptions,
            appGroups: custom.installAppGroups,
            expectedChecksum: link.checksum,
            expectedSize: link.size,
            expectedBundleIdentifier: app.bundleIdentifier,
            expectedVersion: chosenVersion.versionString)
        Task {
            await downloadStore.startInstall(
                request,
                title: app.name,
                sourceProvenance: selectedSourceProvenance)
            isInstalling = false
            dismiss()
        }
    }
}
