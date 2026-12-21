//
//  FeatureTogglesView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI

/// Optional feature switches that live outside the area-specific
/// sections.
struct FeatureTogglesView: View {
    @EnvironmentObject private var settingsStore: SettingsStore

    var body: some View {
        Toggle(
            "Show source news",
            isOn: $settingsStore.showsSourceNews)
    }
}
