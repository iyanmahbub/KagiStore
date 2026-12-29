//
//  OneViewInstallModel.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import KagiStoreKit

/// Transfer maths for the install sheet: bytes, speed, and the time left.
///
/// Named for the sheet rather than `InstallProgress`, which the kit already
/// defines as the stage-and-fraction type the queue publishes: two different
/// meanings, and only one of them can own the name.
///
/// Speed is a moving average over the last few samples rather than
/// `bytes / total elapsed`, because a download that stalls for ten seconds and
/// then resumes should not keep claiming the average it had while moving.
struct OneViewTransferProgress: Equatable {
    /// One reading of the counter, taken on the caller's clock.
    struct ByteSample: Equatable, Sendable {
        let at: TimeInterval
        let bytes: Int64
    }

    /// The most samples kept for the moving average.
    static let sampleWindow = 6

    let totalBytes: Int64
    private(set) var copiedBytes: Int64
    private(set) var samples: [ByteSample]

    init(totalBytes: Int64, copiedBytes: Int64 = 0) {
        self.totalBytes = max(0, totalBytes)
        self.copiedBytes = min(max(0, copiedBytes), max(0, totalBytes))
        self.samples = []
    }

    /// `0...1`.
    var fraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1, max(0, Double(copiedBytes) / Double(totalBytes)))
    }

    var percentText: String {
        totalBytes > 0 ? "\(Int((fraction * 100).rounded()))%" : "—"
    }

    /// Records progress at an instant on the caller's clock.
    mutating func record(copiedBytes bytes: Int64, at instant: TimeInterval) {
        copiedBytes = min(max(0, bytes), totalBytes)
        samples.append(ByteSample(at: instant, bytes: copiedBytes))
        if samples.count > Self.sampleWindow {
            samples.removeFirst(samples.count - Self.sampleWindow)
        }
    }

    /// Bytes per second since the transfer last started moving; `nil` with
    /// fewer than two samples or no elapsed time.
    ///
    /// The average is taken from the last resume, not from the whole window: a
    /// download that stalled for twenty seconds and then moved again should
    /// report the speed it has *now*, and a download that is stalled should
    /// report zero rather than an average it can no longer sustain.
    var bytesPerSecond: Double? {
        guard samples.count >= 2, let last = samples.last else { return nil }
        // Walk back to the last instant the byte count did not move: that is
        // where the current run began.
        var anchor = samples.count - 1
        while anchor > 0 {
            if samples[anchor].bytes <= samples[anchor - 1].bytes { break }
            anchor -= 1
        }
        let elapsed = last.at - samples[anchor].at
        let moved = last.bytes - samples[anchor].bytes
        guard elapsed > 0 else { return moved > 0 ? nil : 0 }
        guard moved > 0 else { return 0 }
        return Double(moved) / elapsed
    }

    /// Seconds left at the current speed; `nil` when the speed is unknown or
    /// has stalled.
    var remainingSeconds: Double? {
        guard let rate = bytesPerSecond, rate > 0 else { return nil }
        return Double(totalBytes - copiedBytes) / rate
    }

    /// `12.4 MB/s`, or an em dash when nothing has moved yet.
    var speedText: String {
        guard let rate = bytesPerSecond, rate > 0 else { return "—" }
        return ByteCountFormatter.string(fromByteCount: Int64(rate), countStyle: .file) + "/s"
    }

    /// `About 1 min left`, `About 3 s left`, or `Estimating…`.
    var etaText: String {
        guard let remaining = remainingSeconds else {
            return bytesPerSecond == nil ? "Estimating…" : "Waiting"
        }
        if remaining < 1 { return "Almost done" }
        if remaining < 60 { return "About \(Int(remaining.rounded())) s left" }
        let minutes = Int((remaining / 60).rounded(.up))
        return "About \(minutes) min left"
    }
}

/// Everything the OneView install sheet shows before it signs anything.
///
/// The sheet is one screen, but five separate decisions: what the package will
/// look like after customisation, which tweaks will be injected, whether the
/// escape scan refuses it, whether to hand it to a container instead of
/// installing, and whether a sign-in handoff is offered. Each is produced by
/// the engine that owns it; this type only carries the answers.
struct InstallPreview: Equatable {
    /// What the user asked for.
    struct Request: Equatable {
        var customization = IPACustomization()
        var tweakVault = TweakVault()
        var escapePolicy = EscapeScanGate.Policy.warn
        var sendToLiveContainer = false

        init() {}
    }

