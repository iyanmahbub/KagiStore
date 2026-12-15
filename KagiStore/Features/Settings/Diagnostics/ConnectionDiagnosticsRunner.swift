// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import Signing
import Storage

struct ConnectionDiagnosticRow: Identifiable, Sendable {
    enum State: String, Sendable { case pass, warning, failure }
    let check: ConnectionDiagnosticCheck
    let state: State
    let summary: String
    let remediation: String?
    var id: String { check.rawValue }

    var icon: String {
        switch state {
        case .pass: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .failure: "xmark.circle.fill"
        }
    }
}

enum ConnectionDiagnosticCheck: String, CaseIterable, Identifiable, Equatable, Sendable {
    case network, jitProbe, crashLogs, loopback, pairing, developerMode, appleID, anisette
    var id: String { rawValue }

    var title: String {
        switch self {
        case .network: "Network reachability"
        case .jitProbe: "JITProbe after network change"
        case .crashLogs: "Recent local crash logs"
        case .loopback: "Local loopback responder"
        case .pairing: "Saved pairing records"
        case .developerMode: "Developer Mode"
        case .appleID: "Saved Apple ID credentials"
        case .anisette: "HTTPS Anisette endpoint"
        }
    }
}

/// Executes checks in a fixed order without putting credential payloads in result rows.
@MainActor
enum ConnectionDiagnosticsRunner {
    static func run(
        container: AppContainer,
        accounts: [StoredAppleIDAccount],
        pathMonitor: CellularDownloadMonitor
    ) async -> [ConnectionDiagnosticRow] {
        var rows: [ConnectionDiagnosticRow] = []
        pathMonitor.start()
        try? await Task.sleep(for: .milliseconds(500))
        rows.append(networkResult(pathMonitor))
        rows.append(await jitProbeResult(container, networkRevision: pathMonitor.networkRevision))
        rows.append(await crashLogsResult(container))
        rows.append(await loopbackResult(container))
        rows.append(await pairingResult(container))
        rows.append(developerModeResult())
        rows.append(await appleIDResult(container, accounts: accounts))
        rows.append(await anisetteResult(container))
        return rows
    }

    private static func networkResult(_ monitor: CellularDownloadMonitor) -> ConnectionDiagnosticRow {
        if monitor.isConnected {
            return .init(
                check: .network,
                state: .pass,
                summary: "An active network path is available.",
                remediation: nil
            )
        }
        if monitor.hasResolvedPath {
            return .init(
                check: .network, state: .failure, summary: "iOS reports no active network path.",
                remediation: "Reconnect to Wi-Fi or enable cellular data, then run the check again."
            )
        }
        return .init(
            check: .network, state: .warning, summary: "The network path did not resolve in time.",
            remediation: "Check Airplane Mode and run the check again."
        )
    }

    private static func jitProbeResult(
        _ container: AppContainer,
        networkRevision: Int
    ) async -> ConnectionDiagnosticRow {
        guard networkRevision > 0 else {
            return .init(
                check: .jitProbe, state: .warning,
                summary: "No network path change has been observed since diagnostics started.",
                remediation: "After reconnecting or switching networks, rerun diagnostics and import the JITProbe report."
            )
        }
        let directory = container.importedArchivesDirectory
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        let report = urls
            .filter { $0.lastPathComponent.lowercased().hasSuffix(".jitprobe.json") }
            .compactMap { url -> JITProbeReport? in
                guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                      values.isRegularFile == true, values.isSymbolicLink != true,
                      let data = try? Data(contentsOf: url, options: [.mappedIfSafe]) else { return nil }
                return JITProbeReportParser.parse(data)
            }
            .filter { $0.networkRevision == networkRevision }
            .max { $0.timestamp < $1.timestamp }
        guard let report else {
            return .init(
                check: .jitProbe, state: .warning,
                summary: "No JITProbe report is associated with network change \(networkRevision).",
                remediation: "Run the JIT probe in the guest after reconnecting, then import its .jitprobe.json report."
            )
        }
        return .init(
            check: .jitProbe,
            state: report.passed ? .pass : .failure,
            summary: "\(report.bundleIdentifier) · \(report.timestamp.formatted(date: .abbreviated, time: .shortened)) · \(report.summary)",
            remediation: report.passed ? nil : "Re-enable JIT for the probe guest and rerun the check on the current network."
        )
    }

    private static func crashLogsResult(_ container: AppContainer) async -> ConnectionDiagnosticRow {
        let watcher = IncomingCrashLogWatcher(directory: container.importedArchivesDirectory)
        let entries = await watcher.recentEntries()
        guard !entries.isEmpty else {
            return .init(
                check: .crashLogs, state: .pass,
                summary: "No recent local crash reports were found. Report files stay on this device.",
                remediation: nil
            )
        }
        let summary = entries.prefix(4).map { entry in
            "\(entry.timestamp.formatted(date: .abbreviated, time: .shortened)) · \(entry.bundleIdentifier)"
        }.joined(separator: "\n")
        return .init(
            check: .crashLogs, state: .warning,
            summary: "\(entries.count) recent local crash report(s):\n\(summary)",
            remediation: "Review or remove imported .ips/.crash reports from the Library incoming folder. Nothing is uploaded."
        )
    }

