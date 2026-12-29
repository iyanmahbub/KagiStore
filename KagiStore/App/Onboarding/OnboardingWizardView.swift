//
//  OnboardingWizardView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import KagiStoreKit
import SwiftUI

/// First launch: the path, the transport copy, the loopback files and the
/// pairing-code countdown.
///
/// The wizard owns no policy. `OnboardingPathPlan` decided the path from the
/// system version before the first screen was drawn, `DeviceTransportRouter`
/// decides the transport from the evidence the phone can see, and
/// `SelfPairingSession` owns the pairing code and its 120-second window. This
/// view exists to show those answers and to hand files to the share sheet —
/// which is why it can be reasoned about without a device.
struct OnboardingWizardView: View {
    /// Where the wizard is.
    @State private var step: OnboardingPathPlan.Step
    /// The session shown on the pairing screen; `nil` until it is started.
    @State private var session: SelfPairingSession
    /// The pairing code typed into the device.
    @State private var typedCode = ""
    /// Evidence the router needs; the app fills this from the live link.
    @State private var evidence: DeviceTransportRouter.Evidence
    /// Files exported from the wizard (loopback profiles, exported profile).
    @State private var exportedFile: ExportedTextDocument?

    private let plan: OnboardingPathPlan
    /// What the installer already left on this phone, read once at first launch.
    private let handoff: OnboardingHandoff
    /// The app supplies this: it runs the sweep and feeds `.discovered` back.
    private let startPairing: () -> Void
    private let onFinish: () -> Void
    /// `nil` when the wizard was opened deliberately and has nowhere to skip to.
    private let onSkip: (() -> Void)?

    init(
        plan: OnboardingPathPlan = .current(),
        evidence: DeviceTransportRouter.Evidence = .none,
        handoff: OnboardingHandoff = .none,
        startPairing: @escaping () -> Void = {},
        onFinish: @escaping () -> Void = {},
        onSkip: (() -> Void)? = nil
    ) {
        self.plan = plan
        self.handoff = handoff
        self.startPairing = startPairing
        self.onFinish = onFinish
        self.onSkip = onSkip
        // A first launch that already holds both halves opens on the last screen:
        // the installer finished, and asking the user to pair again would imply
        // the pairing was lost.
        _step = State(initialValue: handoff.suggestedStep(for: plan))
        _session = State(initialValue: SelfPairingSession())
        _evidence = State(initialValue: evidence)
    }

