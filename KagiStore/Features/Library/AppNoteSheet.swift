//
//  AppNoteSheet.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import KagiStoreKit
import SwiftUI

/// The one app a note is being written about.
struct AppNoteTarget: Identifiable, Equatable {
    let bundleIdentifier: String
    let appName: String

    var id: String { bundleIdentifier }

    /// Where the notes index lives: inside the workspace, so it is covered by the
    /// same backup and deletion rules as everything else the app owns.
    ///
    /// Main-actor isolated because the workspace it sits in is: a reader off the
    /// main actor receives the resolved URL rather than reaching for it.
    @MainActor static var fileURL: URL {
        AppEnvironment.workspaceDirectory
            .appendingPathComponent("AppNotes", isDirectory: true)
            .appendingPathComponent("notes.json", isDirectory: false)
    }
}

/// A private note about one app: why it is installed, which account signed it,
/// which tweak it needs.
///
/// The note is written on demand rather than on every keystroke, so closing the
/// sheet without saving is a real decision instead of an accident, and the
/// character budget is shown before the text is clipped rather than after.
struct AppNoteSheet: View {
    let target: AppNoteTarget
    let initialText: String
    let onSave: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @FocusState private var isEditorFocused: Bool

    init(target: AppNoteTarget, initialText: String, onSave: @escaping (String) -> Void) {
        self.target = target
        self.initialText = initialText
        self.onSave = onSave
        _text = State(initialValue: initialText)
    }

    private var remaining: Int { AppNoteStore.maximumLength - text.count }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                TextEditor(text: $text)
                    .focused($isEditorFocused)
                    .font(.body)
                    .frame(minHeight: 180)
                    .overlay(alignment: .topLeading) {
                        if text.isEmpty {
                            Text("For example: signed with the work account, needs the locale tweak, kept for school rota.")
                                .font(.body)
                                .foregroundStyle(.tertiary)
                                .padding(.top, 8)
                                .padding(.leading, 5)
                                .allowsHitTesting(false)
                        }
                    }
                    .accessibilityIdentifier("note.editor")

                HStack {
                    Text(remaining >= 0 ? "\(remaining) characters left" : "\(-remaining) over the limit")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(remaining >= 0 ? .secondary : Theme.danger)
                    Spacer()
                    if !initialText.isEmpty {
                        Button("Delete Note", role: .destructive) {
                            onSave("")
                            dismiss()
                        }
                    }
                }
                .padding(.horizontal, 4)
                Spacer()
            }
            .padding()
            .navigationTitle(target.appName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onSave(text)
                        dismiss()
                    }
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines) == initialText)
                }
            }
            .onAppear { isEditorFocused = initialText.isEmpty }
        }
    }
}
