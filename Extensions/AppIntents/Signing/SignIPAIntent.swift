//
//  SignIPAIntent.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import AppIntents
import KagiStoreKit

/// Stages a chosen IPA into the import inbox and hands it to the
/// app, which claims the ticket and walks the existing signing flow
/// with the user's certificate choices.
struct SignIPAIntent: AppIntent {
    static let title: LocalizedStringResource = "Sign KagiStore IPA"
    static let description = IntentDescription(
        "Stages an IPA file for signing in KagiStore.")

    static let openAppWhenRun = true

    @Parameter(title: "IPA File")
    var file: IntentFile

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let data = file.data
        guard !data.isEmpty else {
            throw $file.needsValueError("The selected file is empty.")
        }
        let filename = file.filename ?? "Shared.ipa"
        _ = try ShareStaging.stage(
            data: data,
            filename: filename)
        return .result(dialog: "Ready to sign \(filename).")
    }
}
