//
//  CollectionsView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// User-curated, locally persisted app collections backed by stable bundle IDs.
struct CollectionsView: View {
    @EnvironmentObject private var sourceStore: SourceStore
    @State private var collections: [StoreCollection] = []
    @State private var isLoaded = false
    @State private var canEdit = true
    @State private var showingCreateSheet = false
    @State private var newCollectionName = ""
    @State private var persistenceError: String?

    private let persistenceKey = "app.kagistore.store.collections.v1"

    var body: some View {
        List {
            if let persistenceError, !canEdit {
                ContentUnavailableView(
                    "Collections Could Not Be Loaded",
                    systemImage: "exclamationmark.triangle",
                    description: Text(persistenceError))
            } else {
                if let persistenceError {
                    Section {
                        Label(persistenceError, systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                }
                if collections.isEmpty {
                    ContentUnavailableView(
                        "Create Your First Collection",
                        systemImage: "rectangle.stack.badge.plus",
                        description: Text("Save apps from your sources into collections you can revisit and edit."))
                } else {
                    ForEach($collections) { $collection in
                        NavigationLink {
                            StoreCollectionDetailView(
                                collection: $collection,
                                onChange: persistCollections
                            )
                            .kagiEnvironment()
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "rectangle.stack.fill")
                                    .font(.title3)
                                    .foregroundStyle(Theme.accent)
                                    .frame(width: 42, height: 42)
                                    .background(
                                        Theme.accentSoft,
                                        in: RoundedRectangle(cornerRadius: Theme.Radius.control))
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(collection.name)
                                        .font(.headline)
                                    Text("\(collection.bundleIdentifiers.count) saved apps")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.vertical, 3)
                        }
                        .disabled(!canEdit)
                        .swipeActions {
                            Button(role: .destructive) {
                                delete(collection.id)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                            .disabled(!canEdit)
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Theme.backdrop)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    newCollectionName = ""
                    showingCreateSheet = true
                } label: {
                    Image(systemName: "plus")
                }
                .disabled(!canEdit)
                .accessibilityLabel("Create collection")
            }
        }
        .sheet(isPresented: $showingCreateSheet) {
            NavigationStack {
                Form {
                    TextField("Collection name", text: $newCollectionName)
                        .textInputAutocapitalization(.words)
                        .autocorrectionDisabled()
                }
                .navigationTitle("New Collection")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { showingCreateSheet = false }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Create", action: createCollection)
                            .disabled(newCollectionName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .presentationDetents([.medium])
        }
        .onAppear(perform: loadCollections)
        .onChange(of: collections) { _, _ in persistCollections() }
        .sensoryFeedback(.success, trigger: collections.count)
    }

    private func loadCollections() {
        guard !isLoaded else { return }
        defer { isLoaded = true }
        guard let data = UserDefaults.standard.data(forKey: persistenceKey) else { return }
        do {
            collections = try JSONDecoder().decode([StoreCollection].self, from: data)
        } catch {
            canEdit = false
            persistenceError = "The saved collection file is invalid. It was left untouched to avoid losing your data."
        }
    }

    private func persistCollections() {
        guard isLoaded, canEdit else { return }
        do {
            let data = try JSONEncoder().encode(collections)
            UserDefaults.standard.set(data, forKey: persistenceKey)
            persistenceError = nil
        } catch {
            persistenceError = "Collections could not be saved. Check available storage and try again."
        }
    }

    private func createCollection() {
        let name = newCollectionName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canEdit, !name.isEmpty else { return }
        collections.append(StoreCollection(name: name))
        showingCreateSheet = false
    }

    private func delete(_ id: UUID) {
        guard canEdit else { return }
        collections.removeAll { $0.id == id }
    }
}

private struct StoreCollectionDetailView: View {
    @EnvironmentObject private var sourceStore: SourceStore
    @Binding var collection: StoreCollection
    let onChange: () -> Void

    @State private var selectedApp: StoreApp?
    @State private var showingAppPicker = false

    var body: some View {
        List {
            if collection.bundleIdentifiers.isEmpty {
                ContentUnavailableView(
                    "No Apps Saved",
                    systemImage: "square.grid.2x2",
                    description: Text("Use Add Apps to save items from your current sources."))
            } else {
                ForEach(collection.bundleIdentifiers, id: \.self) { identifier in
                    if let entry = sourceStore.catalog.entry(bundleIdentifier: identifier) {
                        Button {
                            selectedApp = entry.app
                        } label: {
                            StoreAppRow(entry: entry)
                        }
                        .buttonStyle(.plain)
                        .storeAppActions(for: entry.app, sourceURL: entry.sources.first) {
                            selectedApp = entry.app
                        }
                    } else {
                        Label(identifier, systemImage: "app.dashed")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .swipeActions {
                                Button(role: .destructive) {
                                    remove(identifier)
                                } label: {
                                    Label("Remove", systemImage: "trash")
                                }
                            }
                    }
                }
                .onDelete(perform: removeRows)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Theme.backdrop)
        .navigationTitle(collection.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showingAppPicker = true
                } label: {
                    Label("Add Apps", systemImage: "plus")
                }
                .accessibilityLabel("Add apps to collection")
            }
        }
        .sheet(isPresented: $showingAppPicker) {
            appPicker
        }
        .sheet(item: $selectedApp) { app in
            AppDetailsView(app: app)
                .kagiEnvironment()
        }
        .onChange(of: collection) { _, _ in onChange() }
        .sensoryFeedback(.success, trigger: collection.bundleIdentifiers.count)
    }

    private var appPicker: some View {
        NavigationStack {
            List {
                if sourceStore.catalog.entries.isEmpty {
                    ContentUnavailableView(
                        "No Apps to Add",
                        systemImage: "square.grid.2x2",
                        description: Text("Add and refresh a source before building a collection."))
                } else {
                    ForEach(sourceStore.catalog.entries, id: \.app.bundleIdentifier) { entry in
                        let isSaved = collection.bundleIdentifiers.contains(entry.app.bundleIdentifier)
                        Button {
                            guard !isSaved else { return }
                            var updated = collection
                            updated.add(bundleIdentifier: entry.app.bundleIdentifier)
                            collection = updated
                        } label: {
                            HStack(spacing: 12) {
                                StoreAppRow(entry: entry)
                                if isSaved {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(Theme.accent)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(isSaved)
                        .storeAppActions(for: entry.app, sourceURL: entry.sources.first) {
                            selectedApp = entry.app
                        }
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Theme.backdrop)
            .navigationTitle("Add Apps")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { showingAppPicker = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func remove(_ identifier: String) {
        var updated = collection
        guard updated.remove(bundleIdentifier: identifier) else { return }
        collection = updated
    }

    private func removeRows(at offsets: IndexSet) {
        let identifiers = offsets.map { collection.bundleIdentifiers[$0] }
        var updated = collection
        for identifier in identifiers {
            updated.remove(bundleIdentifier: identifier)
        }
        collection = updated
    }
}
