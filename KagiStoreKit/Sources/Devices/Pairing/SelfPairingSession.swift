//
//  SelfPairingSession.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Pairing a device with the phone in your hand.
///
/// A host-paired device shows a six-digit code and waits for the other side to
/// type it. Nothing about that conversation is a socket in this type: it is the
/// state machine a screen and a Live Activity both read, so a code that expired
/// while the app was backgrounded, a device that refused, or a code typed with a
/// space in it each produce one typed answer instead of a spinner that never
/// resolves.
///
/// Discovery is the unicast sweep from `SubnetSweep`: the same package that
/// cannot carry multicast from a hotspot to the Wi-Fi beside it can still reach
/// each address directly, and that plan is what `planSweep` stores here.
public struct SelfPairingSession: Sendable, Equatable {
    /// The DNS-SD service the remote-pairing daemon advertises.
    public static let serviceType = "_remotepairing._tcp"
    /// How long a displayed code is accepted for.
    public static let codeLifetime: TimeInterval = 120
    /// Digits in the pairing code.
    public static let codeLength = 6

    /// Where the session is.
    public enum Phase: Sendable, Equatable {
        /// Nothing has started.
        case idle
        /// Addresses are being asked; no device has answered yet.
        case searching(targets: Int)
        /// A device answered and is waiting for the code.
        case awaitingCode(udid: String)
        /// A code was typed; the device has not answered it yet.
        case verifying(udid: String)
        /// The device accepted the code.
        case paired(udid: String)
        /// The session stopped with a reason.
        case failed(Failure)
        /// The user stopped it.
        case cancelled

        public var isTerminal: Bool {
            switch self {
            case .paired, .failed, .cancelled: return true
            case .idle, .searching, .awaitingCode, .verifying: return false
            }
        }
    }

    /// Why a session stopped.
    public enum Failure: Sendable, Equatable {
        /// The sweep could not be planned.
        case sweepRefused(SubnetSweep.Refusal)
        /// The code was not six digits.
        case malformedCode(String)
        /// The code was typed after it expired.
        case codeExpired
        /// The device rejected the code or the session.
        case deviceRejected(String)
        /// The device did not answer in time.
        case timedOut
        /// No authenticated transport exists to pair over.
        case transportUnavailable
        /// The pairing record could not be stored.
        case notPersisted(String)

        public var title: String {
            switch self {
            case .sweepRefused(let refusal): return refusal.title
            case .malformedCode:
                return "The pairing code is not \(SelfPairingSession.codeLength) digits"
            case .codeExpired: return "The pairing code expired"
            case .deviceRejected(let reason): return "The device refused: \(reason)"
            case .timedOut: return "The device did not answer"
            case .transportUnavailable: return "No device transport is available"
            case .notPersisted: return "The pairing record could not be saved"
            }
        }

        public var recovery: String {
            switch self {
            case .sweepRefused(let refusal): return refusal.recovery
            case .malformedCode:
                return "Type the six digits the device shows, without spaces."
            case .codeExpired:
                return "Ask the device for a new code; they expire after two minutes."
            case .deviceRejected:
                return "Unlock the device, open Settings, and start pairing again."
            case .timedOut:
                return "Keep the device awake and on the same network, then retry."
            case .transportUnavailable:
                return
                    "No live device transport is connected in this build. Importing a record only stores it; wait for transport support before trying device operations."
            case .notPersisted:
                return "Free some space and pair again; the session was not saved."
            }
        }
    }

    /// Something that happened to the session.
    public enum Event: Sendable, Equatable {
        /// The sweep found a device that advertises remote pairing.
        case discovered(udid: String)
        /// The code the user typed.
        case codeEntered(String)
        /// The device accepted the code.
        case codeAccepted(udid: String)
        /// The device refused, with its own reason.
        case deviceRejected(String)
        /// The link failed below this layer.
        case linkFailed(DeviceLinkError)
        /// A clock tick, so expiry is decided by time rather than by a timer.
        case tick(Date)
        /// The record was stored.
        case recordPersisted(udid: String)
        /// The user stopped the session.
        case cancel
    }

