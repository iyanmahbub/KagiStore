// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreMachO
import Signing
import Storage
import SwiftData
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct LibraryAppRow: View {
    let app: StoredLibraryApp
    let availableUpdateVersion: String?
    let certificateRevoked: Bool
    let certificateOCSPStatus: RevocationStatus
    let hasAssignedJITScript: Bool
    let onJITTap: () -> Void
    let onSignTap: () -> Void
    let onSignAndInstallTap: () -> Void
    let onUpdateTap: () -> Void
    let onQueueUpdateTap: () -> Void
    let onRemovePendingUpdateTap: () -> Void
    let onCloneTap: () -> Void
    let onFastRenewTap: () -> Void
    let onExportTap: () -> Void
    let onDeactivateDataTap: () -> Void
    let onActivateDataTap: () -> Void

    private var updateActionTitle: String {
        if app.hasPendingUpdate { return "Update" }
        if availableUpdateVersion != nil { return "Get Update" }
        return "Sign & Install"
    }

    private var updateActionSymbol: String {
        if app.hasPendingUpdate { return "arrow.down.app.fill" }
        if availableUpdateVersion != nil { return "arrow.down.circle" }
        return "arrow.down.app"
    }

    private var updateActionIdentifier: String {
        app.hasPendingUpdate
            ? "library-app.update.\(app.bundleIdentifier)"
            : "library-app.sign-install.\(app.bundleIdentifier)"
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            RoundedRectangle(cornerRadius: 12)
                .fill(AppTheme.crystalGradient)
                .frame(width: 46, height: 46)
                .overlay {
                    Image(systemName: app.originKind == "signed" ? "checkmark.seal.fill" : "app.badge.fill")
                        .foregroundStyle(.white)
                }

            VStack(alignment: .leading, spacing: 8) {
                appHeading
                appBadges
                expiryStatus
                appActions
            }
        }
        .padding(.vertical, 9)
        .padding(.horizontal, 8)
        .crystalSurface(cornerRadius: 16, tint: AppTheme.accent)
    }

    private var appHeading: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(app.name)
                        .font(.headline)
                        .lineLimit(1)
                    if let updateVer = app.pendingUpdateVersion ?? availableUpdateVersion {
                        Text("Update \(updateVer)")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.blue.opacity(0.15), in: Capsule())
                            .foregroundStyle(.blue)
                    }
                }
                Text("\(app.version) · \(app.bundleIdentifier)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Menu {
                if app.hasPendingUpdate {
                    Button("Remove queued update…", systemImage: "xmark.circle", role: .destructive) {
                        onRemovePendingUpdateTap()
                    }
                }
                Button("Create batch clones…", systemImage: "plus.square.on.square") {
                    onCloneTap()
                }
                .disabled(app.resolvedArchiveURL == nil)
                if app.originKind == "signed", app.resolvedArchiveURL != nil {
                    Button("Export IPA to Files…", systemImage: "square.and.arrow.down") {
                        onExportTap()
                    }
                }
                if app.deactivatedDataArchiveURL == nil {
                    Button("Deactivate (archive data)…", systemImage: "archivebox") {
                        onDeactivateDataTap()
                    }
                } else {
                    Button("Activate (restore data)…", systemImage: "arrow.counterclockwise") {
                        onActivateDataTap()
                    }
                }
                if app.originKind == "signed" && app.signedViaAppleID {
                    Button("Renew profile on device", systemImage: "arrow.clockwise") {
                        onFastRenewTap()
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 17, weight: .semibold))
                    .frame(width: 30, height: 30)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("More app actions")
        }
    }

    private var appBadges: some View {
        HStack(spacing: 6) {
            Text(app.originKind.capitalized)
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Color.secondary.opacity(0.14), in: Capsule())
            if let identityName = app.signingIdentityName,
               !identityName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Label(identityName, systemImage: "key.fill")
                    .font(.caption2.weight(.semibold))
                    .lineLimit(1)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(.blue.opacity(0.12), in: Capsule())
                    .foregroundStyle(.blue)
            }
            if let cloneSuffix = app.cloneSuffix {
                Text("Clone · \(cloneSuffix)")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(.purple.opacity(0.14), in: Capsule())
                    .foregroundStyle(.purple)
            }
            if app.isFairPlayEncrypted {
                Text("FairPlay Encrypted")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(.red.opacity(0.15), in: Capsule())
                    .foregroundStyle(.red)
            }
            if certificateRevoked {
                Text("Revoked")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(.red.opacity(0.15), in: Capsule())
                    .foregroundStyle(.red)
            }
        }
        .lineLimit(1)
    }

    private var expiryStatus: some View {
        HStack(spacing: 7) {
            if let expirationDate = app.expirationDate {
                ExpiryCountdownRing(expirationDate: expirationDate, size: 26)
                    .accessibilityLabel("Signing certificate expiry progress")
                ExpiryStatusPill(expirationDate: expirationDate)
                    .fixedSize()
            }
            OCSPBadgePill(status: certificateOCSPStatus)
            Spacer(minLength: 0)
        }
    }

    private var appActions: some View {
        HStack(spacing: 8) {
            Spacer(minLength: 0)
            if hasAssignedJITScript {
                Button(action: onJITTap) {
                    Label("JIT", systemImage: "bolt.fill")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(.purple)
                .accessibilityLabel("Launch \(app.name) with assigned JIT script")
            }
            Button(app.originKind == "signed" ? "Re-Sign" : "Sign") {
                onSignTap()
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityIdentifier("library-app.sign.\(app.bundleIdentifier)")

            Button(
                updateActionTitle,
                systemImage: updateActionSymbol
            ) {
                if app.hasPendingUpdate {
                    onUpdateTap()
                } else if availableUpdateVersion != nil {
                    onQueueUpdateTap()
                } else {
                    onSignAndInstallTap()
                }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityIdentifier(updateActionIdentifier)
        }
    }
}
