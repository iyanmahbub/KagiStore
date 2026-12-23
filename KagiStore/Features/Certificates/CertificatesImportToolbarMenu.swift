//
//  CertificatesImportToolbarMenu.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI

/// The Certificates "Add" menu: identity import, ZIP bundle import, and
/// Apple ID sign-in.
struct CertificatesImportToolbarMenu: View {
    let onImportCertificate: () -> Void
    let onImportArchive: () -> Void
    let onAppleID: () -> Void

    var body: some View {
        Menu {
            Button(
                "Import Certificate (.p12 / .mobileprovision)",
                systemImage: "signature",
                action: onImportCertificate)
            Button(
                "Import Certificate (.zip)",
                systemImage: "archivebox",
                action: onImportArchive)
            Button(
                "Sign in with Apple ID",
                systemImage: "person.badge.key",
                action: onAppleID)
        } label: {
            Label("Add", systemImage: "plus")
        }
        .accessibilityLabel("Add or import identity")
    }
}
