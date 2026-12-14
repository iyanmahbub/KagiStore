// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

struct DiscoverShelfPreferencesSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var order: [DiscoverShelfKind]
    @State private var hidden: Set<DiscoverShelfKind>
    let onSave: (String, String) -> Void

    init(order: String, hidden: String, onSave: @escaping (String, String) -> Void) {
        _order = State(initialValue: DiscoverShelfKind.decodeOrder(order))
        _hidden = State(initialValue: DiscoverShelfKind.decodeHidden(hidden))
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(Array(order.enumerated()), id: \.element.id) { index, shelf in
                    HStack(spacing: 10) {
                        Toggle(shelf.title, isOn: visibilityBinding(for: shelf))
                        Button {
                            moveShelf(at: index, by: -1)
                        } label: {
                            Image(systemName: "arrow.up")
                        }
                        .disabled(index == 0)
                        .accessibilityLabel("Move \(shelf.title) up")
                        Button {
                            moveShelf(at: index, by: 1)
                        } label: {
                            Image(systemName: "arrow.down")
                        }
                        .disabled(index == order.count - 1)
                        .accessibilityLabel("Move \(shelf.title) down")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Discover Shelves")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        onSave(DiscoverShelfKind.encodeOrder(order), DiscoverShelfKind.encodeHidden(hidden))
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func visibilityBinding(for shelf: DiscoverShelfKind) -> Binding<Bool> {
        Binding(
            get: { !hidden.contains(shelf) },
            set: { isVisible in
                if isVisible { hidden.remove(shelf) }
                else { hidden.insert(shelf) }
            }
        )
    }

    private func moveShelf(at index: Int, by offset: Int) {
        let destination = index + offset
        guard order.indices.contains(index), order.indices.contains(destination) else { return }
        order.swapAt(index, destination)
    }
}

enum DiscoverShelfKind: String, CaseIterable, Identifiable {
    case pinnedSources
    case recentlyAdded
    case allSources
    case latestFromSources

    static let defaultOrder = [pinnedSources, recentlyAdded, allSources, latestFromSources]
    static let defaultOrderRaw = encodeOrder(defaultOrder)

    var id: String { rawValue }

    var title: String {
        switch self {
        case .pinnedSources: "Pinned repository shelves"
        case .recentlyAdded: "Recently Added"
        case .allSources: "All Sources"
        case .latestFromSources: "Latest from Sources"
        }
    }

    static func decodeOrder(_ value: String) -> [Self] {
        let decoded = value.split(separator: ",").compactMap { Self(rawValue: String($0)) }
        var result = decoded
        for shelf in defaultOrder where !result.contains(shelf) { result.append(shelf) }
        return result
    }

    static func decodeHidden(_ value: String) -> Set<Self> {
        Set(value.split(separator: ",").compactMap { Self(rawValue: String($0)) })
    }

    static func encodeOrder(_ shelves: [Self]) -> String {
        shelves.map(\.rawValue).joined(separator: ",")
    }

    static func encodeHidden(_ shelves: Set<Self>) -> String {
        shelves.map(\.rawValue).sorted().joined(separator: ",")
    }
}
