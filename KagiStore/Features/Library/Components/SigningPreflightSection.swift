// Copyright (c) KagiStore. All rights reserved.

import Signing
import SwiftUI
import UIKit

/// Presents pre-sign compatibility findings and copy/share actions for the audit result.
struct SigningPreflightSection: View {
    let report: PreSignValidationReport?
    let issueMessage: String?
    let estimatedDuration: String?
    let isRunning: Bool
    let onRun: () -> Void

    private var summary: String? {
        guard let report else { return nil }
        let issueLines = report.issues.map {
            "\($0.severity.rawValue.uppercased()) [\($0.code.rawValue)]: \($0.message)"
        }
        let findings = issueLines.isEmpty ? ["No blocking issues or warnings were found."] : issueLines
        let deviceEligibility: String = {
            guard let match = report.udidMatch else { return "Not evaluated" }
            if match.provisionsAllDevices { return "Profile permits all devices" }
            return match.isDeviceIncluded ? "Target device is included" : "Target device is not included"
        }()
        return ([
            "App: \(report.displayName)",
            "Bundle ID: \(report.bundleIdentifier)",
            "Version: \(report.version)",
            "Build: \(report.buildNumber ?? "Not declared")",
            "Minimum iOS: \(report.minimumOSVersion ?? "Not declared")",
            "FairPlay encrypted: \(report.isFairPlayEncrypted ? "Yes" : "No")",
            "Device eligibility: \(deviceEligibility)",
            "Architectures: \(report.architectures.isEmpty ? "Unknown" : report.architectures.joined(separator: ", "))",
            "Extensions inspected: \(report.auditedExtensionCount)",
            "Errors: \(report.issues.filter { $0.severity == .error }.count) · Warnings: \(report.issues.filter { $0.severity == .warning }.count)",
            "Result: \(report.canProceed ? "Ready for signing" : "Blocked")"
        ] + findings).joined(separator: "\n")
    }

    var body: some View {
        Section {
            Button(action: onRun) {
                if isRunning {
                    ProgressView("Auditing package…")
                } else {
                    Label("Run Preflight Audit", systemImage: "checklist")
                }
            }
            .disabled(isRunning)

            if let report {
                Label(
                    report.canProceed ? "Preflight passed" : "Signing is blocked",
                    systemImage: report.canProceed ? "checkmark.circle.fill" : "xmark.octagon.fill"
                )
                .foregroundStyle(report.canProceed ? Color.green : Color.red)
                LabeledContent("Version", value: report.version)
                LabeledContent("Build", value: report.buildNumber ?? "Not declared")
                LabeledContent("Minimum iOS", value: report.minimumOSVersion ?? "Not declared")
                LabeledContent("FairPlay", value: report.isFairPlayEncrypted ? "Encrypted" : "Not detected")
                LabeledContent(
                    "Findings",
                    value: "\(report.issues.filter { $0.severity == .error }.count) errors · "
                        + "\(report.issues.filter { $0.severity == .warning }.count) warnings"
                )
                if let match = report.udidMatch {
                    LabeledContent(
                        "Device eligibility",
                        value: match.provisionsAllDevices
                            ? "Profile allows all devices"
                            : (match.isDeviceIncluded ? "This device is listed in the profile" : "This device is not listed in the profile")
                    )
                }
                LabeledContent(
                    "Mach-O architectures",
                    value: report.architectures.isEmpty ? "Unknown" : report.architectures.joined(separator: ", ")
                )
                LabeledContent("Extensions inspected", value: "\(report.auditedExtensionCount)")
                if let estimatedDuration {
                    LabeledContent("Estimated signing time", value: estimatedDuration)
                }

                if report.issues.isEmpty {
                    Text("No blocking issues or warnings were found.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(report.issues) { issue in
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(issue.message)
                                    .font(.footnote)
                                Text(issue.code.rawValue)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(
                                systemName: issue.severity == .error
                                    ? "xmark.circle.fill"
                                    : "exclamationmark.triangle.fill"
                            )
                                .foregroundStyle(issue.severity == .error ? Color.red : Color.orange)
                        }
                    }
                }

                if let summary {
                    HStack {
                        Button {
                            UIPasteboard.general.string = summary
                        } label: {
                            Label("Copy report", systemImage: "doc.on.doc")
                        }
                        ShareLink(item: summary) {
                            Label("Share report", systemImage: "square.and.arrow.up")
                        }
                    }
                    .font(.footnote)
                }
            }

            if let issueMessage {
                Text(issueMessage)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
        } header: {
            Text("Preflight")
        } footer: {
            Text("Signing always runs a fresh audit using the current patch, profile, extension, and tweak choices.")
        }
    }
}
