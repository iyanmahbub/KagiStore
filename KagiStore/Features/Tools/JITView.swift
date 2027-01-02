//
//  JITView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// JIT center: per-app enablement plus the script runner.
struct JITView: View {
    @EnvironmentObject private var sourceStore: SourceStore
    @EnvironmentObject private var libraryStore: LibraryStore
    @EnvironmentObject private var downloadStore: DownloadStore

    @State private var selectedScript = ""
    @State private var scriptOutput: [String] = []
    @State private var isRunning = false
    @State private var status = ""

    private let scripts = JITView.builtinScripts()

    var body: some View {
        ZStack {
            screenBackground()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    appsSection
                    scriptSection
                }
                .padding()
            }
        }
        .navigationTitle("JIT")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var appsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "JIT attachment")
            Text(
                "A debugger-attach transport is not available in this build. Pairing a device does not enable JIT; KagiStore will not report an app as JIT-enabled without a verified attach result."
            )
            .font(.footnote)
            .foregroundStyle(.secondary)
            .cardStyle()
            if libraryStore.entries.isEmpty {
                Text("Import an app to review its JIT availability.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .cardStyle()
            }
            ForEach(libraryStore.entries) { entry in
                HStack {
                    Image(systemName: "bolt.horizontal.circle")
                        .foregroundStyle(Theme.accent)
                    VStack(alignment: .leading) {
                        Text(entry.name)
                            .font(.subheadline.weight(.medium))
                        Text(entry.bundleIdentifier)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    Label("Unavailable", systemImage: "lock")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .cardStyle()
            }
            if !status.isEmpty {
                Text(status)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var scriptSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Diagnostics scripts")
            Text(
                "Scripts run in a local JavaScript context and can only return bounded launch arguments, environment values and diagnostic logs. They do not attach a debugger or enable JIT; no remote process operation is performed."
            )
            .font(.footnote)
            .foregroundStyle(.secondary)
            Label(
                "Run only trusted scripts. The current JavaScriptCore wrapper cannot forcibly interrupt a script that runs indefinitely.",
                systemImage: "exclamationmark.triangle"
            )
            .font(.caption)
            .foregroundStyle(Theme.warning)
            .fixedSize(horizontal: false, vertical: true)

            Picker("Script", selection: $selectedScript) {
                Text("Select…").tag("")
                ForEach(scripts) { script in
                    Text(script.name).tag(script.id)
                }
            }
            .pickerStyle(.menu)

            HStack {
                PrimaryButton(
                    title: isRunning ? "Running…" : "Run",
                    systemImage: "play.fill",
                    isEnabled: !selectedScript.isEmpty && !isRunning
                ) {
                    runScript()
                }
                Button("Clear") {
                    scriptOutput.removeAll()
                    status = ""
                }
                .buttonStyle(.bordered)
                .disabled(scriptOutput.isEmpty)
            }

            if !scriptOutput.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(scriptOutput.enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .cardStyle()
            }
        }
    }

    private func runScript() {
        guard let script = scripts.first(where: { $0.id == selectedScript }) else { return }
        isRunning = true
        defer { isRunning = false }

        do {
            let result = try JITScriptRunner.run(script)
            scriptOutput = result.logLines
            if !result.launchArguments.isEmpty {
                scriptOutput.append("launch: \(result.launchArguments.joined(separator: " "))")
            }
            if !result.environment.isEmpty {
                let pairs = result.environment.map { "\($0.key)=\($0.value)" }
                scriptOutput.append("env: \(pairs.joined(separator: " "))")
            }
            status = scriptOutput.isEmpty ? "Script finished with no output." : "Finished."
        } catch JITScriptRunner.ScriptError.unavailable {
            status = "Script runtime is unavailable on this device."
        } catch JITScriptRunner.ScriptError.syntaxError(let detail) {
            status = "Syntax error: \(detail)"
        } catch JITScriptRunner.ScriptError.runtimeError(let detail) {
            status = "Runtime error: \(detail)"
        } catch {
            status = error.localizedDescription
        }
    }

    /// Small built-in scripts that exercise the restricted host API.
    private static func builtinScripts() -> [JITScript] {
        [
            JITScript(
                bundleIdentifier: "kagi.diag.environment",
                name: "Environment report",
                source: """
                    kagi.log("bundle: " + app.bundleIdentifier);
                    kagi.launch([], {});
                    """),
            JITScript(
                bundleIdentifier: "kagi.diag.arguments",
                name: "Forward FPS arguments",
                source: """
                    kagi.log("requesting 60 fps");
                    kagi.launch(["--fps", "60"], { GL_ES: "3" });
                    """),
            JITScript(
                bundleIdentifier: "kagi.diag.stress",
                name: "Warm-up loop",
                source: """
                    for (var i = 0; i < 5; i++) {
                      kagi.log("warm " + i);
                    }
                    kagi.launch([], {});
                    """),
        ]
    }
}
