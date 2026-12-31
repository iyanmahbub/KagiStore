//
//  InstallRoutePlanSection.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// The routes this build has, what each one needs, and which one will run.
///
/// Everything here comes from the shared engine: the assessments, the chosen
/// route, the fallbacks and the recovery list. A card cannot say a route is ready
/// unless the engine said so, and a route whose stage this build cannot perform
/// is shown as unsupported rather than hidden.
struct InstallRoutePlanSection: View {
    @EnvironmentObject private var store: FirstInstallationStore

    var body: some View {
        Section {
            if let package = store.plannedPackage {
                Text("Judging \(package.bundleIdentifier) \(package.version) (\(package.build))")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                ForEach(store.unifiedAssessments) { assessment in
                    routeRow(assessment)
                }
                planRows
                recoveryRows
            } else {
                Text(
                    "Choose a package to see which routes apply. Until then, this is what "
                        + "each route would need."
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
                ForEach(environmentSummaries, id: \.title) { summary in
                    LabeledContent(summary.title, value: summary.detail)
                        .font(.footnote)
                }
            }
        } header: {
            Text("Routes and what they need")
        } footer: {
            Text(
                "A prepared package, an export or a handoff is not an installation. Only a "
                    + "device report that names the app and its version is treated as one."
            )
            .font(.caption)
        }
    }

    // MARK: - Rows

    private func routeRow(_ assessment: UnifiedRouteAssessment) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(assessment.route.rawValue)
                    .font(.subheadline.weight(.medium))
                Spacer(minLength: 4)
                Text(assessment.environment.title)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                Image(systemName: symbol(for: assessment.decision))
                    .foregroundStyle(tone(for: assessment.decision))
                Text(decisionText(assessment.decision))
                    .font(.caption)
                    .foregroundStyle(tone(for: assessment.decision))
            }
            if let remedy = assessment.remedy {
                Text(remedy)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            "\(assessment.route.rawValue), \(assessment.environment.title), "
                + decisionText(assessment.decision))
    }

    @ViewBuilder
    private var planRows: some View {
        switch store.unifiedPlan {
        case .success(let plan):
            LabeledContent("Selected", value: plan.chosen.route.rawValue)
            LabeledContent("Runs", value: plan.environment.title)
            ForEach(plan.stages, id: \.self) { stage in
                Label(stage.title, systemImage: "checklist")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if !plan.fallbacks.isEmpty {
                DisclosureGroup("Fallbacks if it stops") {
                    ForEach(plan.fallbacks) { fallback in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(fallback.route.rawValue)
                                .font(.caption.weight(.medium))
                            if let remedy = fallback.remedy {
                                Text(remedy)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .font(.caption)
            }
            ForEach(plan.notices, id: \.self) { notice in
                Text(notice)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .failure(let refusal):
            Label(refusal.explanation, systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(Theme.warning)
        case .none:
            EmptyView()
        }
    }

    /// Recovery guidance for the stages this plan actually runs.
    @ViewBuilder
    private var recoveryRows: some View {
        if case .success(let plan) = store.unifiedPlan {
            let obstacles = InstallObstacle.obstacles(for: plan.stages)
            if !obstacles.isEmpty {
                DisclosureGroup("If it stops") {
                    ForEach(Array(obstacles.enumerated()), id: \.offset) { _, obstacle in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(obstacle.stage.title)
                                .font(.caption.weight(.medium))
                            ForEach(obstacle.nextSteps, id: \.self) { step in
                                Text(step)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                .font(.caption)
            }
        }
    }

    // MARK: - Presentation

    /// What each environment is, before a package is chosen.
    private var environmentSummaries: [(title: String, detail: String)] {
        [
            ("No computer", "Runs entirely on this device once signing material exists."),
            ("One computer step", "A pairing record or a transport is prepared once."),
            ("With a computer", "The build or the transfer stays on a computer."),
        ]
    }

    private func symbol(for decision: UnifiedRouteAssessment.Decision) -> String {
        switch decision {
        case .ready: return "checkmark.circle.fill"
        case .needsSetup: return "exclamationmark.circle"
        case .unsupported: return "nosign"
        case .refused: return "xmark.circle"
        }
    }

    private func tone(for decision: UnifiedRouteAssessment.Decision) -> Color {
        switch decision {
        case .ready: return Theme.success
        case .needsSetup: return Theme.warning
        case .unsupported, .refused: return Theme.danger
        }
    }

    private func decisionText(_ decision: UnifiedRouteAssessment.Decision) -> String {
        switch decision {
        case .ready:
            return "Ready"
        case .needsSetup(let items):
            return "Needs " + items.joined(separator: ", ")
        case .unsupported(let stage):
            return "This build cannot perform " + stage.title.lowercased()
        case .refused(let reason):
            return "Not applicable: " + reason
        }
    }
}
