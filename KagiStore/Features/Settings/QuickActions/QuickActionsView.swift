//
//  QuickActionsView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import SwiftUI
import KagiStoreKit

/// State is computed from stores without mutating them. A failed queue item
/// and its retained signing-history record are the same operation when IDs match.
struct QuickActionsSummary: Equatable {
    enum Activity: Equatable {
        case idle
        case active(Int)
        case failed(Int)
    }

    let activeImports: Int
    let activeOperations: Int
    let failedOperations: Int
    let hasUsableIdentity: Bool

    var activity: Activity {
        if failedOperations > 0 { return .failed(failedOperations) }
        if activeOperations > 0 { return .active(activeOperations) }
        return .idle
    }

    static func activeCount(_ states: [DownloadState]) -> Int {
        states.filter { state in
            switch state {
            case .queued, .running, .paused, .verifying: return true
            case .finished, .failed, .cancelled: return false
            }
        }.count
    }

    static func failureCount(queueIDs: [UUID], signingHistoryIDs: [UUID]) -> Int {
        Set(queueIDs + signingHistoryIDs).count
    }
}

/// One-tap routes out of Settings into the tasks people come here for most.
/// These are navigation only: failures are shown, never automatically retried.
struct QuickActionsView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var signingStore: SigningStore
    @EnvironmentObject private var downloadStore: DownloadStore

    private var summary: QuickActionsSummary {
        let queueFailures = downloadStore.items.filter { item in
            if case .failed = item.state { return true }
            return item.libraryImportError != nil
        }.map(\.id)
        let historyFailures = downloadStore.signingHistory.filter {
            $0.outcome == .failed || $0.deliveryStatus == .failed
        }.map(\.id)
        let activeOperations = QuickActionsSummary.activeCount(downloadStore.items.map(\.state))
        return QuickActionsSummary(
            activeImports: environment.activeImports.count,
            activeOperations: activeOperations,
            failedOperations: QuickActionsSummary.failureCount(
                queueIDs: queueFailures, signingHistoryIDs: historyFailures),
            hasUsableIdentity: signingStore.hasUsableIdentity)
    }

    var body: some View {
        let state = summary
        NavigationLink {
            ImportView().kagiEnvironment()
        } label: {
            quickRow(
                title: "Import a package", symbol: "square.and.arrow.down",
                subtitle: state.activeImports > 0
                    ? String(format: NSLocalizedString("Importing %lld file(s)…", comment: ""), state.activeImports)
                    : NSLocalizedString("Choose an IPA or TIPA from Files", comment: ""))
        }
        .accessibilityIdentifier("quick.import")
        NavigationLink {
            SigningModeView().kagiEnvironment()
        } label: {
            quickRow(
                title: "Signing Mode", symbol: "signature",
                subtitle: state.hasUsableIdentity
                    ? NSLocalizedString("Package-specific profile checked before signing", comment: "")
                    : NSLocalizedString("No usable signing identity", comment: ""),
                warning: !state.hasUsableIdentity)
        }
        .accessibilityIdentifier("quick.signing")
        NavigationLink {
            OnDeviceView().kagiEnvironment()
        } label: {
            quickRow(
                title: "On-device install", symbol: "iphone",
                subtitle: NSLocalizedString("OTA handoff and signed export; direct install unavailable", comment: ""))
        }
        .accessibilityIdentifier("quick.on-device")
        NavigationLink {
            DownloadsView(showsDoneButton: false).kagiEnvironment()
        } label: {
            quickRow(
                title: "Downloads & activity", symbol: activitySymbol(state.activity),
                subtitle: activitySubtitle(state.activity),
                warning: state.failedOperations > 0)
        }
        .accessibilityIdentifier("quick.activity")
    }

    private func quickRow(
        title: LocalizedStringKey, symbol: String, subtitle: String, warning: Bool = false
    ) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(warning ? Theme.warning : .secondary)
            }
        } icon: {
            Image(systemName: symbol)
                .foregroundStyle(warning ? Theme.warning : Theme.accent)
        }
    }

    private func activitySymbol(_ activity: QuickActionsSummary.Activity) -> String {
        switch activity {
        case .failed: "exclamationmark.circle"
        case .active: "arrow.down.circle"
        case .idle: "clock.arrow.circlepath"
        }
    }

    private func activitySubtitle(_ activity: QuickActionsSummary.Activity) -> String {
        switch activity {
        case .failed(let count):
            String(format: NSLocalizedString("%lld failed operation(s) to review", comment: ""), count)
        case .active(let count):
            String(format: NSLocalizedString("%lld active operation(s)", comment: ""), count)
        case .idle:
            NSLocalizedString("No active jobs", comment: "")
        }
    }
}