    public private(set) var phase: Phase = .idle
    /// The four-step flow this session is walking (`identify`, `exchange`,
    /// `verify`, `persist`).
    public private(set) var coordinator = SelfPairingCoordinator()
    /// When the displayed code was issued, used for expiry.
    public private(set) var codeIssuedAt: Date?
    /// The code as entered, kept only until the device answers.
    public private(set) var pendingCode: String?
    public let lifetime: TimeInterval

    public init(lifetime: TimeInterval = SelfPairingSession.codeLifetime) {
        self.lifetime = max(1, lifetime)
    }

    /// A pairing code is exactly six ASCII digits. Leading zeros are allowed —
    /// the code is a digit string, not a number.
    public static func isWellFormedCode(_ text: String) -> Bool {
        guard text.count == codeLength else { return false }
        return text.allSatisfy { $0.isASCII && $0.isNumber }
    }

    /// Plans the sweep that starts discovery.
    ///
    /// The plan is returned as-is so the screen can say what is being asked and
    /// what was left out; the session remembers how many addresses it covers.
    public mutating func planSweep(
        localAddress: String,
        prefixLength: Int,
        excluding: [String] = [],
        limit: Int = SubnetSweep.defaultLimit
    ) -> SubnetSweep.Decision {
        let decision = SubnetSweep.decide(
            address: localAddress, prefixLength: prefixLength, excluding: excluding,
            limit: limit, serviceType: Self.serviceType)
        switch decision {
        case .sweep(let plan):
            phase = .searching(targets: plan.targets.count)
        case .refuse(let refusal):
            phase = .failed(.sweepRefused(refusal))
        }
        return decision
    }

    /// Applies one event. Events that do not belong to the current phase are
    /// ignored: a late tap must not restart a finished session.
    public mutating func reduce(_ event: Event, now: Date = Date()) {
        switch phase {
        case .failed, .cancelled:
            // A stopped session only records a cancellation; everything else is
            // a stale event from a screen that has not been torn down. `.paired`
            // is deliberately not in this list: it still has to accept the
            // `recordPersisted` event that completes the flow.
            guard event == .cancel else { return }
        case .idle, .searching, .awaitingCode, .verifying, .paired:
            break
        }
        switch event {
        case .cancel:
            phase = .cancelled
            pendingCode = nil
            codeIssuedAt = nil

        case .discovered(let udid):
            guard case .searching = phase else { return }
            try? coordinator.complete(.identify)
            phase = .awaitingCode(udid: udid)
            codeIssuedAt = now
            pendingCode = nil

        case .codeEntered(let text):
            guard case .awaitingCode(let udid) = phase else { return }
            guard Self.isWellFormedCode(text) else {
                phase = .failed(.malformedCode(text))
                return
            }
            guard let issued = codeIssuedAt, now.timeIntervalSince(issued) < lifetime else {
                phase = .failed(.codeExpired)
                return
            }
            pendingCode = text
            try? coordinator.complete(.exchange)
            phase = .verifying(udid: udid)

        case .codeAccepted(let udid):
            // An acknowledgement is meaningful only for the exact device whose
            // code was entered. A stale or cross-device response must not pair a
            // different record merely because the session is in `verifying`.
            guard case .verifying(let expectedUDID) = phase,
                expectedUDID.caseInsensitiveCompare(udid) == .orderedSame,
                pendingCode != nil
            else { return }
            guard let issued = codeIssuedAt,
                now.timeIntervalSince(issued) < lifetime
            else {
                phase = .failed(.codeExpired)
                pendingCode = nil
                return
            }
            try? coordinator.complete(.verify)
            phase = .paired(udid: expectedUDID)
            pendingCode = nil

        case .deviceRejected(let reason):
            guard acceptsTransportEvents else { return }
            phase = .failed(.deviceRejected(reason))
            pendingCode = nil

        case .linkFailed(let error):
            guard acceptsTransportEvents else { return }
            phase = .failed(Self.failure(for: error))
            pendingCode = nil

        case .tick(let instant):
            guard let issued = codeIssuedAt else { return }
            switch phase {
            case .awaitingCode, .verifying:
                if instant.timeIntervalSince(issued) >= lifetime {
                    phase = .failed(.codeExpired)
                    pendingCode = nil
                }
            case .idle, .searching, .paired, .failed, .cancelled:
                return
            }

        case .recordPersisted(let udid):
            guard case .paired(let pairedUDID) = phase, pairedUDID == udid else { return }
            try? coordinator.complete(.persist)
        }
    }