    let request: Request
    /// Nil when the package needs no changes.
    let customizationPlan: IPACustomizationPlan?
    /// Nil when the customization sheet was invalid; the reason is in `problems`.
    let tweakPlan: TweakInjectionPlan
    let escapeDecision: EscapeScanGate.Decision
    let problems: [String]

    /// Whether the sheet can offer an install button at all.
    var canInstall: Bool {
        problems.isEmpty && escapeDecision.canInstall
    }

    /// The one-line summary of what will change.
    var customizationSummary: String {
        guard let plan = customizationPlan else { return "No changes" }
        if plan.rewritesIdentifiers {
            return "Clone: \(plan.signedBundleIdentifier) — \(plan.edits.count) plist value(s)"
        }
        return "\(plan.edits.count) plist value(s) — exports as \(plan.exportFileName)"
    }

    /// Tweak summary: what will be injected and what is missing.
    var tweakSummary: String {
        var parts: [String] = []
        if !tweakPlan.steps.isEmpty {
            parts.append(
                "\(tweakPlan.steps.count) payload(s): "
                    + tweakPlan.steps.map(\.name).joined(separator: ", "))
        }
        if !tweakPlan.problems.isEmpty {
            parts.append(tweakPlan.problems.map(\.message).joined(separator: " "))
        }
        return parts.isEmpty ? "No tweaks selected" : parts.joined(separator: " · ")
    }

    /// Whether the escape scan still allows a queued, unattended install.
    var requiresConfirmation: Bool {
        EscapeScanGate.blocksUnattendedInstall(escapeDecision)
    }

    /// Builds the preview, collecting refusals instead of throwing so the sheet
    /// can show every problem at once.
    static func make(
        request: Request,
        facts: IPASourceFacts,
        escapeReports: [EscapeBinaryReport] = [],
        entitlements: [String: Any] = [:]
    ) -> InstallPreview {
        var problems: [String] = []
        var plan: IPACustomizationPlan?
        if !request.customization.isEmpty {
            do {
                plan = try IPACustomizationPlan.make(
                    customization: request.customization, facts: facts)
            } catch {
                problems.append(
                    (error as? IPACustomizationPlan.Failure)?.errorDescription ?? "\(error)")
            }
        }
        let tweakPlan = TweakInjectionPlanner.plan(vault: request.tweakVault)
        let decision = EscapeScanGate.decide(
            reports: escapeReports, entitlements: entitlements, policy: request.escapePolicy)
        if !tweakPlan.isReady {
            problems.append(contentsOf: tweakPlan.problems.map(\.message))
        }
        return InstallPreview(
            request: request,
            customizationPlan: plan,
            tweakPlan: tweakPlan,
            escapeDecision: decision,
            problems: problems)
    }
}

/// The destinations that are offered next to "Install on this iPhone".
enum InstallAlternative: Equatable {
    /// Hand the finished archive to an installed container app.
    case liveContainer(LiveContainerBridge.Handoff)
    /// Prepare a sign-in handoff for another signing app.
    case signInHandoff(SignInCourierHandoff)
}

/// Builds the alternative destinations for a finished archive.
enum InstallAlternatives {
    /// Container handoffs for whichever variants are installed.
    static func containerHandoff(
        archiveURL: URL, installedSchemes: [String]
    ) -> Result<LiveContainerBridge.Handoff, LiveContainerBridge.Failure> {
        do {
            return .success(
                try LiveContainerBridge().handoff(
                    archiveURL: archiveURL, installedSchemes: installedSchemes))
        } catch let failure as LiveContainerBridge.Failure {
            return .failure(failure)
        } catch {
            return .failure(.handoffURLUnavailable)
        }
    }

    /// A handoff that carries only what may leave the app: the certificate
    /// fingerprint and the profile UUID.
    static func signInHandoff(
        target: SignInCourierHandoff.Target,
        certificateFingerprint: String?,
        profileUUID: String?,
        now: Date
    ) -> SignInCourierHandoff? {
        var entries: [SignInCourierHandoff.Entry] = []
        if let fingerprint = certificateFingerprint, !fingerprint.isEmpty {
            entries.append(.init(kind: .certificateFingerprint, value: fingerprint))
        }
        if let uuid = profileUUID, !uuid.isEmpty {
            entries.append(.init(kind: .profileUUID, value: uuid))
        }
        guard !entries.isEmpty else { return nil }
        let handoff = SignInCourierHandoff(target: target, entries: entries, createdAt: now)
        return (try? handoff.validate(at: now)) == nil ? nil : handoff
    }
}
