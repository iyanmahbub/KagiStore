// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import Signing
import Storage
import SwiftUI
import UIKit

extension AppleIDSignInSheet {
    func selectAnisetteServer(_ selection: String) {
        anisetteServerMode = selection
        switch selection {
        case "auto", "iloader": anisetteURLString = AnisetteServerCatalog.defaultURLString
        case "jkcoxson": anisetteURLString = AnisetteServerCatalog.jkcoxsonURLString
        case "sidestore": anisetteURLString = AnisetteServerCatalog.sideStoreURLString
        case "custom":
            showingAnisetteServerSheet = true
            return
        default: anisetteURLString = AnisetteServerCatalog.defaultURLString
        }
        serverHealth = nil
        serverHealthError = nil
    }

    @MainActor
    func checkServerHealth() async {
        guard !isCheckingServer else { return }
        isCheckingServer = true
        serverHealth = nil
        serverHealthError = nil
        defer { isCheckingServer = false }

        guard let serverURL = anisetteServerURLFromInput() else {
            serverHealthError = "Enter an HTTPS Anisette URL or a private-LAN HTTP URL with a valid host and no query or fragment."
            return
        }
        let existingRecord = await AnisetteRecordVault.load(
            serverURL: serverURL,
            vault: container.vault
        )
        do {
            let result = try await container.appleIDSigner.checkAnisetteServer(
                serverURL: serverURL,
                existingRecord: existingRecord,
                requestTimeout: container.anisetteRequestTimeout
            )
            try await AnisetteRecordVault.save(
                result.updatedRecord,
                serverURL: serverURL,
                vault: container.vault
            )
            serverHealth = result.health
        } catch {
            serverHealthError = error.localizedDescription
        }
    }

    func applyPastedUDID(_ values: [String]) {
        guard let value = values.first,
              let normalizedUDID = UDIDMatcher.normalizeUDID(value),
              UDIDMatcher.isSupportedUDID(normalizedUDID) else {
            errorMessage = "Paste a modern 24-character or legacy 40-character UDID "
                + "copied from Finder or Apple Configurator."
            return
        }
        deviceUDID = normalizedUDID
        errorMessage = nil
    }

    func anisetteServerTitle(at index: Int) -> String {
        switch index {
        case 0: "Auto · iloader"
        case 1: "jkcoxson · Mac"
        case 2: "SideStore · Mac"
        default: "Server \(index + 1)"
        }
    }

    func anisetteServerTitle(for server: String) -> String {
        guard let index = AnisetteServerCatalog.serverURLStrings.firstIndex(of: server) else {
            return "Custom server"
        }
        return anisetteServerTitle(at: index)
    }

    func anisetteServerURLFromInput() -> URL? {
        let value = anisetteURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = AnisetteServerCatalog.canonicalServerURL(value) else { return nil }
        anisetteURLString = url.absoluteString
        return url
    }
}
