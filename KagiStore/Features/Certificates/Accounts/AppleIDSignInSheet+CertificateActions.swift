// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import Signing
import Storage
import SwiftUI
import UIKit

extension AppleIDSignInSheet {
    @MainActor
    func startUDIDEnrollment() async {
        guard !isStartingUDIDEnrollment else { return }
        if udidEnrollmentServer != nil { await stopUDIDEnrollment() }
        isStartingUDIDEnrollment = true
        enrollmentMessage = nil
        let vault = container.vault
        let holder = UDIDEnrollmentBackgroundTask()
        let server = LocalUDIDProfileServer(applicationScheme: container.configuration.urlScheme) { udid in
            try await vault.save(Data(udid.utf8), for: CertificateVaultKeys.deviceUDID)
            UserDefaults.standard.set(udid, forKey: "deviceUDID")
        }
        udidEnrollmentServer = server
        udidEnrollmentBackgroundTask = holder
        let backgroundID = UIApplication.shared.beginBackgroundTask(withName: "KagiStore UDID enrollment") {
            Task {
                await server.stop()
                let identifier = holder.take()
                guard identifier != .invalid else { return }
                await MainActor.run { UIApplication.shared.endBackgroundTask(identifier) }
            }
        }
        guard backgroundID != .invalid else {
            await server.stop()
            udidEnrollmentServer = nil
            udidEnrollmentBackgroundTask = nil
            isStartingUDIDEnrollment = false
            enrollmentMessage = "iOS could not reserve background time for UDID enrollment. "
                + "Keep KagiStore open and retry."
            return
        }
        holder.set(backgroundID)
        defer { isStartingUDIDEnrollment = false }

        do {
            let profileURL = try await server.start()
            let opened = await UIApplication.shared.open(profileURL, options: [:])
            guard opened else {
                await stopUDIDEnrollment()
                throw KagiError.unavailable("iOS could not open the temporary localhost enrollment profile.")
            }
            enrollmentMessage = "Tap Allow, then open Settings → Profile Downloaded → Install. "
                + "KagiStore will reopen automatically."
        } catch {
            await stopUDIDEnrollment()
            enrollmentMessage = error.localizedDescription
        }
    }

    @MainActor
    func stopUDIDEnrollment() async {
        let server = udidEnrollmentServer
        udidEnrollmentServer = nil
        if let server { await server.stop() }
        let identifier = udidEnrollmentBackgroundTask?.take() ?? .invalid
        udidEnrollmentBackgroundTask = nil
        if identifier != .invalid { UIApplication.shared.endBackgroundTask(identifier) }
    }

    @MainActor
    func preparePKCS12Export() async {
        do {
            try await DeviceOwnerAuthentication.require(
                reason: "Authenticate to export the private signing certificate (.p12)."
            )
        } catch DeviceOwnerAuthentication.Failure.cancelled {
            return
        } catch {
            errorMessage = error.localizedDescription
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            return
        }
        guard let account = appleIDAccounts.first(where: { $0.teamIdentifier == signedInTeamIdentifier }),
              let data = try? await container.vault.data(for: CertificateVaultKeys.appleIDCredentials(account.id)),
              let credentials = try? JSONDecoder().decode(AppleIDDeveloperCredentials.self, from: data) else {
            errorMessage = "The signing certificate could not be loaded from Keychain."
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            return
        }
        exportedP12Document = ExportedPKCS12Document(data: credentials.p12Data)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }
}
