//
//  LiveContainerHandoffSection.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import SwiftUI
import CryptoKit
import UniformTypeIdentifiers
import UIKit
import KagiStoreKit

/// Sends a verified, locally served IPA to an installed LiveContainer variant.
/// Opening the container is a handoff only; KagiStore cannot observe guest installation.
struct LiveContainerHandoffSection: View {
    @EnvironmentObject private var environment: AppEnvironment

    @State private var isChoosingPackage = false
    @State private var isWorking = false
    @State private var message: String?
    @State private var failed = false

    private let bridge = LiveContainerBridge()

    var body: some View {
        Section {
            Text(LiveContainerBridge.slotExplanation)
                .font(.footnote)
                .foregroundStyle(.secondary)

            Button {
                isChoosingPackage = true
            } label: {
                Label("Send an IPA to LiveContainer", systemImage: "shippingbox")
            }
            .disabled(isWorking)

            if isWorking {
                ProgressView("Preparing secure handoff…")
                    .controlSize(.small)
            }

            if let message {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(failed ? .red : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("LiveContainer")
        } footer: {
            Text(
                "KagiStore serves the selected IPA over its local HTTPS endpoint and opens the installed LiveContainer variant. The endpoint uses the KagiStore local CA; install and fully trust that CA first. A successful handoff does not prove that LiveContainer installed or launched the guest app."
            )
        }
        .fileImporter(
            isPresented: $isChoosingPackage,
            allowedContentTypes: [UTType(filenameExtension: "ipa") ?? .archive],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                Task { await handoff(url) }
            case .failure(let error):
                failed = true
                message = error.localizedDescription
            }
        }
    }

    @MainActor
    private func handoff(_ sourceURL: URL) async {
        guard !isWorking else { return }
        isWorking = true
        failed = false
        message = nil
        defer { isWorking = false }

        let hasSecurityScope = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if hasSecurityScope { sourceURL.stopAccessingSecurityScopedResource() }
        }

        do {
            guard sourceURL.pathExtension.lowercased() == "ipa" else {
                throw LiveContainerHandoffFailure.notAnIPA
            }

            let installedSchemes: [String] = LiveContainerBridge.Variant.allCases.compactMap { variant -> String? in
                guard let url = URL(string: "\(variant.scheme)://install"),
                    UIApplication.shared.canOpenURL(url)
                else { return nil }
                return variant.scheme
            }

            // Refuse before staging or starting a listener if no container can receive the link.
            guard LiveContainerBridge.preferredVariant(installedSchemes: installedSchemes) != nil else {
                throw LiveContainerBridge.Failure.noContainerInstalled
            }

            let trust = LocalInstallTrust.evaluate()
            guard trust.isTrusted else {
                throw LiveContainerHandoffFailure.localCertificateNotTrusted(trust.message)
            }

            let sourceValues = try sourceURL.resourceValues(forKeys: [
                .isRegularFileKey, .isSymbolicLinkKey,
            ])
            guard sourceValues.isRegularFile == true, sourceValues.isSymbolicLink != true else {
                throw LiveContainerHandoffFailure.unsafePackage
            }

            let sourceAttributes = try FileManager.default.attributesOfItem(atPath: sourceURL.path)
            guard let sourceSize = sourceAttributes[.size] as? NSNumber,
                sourceSize.uint64Value > 0, sourceSize.uint64Value <= 2_000_000_000
            else {
                throw LiveContainerHandoffFailure.unsafePackage
            }
            let packageData = try Data(contentsOf: sourceURL, options: [.mappedIfSafe])
            let sourceDigest = SHA256.hash(data: packageData)
            let packageInfo = try environment.inspector.inspect(packageData)

            let folder = AppEnvironment.workspaceDirectory
                .appendingPathComponent("LiveContainerHandoff", isDirectory: true)
            try FileManager.default.createDirectory(
                at: folder, withIntermediateDirectories: true)
            let safeStem = sourceURL.deletingPathExtension().lastPathComponent
                .replacingOccurrences(of: "/", with: "-")
            let stagedURL = folder.appendingPathComponent(
                "\(UUID().uuidString)-\(safeStem).ipa")
            try FileManager.default.copyItem(at: sourceURL, to: stagedURL)
            let stagedValues = try stagedURL.resourceValues(forKeys: [
                .isRegularFileKey, .isSymbolicLinkKey,
            ])
            guard stagedValues.isRegularFile == true, stagedValues.isSymbolicLink != true,
                Data(
                    SHA256.hash(
                        data: try Data(contentsOf: stagedURL, options: [.mappedIfSafe])))
                    == Data(sourceDigest)
            else {
                try? FileManager.default.removeItem(at: stagedURL)
                throw LiveContainerHandoffFailure.unsafePackage
            }

            let token = InstallServer.ServedPackage.newToken()
            guard let packageURL = InstallServer.packageURL(token: token) else {
                throw LiveContainerHandoffFailure.packageURLUnavailable
            }

            let identity = try LocalInstallCA.serverIdentity()
            try environment.installServer.start(identity: identity.identity)
            environment.installServer.serve(
                InstallServer.ServedPackage(
                    packageURL: stagedURL,
                    manifestData: Data(),
                    token: token))

            let request = try bridge.handoff(
                archiveURL: packageURL,
                installedSchemes: installedSchemes)
            guard let handoffURL = request.url else {
                throw LiveContainerHandoffFailure.packageURLUnavailable
            }

            guard await UIApplication.shared.open(handoffURL, options: [:]) else {
                throw LiveContainerHandoffFailure.containerDidNotOpen
            }

            message =
                "Opened \(request.variant.name) for \(packageInfo.displayName). Check its guest-app list; KagiStore cannot confirm installation."
        } catch {
            failed = true
            message = error.localizedDescription
        }
    }
}

private enum LiveContainerHandoffFailure: Error, LocalizedError {
    case notAnIPA
    case unsafePackage
    case localCertificateNotTrusted(String)
    case packageURLUnavailable
    case containerDidNotOpen

    var errorDescription: String? {
        switch self {
        case .notAnIPA:
            "Choose an IPA package. TIPA files are not sent through this route."
        case .unsafePackage:
            "The selected package is not a regular, non-symbolic file."
        case .localCertificateNotTrusted(let detail):
            detail
        case .packageURLUnavailable:
            "KagiStore could not prepare a secure package URL."
        case .containerDidNotOpen:
            "iOS did not open the LiveContainer handoff. The package remains available in KagiStore."
        }
    }
}
