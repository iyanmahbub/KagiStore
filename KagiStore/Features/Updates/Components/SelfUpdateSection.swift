// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import SwiftUI

/// Release-channel picker and verified self-update controls for KagiStore itself.
@MainActor
struct SelfUpdateSection: View {
    @AppStorage("kagistore.update.channel")
    private var channelRawValue = SelfUpdateManager.UpdateChannel.stable.rawValue
    @Environment(\.openURL) private var openURL
    @State private var releases: [SelfUpdateManager.ReleaseFeed] = []
    @State private var isLoading = false
    @State private var isVerifying = false
    @State private var verifiedReleaseKey: String?
    @State private var statusMessage: String?
    @State private var errorMessage: String?
    @State private var isShowingFullNotes = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var channel: SelfUpdateManager.UpdateChannel {
        SelfUpdateManager.UpdateChannel(rawValue: channelRawValue) ?? .stable
    }

    private var manager: SelfUpdateManager {
        let info = Bundle.main.infoDictionary ?? [:]
        return SelfUpdateManager(
            installedVersion: info["CFBundleShortVersionString"] as? String ?? "0",
            installedBuildNumber: info["CFBundleVersion"] as? String ?? "0",
            installedBundleIdentifier: Bundle.main.bundleIdentifier
        )
    }

    private var selectedRelease: SelfUpdateManager.ReleaseFeed? {
        SelfUpdateManager.latestRelease(in: releases, channel: channel)
    }

    var body: some View {
        Section {
            Picker("Update channel", selection: $channelRawValue) {
                ForEach(SelfUpdateManager.UpdateChannel.allCases) { option in
                    Text(option.title).tag(option.rawValue)
                }
            }
            .pickerStyle(.menu)
            .onChange(of: channelRawValue) { _, _ in
                verifiedReleaseKey = nil
                statusMessage = nil
                errorMessage = nil
            }

            if isLoading {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Checking the \(channel.title) channel…")
                        .foregroundStyle(.secondary)
                }
            } else if let release = selectedRelease {
                releaseDetails(release)
            } else {
                Label("No release is published for this channel.", systemImage: "tray")
                    .foregroundStyle(.secondary)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            } else if let statusMessage {
                Label(statusMessage, systemImage: "checkmark.shield.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
            }

            Button {
                Task { await loadReleases() }
            } label: {
                Label(isLoading ? "Checking…" : "Check for Updates", systemImage: "arrow.clockwise")
            }
            .disabled(isLoading)
        } header: {
            Text("KagiStore Updates")
        } footer: {
            Text(
                "Release channels use separate app identities. Review the notes and verify "
                    + "the package checksum before installing."
            )
        }
        .task(id: channelRawValue) {
            await loadReleases()
        }
    }

    private func releaseDetails(_ release: SelfUpdateManager.ReleaseFeed) -> some View {
        let updateStatus = try? manager.status(for: release)
        return VStack(alignment: .leading, spacing: 12) {
            releaseMetadata(release)
            checksumDetails(release)
            releaseNotesDetails(release)
            if let notesURL = updateStatus?.releaseNotesURL {
                Link("Open full release notes", destination: notesURL)
                    .font(.caption)
            }
            updateAction(release, status: updateStatus)
        }
        .padding(.vertical, 4)
    }

    private func releaseMetadata(_ release: SelfUpdateManager.ReleaseFeed) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(release.displayName ?? "KagiStore")
                    .font(.headline)
                Spacer(minLength: 8)
                Text(release.version)
                    .font(.subheadline.monospacedDigit().weight(.semibold))
            }
            HStack(spacing: 6) {
                Text(release.channel?.uppercased() ?? channel.title.uppercased())
                if let buildNumber = release.buildNumber {
                    Text("Build \(buildNumber)")
                }
                if let updatedAt = release.updatedAt {
                    Text(updatedAt)
                }
                if let size = release.size, size > 0 {
                    Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private func checksumDetails(_ release: SelfUpdateManager.ReleaseFeed) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(
                "SHA-256",
                systemImage: verifiedReleaseKey == releaseKey(release) ? "checkmark.shield.fill" : "number"
            )
            .font(.caption.weight(.semibold))
            Text(release.sha256?.lowercased() ?? "No published checksum; installation is blocked.")
                .font(.caption2.monospaced())
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func releaseNotesDetails(_ release: SelfUpdateManager.ReleaseFeed) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Release notes")
                .font(.caption.weight(.semibold))
            Text(release.releaseNotes?.trimmingCharacters(in: .whitespacesAndNewlines)
                 ?? "Release notes are unavailable for this build.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(isShowingFullNotes ? nil : 12)
                .textSelection(.enabled)
            Button(isShowingFullNotes ? "Show less" : "Show full notes") {
                withAnimation(reduceMotion ? nil : .snappy) {
                    isShowingFullNotes.toggle()
                }
            }
            .font(.caption)
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private func updateAction(
        _ release: SelfUpdateManager.ReleaseFeed,
        status: SelfUpdateManager.UpdateStatus?
    ) -> some View {
        if let status, status.isUpdateAvailable {
            Button {
                verifyOrInstall(release, status: status)
            } label: {
                if isVerifying {
                    ProgressView("Verifying package…")
                } else if verifiedReleaseKey == releaseKey(release) {
                    Label("Install Verified Update", systemImage: "arrow.down.app.fill")
                } else {
                    Label("Download and Verify", systemImage: "checkmark.shield")
                }
            }
            .disabled(isVerifying || (verifiedReleaseKey == releaseKey(release) && status.manifestURL == nil))
        } else if status != nil {
            Label("This channel is up to date.", systemImage: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.green)
        } else {
            Label(
                "A valid HTTPS download and SHA-256 checksum are required.",
                systemImage: "exclamationmark.shield.fill"
            )
            .font(.caption)
            .foregroundStyle(.orange)
        }
    }

    private func loadReleases() async {
        guard let url = SelfUpdateManager.defaultFeedURL else {
            errorMessage = "The release feed URL is not configured for this build."
            releases = []
            return
        }
        isLoading = true
        verifiedReleaseKey = nil
        errorMessage = nil
        statusMessage = nil
        defer { isLoading = false }
        do {
            releases = try await manager.fetchReleases(url: url)
        } catch {
            releases = []
            errorMessage = error.localizedDescription
        }
    }

    private func verifyOrInstall(
        _ release: SelfUpdateManager.ReleaseFeed,
        status: SelfUpdateManager.UpdateStatus
    ) {
        Task {
            let key = releaseKey(release)
            if verifiedReleaseKey == key {
                guard let manifest = status.manifestURL,
                      let installationURL = SelfUpdateManager.otaInstallURL(manifestURL: manifest) else {
                    errorMessage = "The release has no usable HTTPS installation manifest."
                    return
                }
                openURL(installationURL)
                statusMessage = "SHA-256 verified. The installation handoff was opened."
                return
            }
            isVerifying = true
            errorMessage = nil
            statusMessage = nil
            defer { isVerifying = false }
            do {
                let digest = try await manager.verifyDownload(for: release)
                verifiedReleaseKey = key
                statusMessage = "Package verified: \(digest)"
            } catch {
                verifiedReleaseKey = nil
                errorMessage = error.localizedDescription
            }
        }
    }

    private func releaseKey(_ release: SelfUpdateManager.ReleaseFeed) -> String {
        "\(release.tag ?? release.version):\(release.sha256 ?? "")"
    }
}