    /// Transport errors can end an active attempt, but a late callback must not
    /// rewrite an idle, paired, failed, or cancelled session.
    private var acceptsTransportEvents: Bool {
        switch phase {
        case .searching, .awaitingCode, .verifying:
            return true
        case .idle, .paired, .failed, .cancelled:
            return false
        }
    }

    /// The typed failure for a transport error, so the screen never shows a raw
    /// link error in place of a pairing answer.
    public static func failure(for error: DeviceLinkError) -> Failure {
        switch error {
        case .deviceRejected(let reason): return .deviceRejected(reason)
        case .timedOut: return .timedOut
        case .cancelled: return .timedOut
        case .transportUnavailable, .pairingRequired, .stalePairing, .unauthenticated,
            .unsupportedCapability:
            return .transportUnavailable
        }
    }

    /// Seconds left for the displayed code, `nil` when no code is pending.
    public func remainingCodeTime(at now: Date) -> TimeInterval? {
        guard let issued = codeIssuedAt, !phase.isTerminal else { return nil }
        return max(0, lifetime - now.timeIntervalSince(issued))
    }

    /// What a Live Activity or the Dynamic Island shows, or `nil` when there is
    /// nothing to show.
    public func presentation(at now: Date = Date()) -> PairingCodePresentation? {
        guard case .awaitingCode(let udid) = phase, let issued = codeIssuedAt else {
            return nil
        }
        let remaining = max(0, lifetime - now.timeIntervalSince(issued))
        return PairingCodePresentation(
            title: "Pairing code needed",
            subtitle: "Type the six digits shown on your device",
            udid: udid,
            serviceType: Self.serviceType,
            issuedAt: issued,
            expiresAt: issued.addingTimeInterval(lifetime),
            remaining: remaining,
            progress: 1 - remaining / lifetime)
    }

    /// A one-line status for the row that starts the session.
    public var statusText: String {
        switch phase {
        case .idle: return "Ready to pair"
        case .searching(let targets): return "Asking \(targets) addresses for \(Self.serviceType)"
        case .awaitingCode: return "Waiting for the six-digit code"
        case .verifying: return "Checking the code with the device"
        case .paired(let udid): return "Paired with \(udid.uppercased())"
        case .failed(let failure): return failure.title
        case .cancelled: return "Pairing cancelled"
        }
    }
}

/// The values a Live Activity renders for a pending pairing code.
///
/// Plain strings and dates on purpose: an ActivityKit content state is built
/// from them in the widget extension, and this type stays testable without one.
public struct PairingCodePresentation: Sendable, Equatable {
    public let title: String
    public let subtitle: String
    public let udid: String
    public let serviceType: String
    public let issuedAt: Date
    public let expiresAt: Date
    /// Seconds left when the presentation was made.
    public let remaining: TimeInterval
    /// `0...1`, how much of the window is gone.
    public let progress: Double

    /// A short countdown, `1:38`.
    public var countdown: String {
        let seconds = Int(remaining.rounded(.up))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    /// A link that opens the pairing screen for this device.
    public var deepLink: String {
        "kagistore://pair?udid=\(udid.lowercased())"
    }

    /// Whether the code window has closed.
    public func hasExpired(at now: Date) -> Bool {
        now >= expiresAt
    }
}
