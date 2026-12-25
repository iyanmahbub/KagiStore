//
//  AutomaticSigningCoordinator.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import KagiStoreKit

/// App-specific opt-in policy that submits eligible local packages to the
/// one existing install/signing queue in export mode.
@MainActor
final class AutomaticSigningCoordinator {
    private let downloadStore: DownloadStore
    private let packageOptionsStore: PackageOptionsStore
    private let isEnabled: @MainActor () -> Bool
    private let workspaceDirectory: URL
    private let deviceUDID: @MainActor () -> String?

    init(
        downloadStore: DownloadStore,
        packageOptionsStore: PackageOptionsStore,
        workspaceDirectory: URL,
        isEnabled: @escaping @MainActor () -> Bool,
        deviceUDID: @escaping @MainActor () -> String?
    ) {
        self.downloadStore = downloadStore
        self.packageOptionsStore = packageOptionsStore
        self.workspaceDirectory = workspaceDirectory.standardizedFileURL
            .resolvingSymlinksInPath()
        self.isEnabled = isEnabled
        self.deviceUDID = deviceUDID
    }

    func enqueueIfEnabled(_ url: URL, title: String) {
        guard isEnabled(), url.isFileURL,
            ["ipa", "tipa"].contains(url.pathExtension.lowercased()),
            let values = try? url.resourceValues(forKeys: [
                .isRegularFileKey, .isSymbolicLinkKey,
            ]),
            values.isRegularFile == true, values.isSymbolicLink != true
        else { return }
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
        guard resolved.path.hasPrefix(workspaceDirectory.path + "/") else { return }

        let options = packageOptionsStore
        let request = InstallRequest(
            source: .local(resolved),
            channel: .export,
            entitlementOverrides: options.installEntitlementOverrides,
            workspaceDirectory: workspaceDirectory,
            deviceUDID: deviceUDID(),
            edits: options.installEdits,
            injections: options.injections,
            injectionOptions: options.injectionOptions,
            appGroups: options.installAppGroups)
        let idempotencyKey = "auto-sign:\(resolved.path)"
        Task {
            await downloadStore.startInstall(
                request,
                title: "Auto-sign · \(title)",
                idempotencyKey: idempotencyKey)
        }
    }
}
