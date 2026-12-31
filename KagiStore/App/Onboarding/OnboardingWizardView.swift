//
//  OnboardingWizardView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import KagiStoreKit
import SwiftUI
import UniformTypeIdentifiers

private extension UTType {
    /// Pairing records are binary/XML property lists with a dedicated extension.
    static let mobileDevicePairing =
        UTType(
            filenameExtension: "mobiledevicepairing",
            conformingTo: .propertyList
        ) ?? .propertyList
}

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
    /// Evidence the router needs; the app fills this from the live link.
    @State private var evidence: DeviceTransportRouter.Evidence
    /// Files exported from the wizard (loopback profiles, exported profile).
    @State private var exportedFile: ExportedTextDocument?
    /// Pairing credentials are owned by the app composition root and shared with Settings.
    @EnvironmentObject private var pairingStore: PairingStore
    @State private var showingPairingImporter = false
    @State private var pairingImportMessage: String?
    /// The last visited step survives an app termination during first setup.
    @AppStorage("onboarding.current-step") private var persistedStepRawValue = ""

    private let plan: OnboardingPathPlan
    /// What the installer already left on this phone, read once at first launch.
    private let handoff: OnboardingHandoff
    private let onFinish: () -> Void
    /// `nil` when the wizard was opened deliberately and has nowhere to skip to.
    private let onSkip: (() -> Void)?

    init(
        plan: OnboardingPathPlan = .current(),
        evidence: DeviceTransportRouter.Evidence = .none,
        handoff: OnboardingHandoff = .none,
        onFinish: @escaping () -> Void = {},
        onSkip: (() -> Void)? = nil
    ) {
        self.plan = plan
        self.handoff = handoff
        self.onFinish = onFinish
        self.onSkip = onSkip
        // A first launch that already holds both halves opens on the last screen:
        // the installer finished, and asking the user to pair again would imply
        // the pairing was lost.
        _step = State(initialValue: handoff.suggestedStep(for: plan))
        _evidence = State(initialValue: evidence)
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
            .fileImporter(
                isPresented: $showingPairingImporter,
                allowedContentTypes: [.propertyList, .mobileDevicePairing],
                allowsMultipleSelection: false
            ) { result in
                handlePairingImport(result)
            }
            .confirmationDialog(
                "Replace the stored pairing record?",
                isPresented: Binding(
                    get: { pairingStore.pendingReplacement != nil },
                    set: { if !$0 { pairingStore.cancelReplacement() } }
                ),
                titleVisibility: .visible
            ) {
                Button("Replace Stored Record", role: .destructive) {
                    pairingStore.confirmReplacement()
                    pairingImportMessage =
                        pairingStore.errorMessage
                        ?? "The pairing record was replaced. No live device session was created."
                }
                Button("Keep Existing Record", role: .cancel) {
                    pairingStore.cancelReplacement()
                    pairingImportMessage = "The existing pairing record was kept."
                }
            } message: {
                Text("A different credential for this device is already stored. Replace it only if you trust the selected file.")
            }
            .task {
                await pairingStore.reload()
            }
            .onAppear {
                step = plan.resumedStep(
                    savedRawValue: persistedStepRawValue,
                    fallback: step)
            }
            .onChange(of: step) { _, nextStep in
                persistedStepRawValue = nextStep.rawValue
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
                Label(banner, systemImage: "info.circle")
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

    private func handlePairingImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else {
                pairingImportMessage = "No pairing file was selected."
                return
            }
            pairingStore.importFrom(url)
            if pairingStore.pendingReplacement != nil {
                pairingImportMessage = "A different pairing credential for this device is already stored. Confirm whether to replace it."
            } else if let error = pairingStore.errorMessage {
                pairingImportMessage = error
            } else {
                pairingImportMessage = "Pairing record validated and stored. It does not create a live device session in this build."
            }
        case .failure(let error):
            let nsError = error as NSError
            guard nsError.code != NSUserCancelledError else { return }
            pairingImportMessage = "The pairing file could not be selected. Try again."
        }
    }

    private var welcomeSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(
                "KagiStore brings your app sources and library together, can sign packages "
                    + "with an identity you control, and offers the installation handoffs supported by this build."
            )
            .font(.body)
            Label(
                "Nothing is uploaded: signing happens on the device.",
                systemImage: "shield"
            )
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
        VStack(alignment: .leading, spacing: 14) {
            Label(
                "Automatic self-pairing is not connected in this build yet.",
                systemImage: "info.circle"
            )
            .font(.callout)
            .foregroundStyle(.secondary)

            Text(
                "You can import a pairing record created by a supported desktop utility, "
                    + "but this build only validates and stores it. Direct device operations are not available. "
                    + "You can also import a developer certificate you already own."
            )
            .font(.footnote)
            .foregroundStyle(.secondary)

            Button("Import a pairing record") {
                step = .pairingFile
            }
            .buttonStyle(.bordered)

            Button("Use a signing certificate") {
                step = .certificateOnly
            }
            .buttonStyle(.bordered)
        }
    }

    private var pairingFileSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(
                "Choose the pairing record created for this device by a supported desktop utility. "
                    + "KagiStore validates the record and stores its credential in the device-only Keychain."
            )
            .font(.callout)
            Text(
                "Importing a record does not authenticate a live session, enable app listing or installation, "
                    + "or make certificate renewal available in this build."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            Button {
                showingPairingImporter = true
            } label: {
                Label("Choose Pairing File", systemImage: "doc.badge.plus")
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("onboarding.pairing-import")
            if !pairingStore.records.isEmpty {
                Label(
                    "\(pairingStore.records.count) pairing record(s) stored; none is an active connection.",
                    systemImage: "checkmark.shield"
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("onboarding.pairing-stored")
            }
            if let message = pairingImportMessage ?? pairingStore.errorMessage {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(pairingStore.errorMessage == nil ? Color.secondary : Color.orange)
                    .accessibilityIdentifier("onboarding.pairing-import-result")
            }
        }
    }

    private var certificateOnlySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(
                "Certificate-only setup is available after KagiStore is already installed. "
                    + "It lets you import and validate a provisioning profile and signing identity you already own; "
                    + "it does not bootstrap the app or create a device connection."
            )
            .font(.callout)
            Label(
                "The local HTTPS server is an optional post-install handoff. It is not a first-install route, "
                    + "and this mode does not issue certificates or profiles.",
                systemImage: "info.circle"
            )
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
                Text("Local diagnostic profile templates")
                    .font(.caption.weight(.semibold))
                Text(
                    "These files do not connect to another device or enable app installation. Live device transport is not connected in this build."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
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
            Text(
                "After KagiStore is installed, upload a package from a computer's browser "
                    + "to this iPhone. The server listens on this phone's network and asks for the "
                    + "password you set here."
            )
            .font(.callout)
            Text(
                "Port \(LocalFileTransferServer().port) — HTTP upload and WebDAV, so Finder "
                    + "can mount the same folder."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private var finishSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("KagiStore is ready to use", systemImage: "checkmark.circle")
                .font(.headline)
            Text(
                "Add a source or browse the bundled feed. Apps installed through a supported "
                    + "handoff appear in Library with their available lifecycle information. Direct device "
                    + "installation remains unavailable until a live transport is integrated."
            )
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
        if let next = plan.step(after: step) {
            step = next
        } else {
            persistedStepRawValue = ""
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
