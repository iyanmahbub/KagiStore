// Copyright (c) KagiStore. All rights reserved.

import AppIntents
import Foundation
import SwiftUI
import WidgetKit

@available(iOSApplicationExtension 18.0, *)
struct KagiStoreSearchControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.kagistore.control.search") {
            ControlWidgetButton(action: OpenKagiStoreSearchIntent()) {
                Label("Search KagiStore", systemImage: "magnifyingglass")
            }
        }
        .displayName("KagiStore Search")
        .description("Open the KagiStore Search tab from Control Center.")
    }
}

@available(iOSApplicationExtension 18.0, *)
private struct OpenKagiStoreSearchIntent: AppIntent {
    static let title: LocalizedStringResource = "Search KagiStore"
    static let openAppWhenRun = true

    func perform() async throws -> some IntentResult {
        let groupIdentifier = (Bundle.main.object(forInfoDictionaryKey: "AppGroupIdentifier") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let groupIdentifier,
           !groupIdentifier.isEmpty,
           !groupIdentifier.contains("$("),
           let defaults = UserDefaults(suiteName: groupIdentifier) {
            defaults.set("search", forKey: "pendingControlCenterDestination")
        }
        return .result()
    }
}
