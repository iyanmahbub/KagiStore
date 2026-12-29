//
//  PackageImporter.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import UniformTypeIdentifiers

/// The one package picker: `.ipa`, `.tipa`, and an archive the importer can
/// unpack, wired to the environment that stages whatever the user chose.
///
/// Three tabs offer "Import IPA / TIPA" from their empty state, and each of
/// them would otherwise repeat the same three-line `fileImporter` with its own
/// copy of the accepted types — the sort of duplication that lets one screen
/// stop accepting `.tipa`.
struct PackageImporterModifier: ViewModifier {
    @Binding var isPresented: Bool
    @EnvironmentObject private var environment: AppEnvironment

    func body(content: Content) -> some View {
        content.fileImporter(
            isPresented: $isPresented,
            allowedContentTypes: PackageFileTypes.importable,
            allowsMultipleSelection: false
        ) { result in
            guard case .success(let urls) = result, let url = urls.first else { return }
            Task { await environment.importSelection(from: url) }
        }
    }
}

extension View {
    /// Presents the package picker and hands the choice to the importer.
    func packageImporter(isPresented: Binding<Bool>) -> some View {
        modifier(PackageImporterModifier(isPresented: isPresented))
    }
}
