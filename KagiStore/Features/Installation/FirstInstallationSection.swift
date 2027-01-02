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
            Text(
                """
                KagiStore installs under your own Apple ID or a signer you already control. It \
                does not use a shared certificate, and it will not sign anything it cannot \
                sign with an identity you hold.
                """
            )
            .font(.footnote)
            .foregroundStyle(.secondary)
        } header: {
            Text("First installation")
        } footer: {
            Text(
                "Facts come from what KagiStore holds: identities imported, profiles stored, "
                    + "pairing records saved, and your answers below.")
        }

        Section("Installation prerequisites KagiStore cannot infer") {
            ForEach(visibleQuestions) { question in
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

    private var visibleQuestions: [FirstInstallationStore.Question] {
        FirstInstallationStore.Question.allCases.filter { question in
            switch question {
            case .computerAvailable, .signerInstalled, .appleIDAvailable:
                true
            case .macWithXcode:
                store.facts.hasComputer != false
            case .developerMode:
                store.facts.hasMacWithXcode == true
            case .packageAvailable:
                store.facts.hasExistingSignerApp == true
            case .testFlightBuildReady:
                store.facts.hasMacWithXcode == true && store.facts.account == .paid
            case .paidMembership:
                store.facts.hasAppleID != false
            case .adHocProfileReady, .adHocDeliveryReady:
                store.facts.hasComputer == true && store.facts.account == .paid
            }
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
        case .needsAnswers: "Answer the unknown prerequisites to find out"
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
            Text("Computer available: \(yesNoUnknown(store.facts.hasComputer))")
            Text("Mac with Xcode: \(yesNoUnknown(store.facts.hasMacWithXcode))")
            Text("Developer Mode: \(yesNoUnknown(store.facts.hasDeveloperMode))")
            Text("Apple ID available: \(yesNoUnknown(store.facts.hasAppleID))")
            Text("Membership tier: \(accountLabel)")
            Text("Existing signer app: \(yesNoUnknown(store.facts.hasExistingSignerApp))")
            Text("Trusted KagiStore IPA ready: \(yesNoUnknown(store.facts.hasInstallablePackage))")
            Text("Signing identity imported: \(yesNoUnknown(store.facts.hasSigningIdentity))")
            Text("Ad Hoc profile covers this device: \(yesNoUnknown(store.facts.hasMatchingProfile))")
            Text("Matching Ad Hoc Distribution identity: \(yesNoUnknown(store.facts.hasMatchingAdHocIdentity))")
            Text("HTTPS IPA and manifest delivery: \(yesNoUnknown(store.facts.hasAdHocDeliveryReady))")
            Text("Pairing record saved: \(yesNoUnknown(store.facts.hasPairingRecord))")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private var accountLabel: String {
        switch store.facts.account {
        case .some(.none): "not applicable"
        case .some(.free): "free Apple ID"
        case .some(.paid): "paid developer membership"
        case nil: "not known"
        }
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