    private static func loopbackResult(_ container: AppContainer) async -> ConnectionDiagnosticRow {
        switch await container.loopbackTunnelServer.status() {
        case .listening:
            .init(
                check: .loopback, state: .pass,
                summary: "The responder is listening on the local-only UDP endpoint.", remediation: nil
            )
        case .starting:
            .init(
                check: .loopback, state: .warning, summary: "The responder is still starting.",
                remediation: "Wait a moment, then run the check again."
            )
        case .portInUse:
            .init(
                check: .loopback, state: .failure, summary: "UDP 127.0.0.1:51820 is occupied.",
                remediation: "Stop the other VPN or tunnel using this port, then start the KagiStore responder."
            )
        case .failed:
            .init(
                check: .loopback, state: .failure, summary: "The local responder could not start.",
                remediation: "Review the loopback section in Settings and retry."
            )
        case .stopped:
            .init(
                check: .loopback, state: .warning, summary: "The local responder is stopped.",
                remediation: "Start it only when a local loopback connection is needed."
            )
        }
    }

    private static func pairingResult(_ container: AppContainer) async -> ConnectionDiagnosticRow {
        do {
            let records = try await container.pairingFileStore.records()
            var formats: [PairingFileFormat] = []
            var invalidCount = 0
            for url in records {
                if let record = try? await container.pairingFileStore.readRecord(from: url) {
                    if !formats.contains(record.format) { formats.append(record.format) }
                } else {
                    invalidCount += 1
                }
            }
            if !formats.isEmpty && invalidCount == 0 {
                let names = formats.map { $0 == .lockdown ? "Lockdown" : "Remote Pairing" }
                    .sorted().joined(separator: " and ")
                return .init(
                    check: .pairing, state: .pass,
                    summary: "Validated saved format(s): \(names).", remediation: nil
                )
            }
            if invalidCount > 0 {
                return .init(
                    check: .pairing, state: .failure, summary: "One or more saved pairing files failed validation.",
                    remediation: "Remove or re-import the invalid record from Certificates → Pairing Records."
                )
            }
            return .init(
                check: .pairing, state: .warning, summary: "No supported pairing record is saved.",
                remediation: "Import a trusted .plist, .mobiledevicepairing, or .rppairing file."
            )
        } catch {
            return .init(
                check: .pairing, state: .failure, summary: "Saved pairing records could not be read.",
                remediation: "Check Files and Keychain permissions, then re-import the trusted record."
            )
        }
    }

    private static func developerModeResult() -> ConnectionDiagnosticRow {
        .init(
            check: .developerMode, state: .warning,
            summary: "iOS does not provide a public API to read Developer Mode readiness.",
            remediation: "Confirm Developer Mode is enabled in Privacy & Security before device install "
                + "or JIT workflows."
        )
    }

    private static func appleIDResult(
        _ container: AppContainer,
        accounts: [StoredAppleIDAccount]
    ) async -> ConnectionDiagnosticRow {
        for account in accounts {
            guard let data = try? await container.vault.data(for: CertificateVaultKeys.appleIDCredentials(account.id)),
                  let credentials = try? JSONDecoder().decode(AppleIDDeveloperCredentials.self, from: data) else {
                continue
            }
            let hasSessionTokens = !credentials.adsid.isEmpty
                && !credentials.xcodeToken.isEmpty
                && !credentials.idmsToken.isEmpty
            if hasSessionTokens {
                return .init(
                    check: .appleID, state: .pass,
                    summary: "Saved Apple ID session tokens are present and the credential record decodes.",
                    remediation: nil
                )
            }
            return .init(
                check: .appleID, state: .warning,
                summary: "The saved Apple ID credential record is missing one or more session tokens.",
                remediation: "Sign in again from Certificates → Apple ID Accounts. Credential contents are never displayed."
            )
        }
        return .init(
            check: .appleID, state: .warning, summary: "No usable saved Apple ID credentials were found.",
            remediation: "Sign in again from Certificates → Apple ID Accounts. "
                + "Credential contents are never displayed."
        )
    }

    private static func anisetteResult(_ container: AppContainer) async -> ConnectionDiagnosticRow {
        let endpoint = container.configuration.anisetteServerURL ?? AppleIDSigningService.defaultAnisetteURL
        guard endpoint.scheme?.lowercased() == "https", endpoint.host != nil else {
            return .init(
                check: .anisette, state: .failure, summary: "No valid HTTPS Anisette endpoint is configured.",
                remediation: "Choose an HTTPS endpoint in Settings → Anisette."
            )
        }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 6
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            guard let response = response as? HTTPURLResponse else {
                return .init(
                    check: .anisette, state: .warning, summary: "The endpoint responded without an HTTP status.",
                    remediation: "Verify the selected Anisette server in Settings."
                )
            }
            let state: ConnectionDiagnosticRow.State = response.statusCode >= 500 ? .warning : .pass
            let remedy = response.statusCode >= 500 ? "The host is reachable but temporarily unhealthy." : nil
            return .init(
                check: .anisette, state: state,
                summary: "The configured HTTPS host responded with HTTP \(response.statusCode).", remediation: remedy
            )
        } catch {
            return .init(
                check: .anisette, state: .failure,
                summary: "The HTTPS endpoint could not be reached within the timeout.",
                remediation: "Check the host's availability and certificate, then verify it "
                    + "in Settings → Anisette."
            )
        }
    }
}
