//
//  AppManagementStateResolver.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Query-free canonical identity used to compare publisher feeds without
/// exposing per-user access tokens from feed URLs.
enum AppManagementFeedIdentity {
    static func canonical(_ url: URL) -> String {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url.host?.lowercased() ?? ""
        }
        components.user = nil
        components.password = nil
        components.query = nil
        components.fragment = nil
        components.scheme = components.scheme?.lowercased()
        components.host = components.host?.lowercased()
        return components.url?.absoluteString ?? (url.host?.lowercased() ?? "")
    }
}

/// Normalized states shared by Store, Search, App Details, Library, and Activity.
enum AppManagementState: String, CaseIterable, Hashable, Sendable {
    case notAcquired
    case availableForDownload
    case downloading
    case downloadQueued
    case downloadFailed
    case downloadCancelled
    case downloaded
    case inLibrary
    case signingRequired
    case signingInProgress
    case signingFailed
    case signed
    case exported
    case otaHandoffCompleted
    case installationPendingConfirmation
    case deviceConfirmedInstalled
    case updateAvailable
    case packageOutdated
    case packageUnavailable
    case sourceUnavailable

    var label: String {
        switch self {
        case .notAcquired: "Not acquired"
        case .availableForDownload: "Available for download"
        case .downloading: "Downloading"
        case .downloadQueued: "Download queued"
        case .downloadFailed: "Download failed"
        case .downloadCancelled: "Download cancelled"
        case .downloaded: "Downloaded · not in Library"
        case .inLibrary: "In Library"
        case .signingRequired: "Signing required"
        case .signingInProgress: "Signing in progress"
        case .signingFailed: "Signing failed"
        case .signed: "Signed"
        case .exported: "Exported · not installed"
        case .otaHandoffCompleted: "OTA handoff completed · installation unconfirmed"
        case .installationPendingConfirmation: "Installation pending confirmation"
        case .deviceConfirmedInstalled: "Device-confirmed installed"
        case .updateAvailable: "Update available"
        case .packageOutdated: "Library package is outdated"
        case .packageUnavailable: "Package unavailable"
        case .sourceUnavailable: "Source unavailable"
        }
    }
}

enum AppManagementOperation: Hashable, Sendable {
    case queued
    case downloading
    case failed
    case cancelled
    case downloaded
}

enum AppManagementSigning: Hashable, Sendable {
    case required
    case inProgress
    case failed
    case signed
}

enum AppManagementDelivery: Hashable, Sendable {
    case exported
    case otaHandoffCompleted
    case installationPendingConfirmation
    case deviceConfirmedInstalled
}

/// Source-independent facts gathered from the existing stores and feed model.
/// In particular, a delivery result alone never sets `deviceConfirmedInstalled`.
struct AppManagementFacts: Hashable, Sendable {
    var isPublished = false
    var sourceAvailable = false
    var exactDevicePackageAvailable = false
    var isInLibrary = false
    var localPackageAvailable = false
    var operation: AppManagementOperation?
    var signing: AppManagementSigning?
    var delivery: AppManagementDelivery?
    var hasUpdate = false
    var libraryPackageOutdated = false
    var deviceConfirmedInstalled = false
    var hasSigningInputs = false
    var hasActivity = false
    var canOpen = false
    var canAddToLibrary = false
    var canRemoveFromLibrary = false
    var canRetry = false
    var canCancel = false
    var requiresReplaceConfirmation = false
    var bundleIdentifier: String
    var sourceURL: URL?
    var activityID: String?

    init(
        bundleIdentifier: String,
        isPublished: Bool = false,
        sourceAvailable: Bool = false,
        exactDevicePackageAvailable: Bool = false,
        isInLibrary: Bool = false,
        localPackageAvailable: Bool = false,
        operation: AppManagementOperation? = nil,
        signing: AppManagementSigning? = nil,
        delivery: AppManagementDelivery? = nil,
        hasUpdate: Bool = false,
        libraryPackageOutdated: Bool = false,
        deviceConfirmedInstalled: Bool = false,
        hasSigningInputs: Bool = false,
        hasActivity: Bool = false,
        canOpen: Bool = false,
        canAddToLibrary: Bool = false,
        canRemoveFromLibrary: Bool = false,
        canRetry: Bool = false,
        canCancel: Bool = false,
        requiresReplaceConfirmation: Bool = false,
        sourceURL: URL? = nil,
        activityID: String? = nil
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.isPublished = isPublished
        self.sourceAvailable = sourceAvailable
        self.exactDevicePackageAvailable = exactDevicePackageAvailable
        self.isInLibrary = isInLibrary
        self.localPackageAvailable = localPackageAvailable
        self.operation = operation
        self.signing = signing
        self.delivery = delivery
        self.hasUpdate = hasUpdate
        self.libraryPackageOutdated = libraryPackageOutdated
        self.deviceConfirmedInstalled = deviceConfirmedInstalled
        self.hasSigningInputs = hasSigningInputs
        self.hasActivity = hasActivity
        self.canOpen = canOpen
        self.canAddToLibrary = canAddToLibrary
        self.canRemoveFromLibrary = canRemoveFromLibrary
        self.canRetry = canRetry
        self.canCancel = canCancel
        self.requiresReplaceConfirmation = requiresReplaceConfirmation
        self.sourceURL = sourceURL
        self.activityID = activityID
    }
}

struct AppManagementSnapshot: Hashable, Sendable {
    let states: Set<AppManagementState>

    func contains(_ state: AppManagementState) -> Bool { states.contains(state) }

