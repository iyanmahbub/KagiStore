//
//  RemoteInstallCoordinator.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import KagiStoreKit

/// Turns an incoming `kagistore://install?url=…` link into a queued install.
///
/// The router hands over any credential-free HTTPS URL, and the shape of that URL
/// decides what happens next:
///
/// * an `.ipa` or `.tipa` is a package, signed and delivered as usual;
/// * a `.plist` is an OTA manifest, which names the package and declares its
///   identity — that declaration becomes the identity the pipeline checks the
///   downloaded package against;
/// * anything else is refused with the reason shown in the downloads list.
///
/// Nothing here trusts the document it received. The listed package URL must be
/// credential-free HTTPS and name a package, and a package that disagrees with the
/// manifest's declared identifier or version is refused before signing.
@MainActor
enum RemoteInstallCoordinator {
    static func start(link url: URL, environment: AppEnvironment) async {
        do {
            let target = try RemoteInstallLink.classify(url)
            let plan = try await RemoteInstallPlan.make(for: target)
            await queue(plan, environment: environment)
        } catch {
            environment.downloadStore.noteRejectedInstall(
                title: url.lastPathComponent,
                message: message(for: error))
        }
    }

    /// Builds the request from the plan and hands it to the existing pipeline.
    ///
    /// The optional pipeline fields are only set when the link declared them, so a
    /// plain package link keeps the pipeline's own inspection as the only source of
    /// identity. `downloadStore.startInstall` revalidates the delivery channel
    /// before queueing.
    private static func queue(
        _ plan: RemoteInstallPlan, environment: AppEnvironment
    ) async {
        let custom = environment.packageOptionsStore
        let request = InstallRequest(
            source: .remote(plan.packageURL),
            channel: environment.settingsStore.preferredChannel,
            entitlementOverrides: custom.installEntitlementOverrides,
            workspaceDirectory: AppEnvironment.workspaceDirectory,
            deviceUDID: InstallTargetResolver.deviceUDID(environment: environment),
            edits: custom.installEdits,
            injections: custom.injections,
            injectionOptions: custom.injectionOptions,
            appGroups: custom.installAppGroups,
            expectedBundleIdentifier: plan.expectedBundleIdentifier,
            expectedVersion: plan.expectedVersion,
            displayNameOverride: plan.displayName)
        await environment.downloadStore.startInstall(
            request, title: plan.displayName)
    }

    /// Explains a refusal using the error's own wording where it has any.
    static func message(for error: Error) -> String {
        if let remote = error as? RemoteInstallError { return remote.message }
        if let parse = error as? OTAManifest.Document.ParseError,
            let description = parse.errorDescription
        {
            return description
        }
        if let mismatch = error as? OTAManifest.Document.Mismatch,
            let description = mismatch.errorDescription
        {
            return description
        }
        return "The install link could not be used: \(error.localizedDescription)"
    }
}
