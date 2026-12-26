//
//  FirstInstallationSection.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// "Can this iPhone install KagiStore at all, and how?" — the question a first-run user
/// actually has, answered from measured facts instead of a button that would fail later.
///
/// The section shows one verdict, the two facts iOS cannot expose as questions, and every
/// first-installation route with its prerequisites, its reason for being unavailable and
/// the next thing to do. Routes that run inside KagiStore are not listed: they are not
/// first installations, and showing them here would imply they were.
struct FirstInstallationSection: View {
    @EnvironmentObject private var store: FirstInstallationStore

    var body: some View {
        Section {
            verdict
            ForEach(store.outcome.routes.filter(\.route.canPerformFirstInstallation)) { route in
                row(for: route)
            }
            Text("""
                KagiStore installs under your own Apple ID or a signer you already control. It \
                does not use a shared certificate, and it will not sign anything it cannot \
                sign with an identity you hold.
                """)
                .font(.footnote)
                .foregroundStyle(.secondary)
        } header: {
            Text("First installation")
        } footer: {
            Text("Facts come from what KagiStore holds: identities imported, profiles stored, "
                 + "pairing records saved, and your answers below.")
        }

        Section("Two facts KagiStore cannot detect") {
            ForEach(FirstInstallationStore.Question.allCases) { question in
                VStack(alignment: .leading, spacing: 6) {
                    Text(question.prompt)
                        .font(.subheadline.weight(.medium))
                    Text(question.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker(
                        question.prompt,
                        selection: Binding(
                            get: { store.answer(for: question) },
                            set: { store.setAnswer($0, for: question) })
                    ) {
                        ForEach(FirstInstallationStore.Answer.allCases) { answer in
                            Text(answer.title).tag(answer)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                .padding(.vertical, 2)
            }
        }

        Section {
            Button {
                store.refresh()
            } label: {
                Label("Recheck this device", systemImage: "arrow.clockwise")
            }
            factsSummary
        }
    }

    // MARK: - Verdict

    @ViewBuilder
    private var verdict: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: verdictSymbol)
                .foregroundStyle(verdictTint)
                .font(.title3)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(verdictTitle)
                    .font(.subheadline.weight(.semibold))
                Text(store.outcome.summary)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var verdictTitle: String {
        switch store.outcome {
        case .installable: "This device can install KagiStore"
        case .blocked: "KagiStore cannot be installed on this device yet"
        case .needsAnswers: "Answer two questions to find out"
        }
    }

    private var verdictSymbol: String {
        switch store.outcome {
        case .installable: "checkmark.seal.fill"
        case .blocked: "xmark.seal.fill"
        case .needsAnswers: "questionmark.circle.fill"
        }
    }

    private var verdictTint: Color {
        switch store.outcome {
        case .installable: .green
        case .blocked: .red
        case .needsAnswers: .orange
        }
    }

    // MARK: - Routes

    private func row(for route: RouteAssessment) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(route.route.displayName)
                    .font(.subheadline.weight(.medium))
                Spacer(minLength: 8)
                badge(for: route)
            }
            if !route.prerequisites.isEmpty {
                Text("Needs: " + route.prerequisites.joined(separator: "; "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let detail = gapDescription(for: route.availability) {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(route.nextStep)
                .font(.caption)
                .foregroundStyle(route.isAvailable ? .primary : .secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func badge(for route: RouteAssessment) -> some View {
        switch route.availability {
        case .available:
            Text("Available").badge(.green)
        case .missingPrerequisites:
            Text("Needs more").badge(.red)
        case .undetermined:
            Text("Needs an answer").badge(.orange)
        case .notApplicable:
            Text("Not a first install").badge(.gray)
        }
    }

    /// Why the route is not available, in the route's own words.
    private func gapDescription(for availability: RouteAssessment.Availability) -> String? {
        switch availability {
        case .available:
            nil
        case let .missingPrerequisites(labels):
            "Missing: " + labels.joined(separator: "; ")
        case let .undetermined(labels):
            "Not known yet: " + labels.joined(separator: "; ")
        case let .notApplicable(reason):
            reason
        }
    }

    private var factsSummary: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("This device: iOS \(store.facts.iosMajorVersion)")
            Text("Signing identity imported: \(yesNoUnknown(store.facts.hasSigningIdentity))")
            Text("Matching profile stored: \(yesNoUnknown(store.facts.hasMatchingProfile))")
            Text("Pairing record saved: \(yesNoUnknown(store.facts.hasPairingRecord))")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func yesNoUnknown(_ value: Bool?) -> String {
        switch value {
        case true?: "yes"
        case false?: "no"
        case nil: "not known"
        }
    }
}

private extension Text {
    /// A small tone-coloured badge, matching the tone vocabulary the rest of the app uses.
    func badge(_ tone: Color) -> some View {
        self
            .font(.caption2.weight(.semibold))
            .foregroundStyle(tone)
    }
}