    private var presentation: PairingCodePresentation? {
        session.presentation()
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ProgressView(value: plan.completedFraction(at: step))
                    .progressViewStyle(.linear)
                    .tint(.accentColor)
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    .accessibilityLabel("Setup progress")
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        header
                        content
                    }
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                footer
            }
            .background(SurfaceMaterials.canvas)
            .navigationTitle(step.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if let onSkip {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Skip for Now") { onSkip() }
                            .accessibilityIdentifier("onboarding.skip")
                    }
                }
            }
            .sheet(item: $exportedFile) { document in
                ShareSheet(items: [document.text])
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(plan.path.title)
                .font(.title2.weight(.bold))
            Text(plan.path.explanation)
                .font(.callout)
                .foregroundStyle(.secondary)
            if let blocked = plan.blockedExplanation {
                Label(blocked, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
            if let banner = handoff.banner {
                Label(banner, systemImage: "checkmark.seal")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("onboarding.handoff")
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch step {
        case .welcome:
            welcomeSection
        case .devicePath:
            devicePathSection
        case .selfPairing:
            selfPairingSection
        case .pairingFile:
            pairingFileSection
        case .certificateOnly:
            certificateOnlySection
        case .transport:
            transportSection
        case .account:
            accountSection
        case .transferServer:
            transferServerSection
        case .finish:
            finishSection
        }
    }

    private var welcomeSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("KagiStore merges the feeds you choose, signs with the identity you "
                + "control, and installs on this iPhone.")
                .font(.body)
            Label(
                "Nothing is uploaded: signing happens on the device.",
                systemImage: "shield")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var devicePathSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Set up in three steps")
                .font(.subheadline.weight(.semibold))
            let choices = OnboardingSetupChoice.available(for: plan)
            let recommended = OnboardingSetupChoice.recommended(for: plan)
            if choices.isEmpty {
                Text(plan.blockedExplanation ?? plan.path.explanation)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(choices) { choice in
                Button {
                    if let next = plan.steps.firstIndex(of: choice.leadsTo) {
                        step = plan.steps[next]
                    } else {
                        step = choice.leadsTo
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(choice.title)
                                .font(.subheadline.weight(.semibold))
                            if choice.kind == recommended {
                                Text("Recommended")
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 2)
                                    .background(Color.accentColor.opacity(0.16), in: Capsule())
                            }
                        }
                        Text(choice.explanation)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.leading)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(SurfaceMaterials.card, in: RoundedRectangle(cornerRadius: 14))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("onboarding.choice.\(choice.kind.rawValue)")
            }
        }
    }

    private var selfPairingSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Tap start, then read the six-digit code from the device and type it below "
                + "within two minutes.")
                .font(.callout)
            if let presentation {
                VStack(alignment: .leading, spacing: 6) {
                    Text(presentation.countdown)
                        .font(.system(.largeTitle, design: .rounded).weight(.bold))
                        .monospacedDigit()
                    Text(plan.codeCountdownText(presentation) ?? "")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ProgressView(value: presentation.progress)
                        .tint(.accentColor)
                }
            } else {
                Text(plan.codeCountdownText(nil) ?? "")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            TextField("Six digits", text: $typedCode)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .textFieldStyle(.roundedBorder)
                .onChange(of: typedCode) { _, newValue in
                    let digits = newValue.filter(\.isNumber)
                    if digits.count > SelfPairingSession.codeLength {
                        typedCode = String(digits.prefix(SelfPairingSession.codeLength))
                    } else if digits != newValue {
                        typedCode = digits
                    }
                }
            Button("Start the pairing sweep") {
                startPairing()
            }
            .buttonStyle(.bordered)
            Text(session.statusText)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var pairingFileSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Import the pairing record your computer produced for this device. "
                + "KagiStore keeps it for the rest of the first launch and reuses it for "
                + "renewals.")
                .font(.callout)
            Text("Supported files: .plist pairing records, exported by a signing tool that "
                + "was paired with this device.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var certificateOnlySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Without a pairing record, the first install goes through the local HTTPS "
                + "server: KagiStore publishes a manifest on this phone and opens it with the "
                + "device's own installer.")
                .font(.callout)
            Label(
                "The certificate-only route cannot install a freshly signed package; it "
                    + "installs the profile you already have.",
                systemImage: "info.circle")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var transportSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(transportPlan.summary)
                .font(.subheadline.weight(.semibold))
            ForEach(Array(transportPlan.ordered.enumerated()), id: \.offset) { index, route in
                Label("\(index + 1). \(route.title)", systemImage: index == 0 ? "checkmark.circle" : "arrow.right")
                    .font(.footnote)
            }
            if !transportPlan.refusals.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Not used, and why")
                        .font(.caption.weight(.semibold))
                    ForEach(Array(transportPlan.refusals.enumerated()), id: \.offset) { _, refusal in
                        Text("• \(refusal.title) — \(refusal.recovery)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Loopback files")
                    .font(.caption.weight(.semibold))
                ForEach(OnboardingPathPlan.loopbackFiles(), id: \.name) { file in
                    Button {
                        exportedFile = ExportedTextDocument(text: file.text, title: file.name)
                    } label: {
                        Label(file.name, systemImage: "square.and.arrow.up")
                            .font(.footnote)
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
    }

    private var accountSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(OnboardingPathPlan.AccountSetup.allCases, id: \.rawValue) { setup in
                VStack(alignment: .leading, spacing: 4) {
                    Text(setup.title)
                        .font(.subheadline.weight(.semibold))
                    Text(setup.summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(SurfaceMaterials.card, in: RoundedRectangle(cornerRadius: 14))
            }
        }
    }

    private var transferServerSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Drop a package from your computer's browser straight into the app. "
                + "The server listens on this phone's network and asks for the password you "
                + "set here.")
                .font(.callout)
            Text("Port \(LocalFileTransferServer().port) — HTTP upload and WebDAV, so Finder "
                + "can mount the same folder.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var finishSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Setup is complete", systemImage: "checkmark.circle")
                .font(.headline)
            Text("Add a source, or open the store with the feed KagiStore ships. Apps you "
                + "install appear under My Apps with an expiry badge.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private var transportPlan: DeviceTransportRouter.Decision {
        plan.transportPlan(evidence)
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Button("Back") {
                goBack()
            }
            .buttonStyle(.bordered)
            .disabled(step == plan.firstStep)

            Spacer()

            Button(step == plan.steps.last ? "Start using KagiStore" : "Continue") {
                advance()
            }
            .buttonStyle(.borderedProminent)
            .tint(.accentColor)
        }
        .padding(20)
        .background(.bar)
    }

    private func advance() {
        if step == .selfPairing, session.presentation() == nil {
            startPairing()
        }
        if let next = plan.step(after: step) {
            step = next
        } else {
            onFinish()
        }
    }

    private func goBack() {
        guard let index = plan.steps.firstIndex(of: step), index > 0 else { return }
        step = plan.steps[index - 1]
    }
}

/// A small text file handed to the share sheet.
struct ExportedTextDocument: Identifiable {
    let id = UUID()
    let text: String
    let title: String
}

extension DeviceTransportRouter.Evidence {
    /// No link, no bridge, no local server: the honest starting point.
    static var none: DeviceTransportRouter.Evidence {
        DeviceTransportRouter.Evidence(linkState: .disconnected)
    }
}