    /// The most actionable truthful state for compact status labels.
    var primaryState: AppManagementState? {
        let priority: [AppManagementState] = [
            .deviceConfirmedInstalled, .installationPendingConfirmation,
            .otaHandoffCompleted, .exported, .signingInProgress, .signingFailed,
            .signed, .downloadFailed, .downloadCancelled, .downloading,
            .downloadQueued, .updateAvailable, .packageOutdated, .inLibrary,
            .downloaded, .availableForDownload, .packageUnavailable,
            .sourceUnavailable, .signingRequired, .notAcquired,
        ]
        return priority.first(where: states.contains)
    }
}

enum AppManagementStateResolver {
    static func resolve(_ facts: AppManagementFacts) -> AppManagementSnapshot {
        var states = Set<AppManagementState>()
        if !facts.isInLibrary && facts.operation == nil {
            states.insert(.notAcquired)
        }
        if !facts.isPublished {
            states.insert(.notAcquired)
        } else if !facts.sourceAvailable {
            states.insert(.sourceUnavailable)
        } else if !facts.exactDevicePackageAvailable {
            states.insert(.packageUnavailable)
        } else if !facts.isInLibrary && facts.operation == nil {
            states.insert(.availableForDownload)
        }

        switch facts.operation {
        case .queued: states.insert(.downloadQueued)
        case .downloading: states.insert(.downloading)
        case .failed: states.insert(.downloadFailed)
        case .cancelled: states.insert(.downloadCancelled)
        case .downloaded:
            if !facts.isInLibrary { states.insert(.downloaded) }
        case .none: break
        }
        if facts.isInLibrary { states.insert(.inLibrary) }
        if let signing = facts.signing {
            switch signing {
            case .required: states.insert(.signingRequired)
            case .inProgress: states.insert(.signingInProgress)
            case .failed: states.insert(.signingFailed)
            case .signed: states.insert(.signed)
            }
        }
        if let delivery = facts.delivery {
            switch delivery {
            case .exported: states.insert(.exported)
            case .otaHandoffCompleted: states.insert(.otaHandoffCompleted)
            case .installationPendingConfirmation: states.insert(.installationPendingConfirmation)
            case .deviceConfirmedInstalled: states.insert(.deviceConfirmedInstalled)
            }
        }
        if facts.deviceConfirmedInstalled { states.insert(.deviceConfirmedInstalled) }
        if facts.hasUpdate { states.insert(.updateAvailable) }
        if facts.libraryPackageOutdated { states.insert(.packageOutdated) }
        return AppManagementSnapshot(states: states)
    }
}

enum AppManagementAction: String, CaseIterable, Hashable, Sendable {
    case get
    case download
    case update
    case redownload
    case open
    case viewDetails
    case viewLibrary
    case sign
    case export
    case inspectPackage
    case addToLibrary
    case removeFromLibrary
    case retry
    case cancel
    case viewSource
    case viewActivity
    case replacePackage

    var label: String {
        switch self {
        case .get: "Get"
        case .download: "Download"
        case .update: "Update"
        case .redownload: "Re-download"
        case .open: "Open"
        case .viewDetails: "View Details"
        case .viewLibrary: "View in Library"
        case .sign: "Sign"
        case .export: "Export"
        case .inspectPackage: "Inspect Package"
        case .addToLibrary: "Add to Library"
        case .removeFromLibrary: "Remove from Library"
        case .retry: "Retry"
        case .cancel: "Cancel"
        case .viewSource: "View Source"
        case .viewActivity: "View Activity"
        case .replacePackage: "Replace Package"
        }
    }
}

struct AppManagementActionDescriptor: Hashable, Sendable, Identifiable {
    let action: AppManagementAction
    let requiresConfirmation: Bool
    var id: AppManagementAction { action }
}

enum AppManagementActionResolver {
    static func resolve(_ facts: AppManagementFacts) -> [AppManagementActionDescriptor] {
        var actions: [AppManagementAction] = []
        if facts.isPublished { actions.append(.viewDetails) }
        if facts.isInLibrary { actions.append(.viewLibrary) }
        let transferIsActive = facts.operation == .queued || facts.operation == .downloading
        if facts.sourceAvailable, facts.exactDevicePackageAvailable, !transferIsActive {
            if !facts.isInLibrary && facts.operation == nil { actions.append(.get) }
            actions.append(.download)
            if facts.hasUpdate { actions.append(.update) }
            if facts.isInLibrary { actions.append(.redownload) }
        }
        if facts.canOpen && facts.deviceConfirmedInstalled { actions.append(.open) }
        if facts.hasSigningInputs
            && (facts.localPackageAvailable || facts.exactDevicePackageAvailable)
        {
            actions.append(contentsOf: [.sign, .export])
        }
        if facts.isInLibrary && facts.localPackageAvailable {
            actions.append(.inspectPackage)
        }
        if facts.canAddToLibrary { actions.append(.addToLibrary) }
        if facts.canRemoveFromLibrary && facts.isInLibrary { actions.append(.removeFromLibrary) }
        if facts.canRetry && facts.operation.map({ $0 == .failed || $0 == .cancelled }) == true {
            actions.append(.retry)
        }
        if facts.canCancel && facts.operation.map({ $0 == .queued || $0 == .downloading }) == true {
            actions.append(.cancel)
        }
        if facts.sourceURL != nil { actions.append(.viewSource) }
        if facts.hasActivity && facts.activityID != nil { actions.append(.viewActivity) }
        if facts.requiresReplaceConfirmation && facts.canAddToLibrary {
            actions.append(.replacePackage)
        }
        return actions.map {
            AppManagementActionDescriptor(
                action: $0,
                requiresConfirmation: $0 == .replacePackage || $0 == .removeFromLibrary)
        }
    }
}
