// Copyright (c) KagiStore. All rights reserved.

import Storage
import SwiftUI
#if DEBUG || STAGING
import UIKit

/// Diagnostics and test hooks exposed only in development configurations.
public struct DebugMenuView: View {
    private let logger: KagiLogger?
    @State private var entries: [String] = []

    public init(logger: KagiLogger? = nil) {
        self.logger = logger
    }

    public var body: some View {
        NavigationStack {
            List {
                Section("Build") {
                    LabeledContent("Configuration",
                                   value: Bundle.main.object(forInfoDictionaryKey: "AppEnvironment") as?
                                                             String ?
                                                             ?
                                                             "Unknown")
                    LabeledContent("Bundle", value: Bundle.main.bundleIdentifier ?? "Unknown")
                }
                Section("Recent Events") {
                    if entries.isEmpty {
                        Text("No diagnostic events have been recorded.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(entries.indices, id: \.self) { index in
                            Text(entries[index])
                                .font(.system(.footnote, design: .monospaced))
                        }
                    }
                }
                Section {
                    Button("Clear Diagnostic Events", role: .destructive) {
                        Task {
                            await logger?.clear()
                            entries = []
                        }
                    }
                    .disabled(entries.isEmpty)
                }
            }
            .navigationTitle("Debug")
            .task {
                entries = await logger?.snapshot() ?? []
            }
        }
    }
}

struct ShakeDetector: UIViewControllerRepresentable {
    var onShake: () -> Void

    func makeUIViewController(context: Context) -> ShakeController {
        let controller = ShakeController()
        controller.onShake = onShake
        return controller
    }

    func updateUIViewController(_ controller: ShakeController, context: Context) {
        controller.onShake = onShake
    }
}

final class ShakeController: UIViewController {
    var onShake: (() -> Void)?
    override var canBecomeFirstResponder: Bool { true }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
    }

    override func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        super.motionEnded(motion, with: event)
        if motion == .motionShake { onShake?() }
    }
}
#endif
