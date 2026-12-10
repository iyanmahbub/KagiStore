// Copyright (c) KagiStore. All rights reserved.

import Storage
import SwiftUI

/// Reorders and toggles the dashboard modules saved in local app preferences.
struct HomeLayoutEditorSheet: View {
    @Binding var layout: HomeDashboardLayout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(layout.order) { module in
                        Toggle(isOn: visibilityBinding(for: module)) {
                            Label(module.title, systemImage: module.symbol)
                        }
                        .disabled(!layout.hidden.contains(module) && layout.visibleModules.count == 1)
                    }
                    .onMove(perform: moveModules)
                } footer: {
                    Text("Drag to change dashboard order. Keep at least one module visible.")
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Customize Home")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func visibilityBinding(for module: HomeDashboardModule) -> Binding<Bool> {
        Binding(
            get: { !layout.hidden.contains(module) },
            set: { isVisible in
                withAnimation(reduceMotion ? nil : .snappy) {
                    layout.setVisible(isVisible, for: module)
                }
            }
        )
    }

    private func moveModules(from source: IndexSet, to destination: Int) {
        withAnimation(reduceMotion ? nil : .snappy) {
            layout.move(from: source, toOffset: destination)
        }
    }
}
