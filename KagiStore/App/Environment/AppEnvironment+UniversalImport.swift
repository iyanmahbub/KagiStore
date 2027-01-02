//
//  AppEnvironment+UniversalImport.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import KagiStoreKit

extension AppEnvironment {
    /// Sends one picked file to the subsystem that owns its type, and answers
    /// with something the user has to read when there is nothing to queue.
    ///
    /// Two screens accept the same set of files — the Library's corner button
    /// and the shell's floating quick-action menu — and they must route them the
    /// same way. Keeping the decision here means a `.p12` is never handed to the
    /// package extractor because one call site forgot the branch.
    @discardableResult
    func routeUniversalImport(_ url: URL) -> String? {
        switch UniversalImportRouter.route(for: url) {
        case .package:
            Task { await importSelection(from: url) }
            return nil
        case .certificate, .provisioningProfile:
            Task { await stageUniversalCredential(url) }
            return nil
        case .pairingRecord:
            // The pairing reader lives in Tools; the route takes the user there
            // with the right row open.
            profileRequest = ProfileSheetRequest(target: .tools, tool: .pairing)
            return nil
        case .tweak:
            return
                "Tweak payloads (.deb, .dylib) are attached while signing, in a package's Customize & Tweaks step. This file was not imported."
        case .unsupported:
            if url.pathExtension.lowercased() == "cer" {
                return
                    "A .cer file is an Apple-issued public certificate, not a password-protected .p12. Import it from Certificates › Import issued certificate after creating its matching certificate request."
            }
            let suffix = url.pathExtension.isEmpty ? "that" : url.pathExtension
            return
                "KagiStore cannot open .\(suffix) files. Import an IPA, TIPA, .p12, .bscert, provisioning profile, pairing record, or tweak payload."
        }
    }

    /// Stores a certificate or provisioning profile through the same path the
    /// share extension uses, so both arrive at the same review screen.
    func stageUniversalCredential(_ url: URL) async {
        do {
            let data = try UniversalImportRouter.readBoundedData(of: url)
            let message: String
            if UniversalImportRouter.route(for: url) == .certificate {
                message = try await saveIncomingCertificate(data)
            } else {
                message = try await saveIncomingProvision(data)
            }
            importStatus = message
        } catch {
            log.capture(error, category: "imports", context: "Universal credential import")
            importStatus =
                (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}
