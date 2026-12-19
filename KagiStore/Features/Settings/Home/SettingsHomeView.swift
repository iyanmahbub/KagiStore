import SwiftUI

/// Settings home: quick actions and the feature toggles that are not
/// tied to a specific settings area.
struct SettingsHomeView: View {
    var body: some View {
        Section("Home") {
            QuickActionsView()
            FeatureTogglesView()
        }
    }
}
