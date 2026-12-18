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

    private let scripts = JITScriptRunner.defaultScripts()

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
            SectionHeader(title: "Enable JIT")
            if libraryStore.entries.isEmpty {
                Text("Install an app first — JIT attaches to apps KagiStore manages.")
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
                    Button("Enable") {
                        Task { await enableJIT(for: entry) }
                    }
                    .buttonStyle(.bordered)
                    .tint(Theme.accent)
                    .disabled(!canEnableJIT)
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
            Picker("Script", selection: $selectedScript) {
                Text("Select…").tag("")
                ForEach(scripts) { script in
                    Text(script.title).tag(script.id)
                }
            }
            .pickerStyle(.menu)

            HStack {
                PrimaryButton(title: isRunning ? "Running…" : "Run",
                              systemImage: "play.fill",
                              isEnabled: !selectedScript.isEmpty && !isRunning) {
                    Task { await runScript() }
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

    private var canEnableJIT: Bool {
        // A live link is required for JIT attach; the pairing sheet owns
        // opening it, and we surface the requirement instead of failing.
        false
    }

    private func enableJIT(for entry: LibraryEntry) async {
        status = "Pair a device in Tools → Pairing, then retry — JIT attaches over the link."
    }

    private func runScript() async {
        guard let script = scripts.first(where: { $0.id == selectedScript }) else { return }
        isRunning = true
        defer { isRunning = false }

        let runner = JITScriptRunner()
        var lines: [String] = []
        do {
            let result = try await runner.execute(script: script) { line in
                lines.append(line)
            }
            lines = result
            status = "Finished in \(String(format: "%.0f", result.duration * 1000)) ms."
        } catch let failure as JITScriptRunner.ScriptError {
            switch failure {
            case .unknownScript:
                status = "That script is no longer available."
            case .scriptSyntax(let detail):
                status = "Script error: \(detail)"
            }
            lines.append("error: \(status)")
        } catch {
            status = error.localizedDescription
            lines.append("error: \(status)")
        }
        scriptOutput = lines
    }
}
