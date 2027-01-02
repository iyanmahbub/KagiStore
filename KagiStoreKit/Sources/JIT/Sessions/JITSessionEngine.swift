//
//  JITSessionEngine.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Enabling just-in-time compilation for an app on a device without a Mac.
///
/// A JIT session is a debugger attach: the device is told to start the app under
/// a debugger, which flips the "allowed to map executable memory" bit for that
/// process. Which attach path works depends on the device — iOS 26/27 devices
/// with TXM need the newer one, older devices need the legacy pair — so the mode
/// is resolved against the device class *before* anything is attempted, and a
/// mode that cannot work is refused with the class that caused it.
///
/// The engine is a state machine over the attach, the relaunch after attach, the
/// multitask window it tracks, and the keep-alive that stops the debugger from
/// being reaped while a script runs.
public struct JITSessionEngine: Sendable, Equatable {
    /// The attach path to use.
    public enum Mode: String, Sendable, Equatable, CaseIterable, Codable {
        /// Pick the path from the device class.
        case auto
        /// The newer path, for TXM devices.
        case universal
        /// The legacy pair, for devices without TXM.
        case legacy
        /// macOS-on-iOS style attach, forarm64e devices running a Mac runtime.
        case maciOS
        /// The Geode attach, for devices where the standard pair is refused.
        case geode

        public var title: String {
            switch self {
            case .auto: return "Automatic"
            case .universal: return "Universal (TXM)"
            case .legacy: return "Legacy"
            case .maciOS: return "macOS on iOS"
            case .geode: return "Geode"
            }
        }
    }

    /// What the device is, as far as the attach is concerned.
    public enum DeviceClass: String, Sendable, Equatable, Codable, CaseIterable {
        /// Has TXM (iOS 26/27 and later).
        case txm
        /// ARM64e-era device without TXM.
        case arm64e
        /// Anything older.
        case legacy
        /// The class could not be determined from what the device answered.
        case unknown

        public var title: String {
            switch self {
            case .txm: return "TXM device"
            case .arm64e: return "ARM64e device"
            case .legacy: return "Legacy device"
            case .unknown: return "Unknown device"
            }
        }
    }

    public enum Failure: Error, LocalizedError, Sendable, Equatable {
        /// The chosen mode cannot work on this device.
        case unsupportedMode(mode: Mode, device: DeviceClass)
        /// Nothing answered the attach in time.
        case attachTimedOut
        /// The device refused the debugger.
        case debuggerRefused(String)
        /// No process to attach to.
        case appNotRunning
        /// The keep-alive was not renewed inside its window.
        case keepAliveExpired
        /// A script was rejected before it ran.
        case scriptRejected(String)

        public var title: String {
            switch self {
            case .unsupportedMode(let mode, let device):
                return "\(mode.title) does not work on a \(device.title.lowercased())"
            case .attachTimedOut: return "The attach timed out"
            case .debuggerRefused(let reason): return "The device refused the debugger: \(reason)"
            case .appNotRunning: return "The app is not running"
            case .keepAliveExpired: return "The JIT session went stale"
            case .scriptRejected(let reason): return "The script was rejected: \(reason)"
            }
        }

        public var errorDescription: String? { title }

        public var recovery: String {
            switch self {
            case .unsupportedMode(_, let device):
                return device == .txm
                    ? "Choose Universal or Automatic for a TXM device."
                    : "Choose Legacy, macOS on iOS or Geode for this device."
            case .attachTimedOut:
                return "Bring the app to the foreground, keep the screen awake, and retry."
            case .debuggerRefused:
                return "Reconnect the pairing record and start the app from KagiStore."
            case .appNotRunning:
                return "Launch the app once, then enable JIT."
            case .keepAliveExpired:
                return "Keep KagiStore in the foreground or renew the session sooner."
            case .scriptRejected:
                return "Scripts must be .js files and at most 64 KB."
            }
        }
    }

    /// Where the session is.
    public enum Phase: Sendable, Equatable {
        case idle
        /// The mode was resolved and the attach is being prepared.
        case preparing(mode: Mode, device: DeviceClass)
        /// The attach was sent and nothing has answered yet.
        case attaching(mode: Mode)
        /// The debugger is attached; the app is being relaunched under it.
        case attached(pid: Int32)
        /// The app is running with JIT enabled.
        case running(pid: Int32)
        /// A failed attach may be retried with another mode; the session is not lost.
        case failed(Failure)
        case cancelled

        public var isActive: Bool {
            switch self {
            case .attached, .running: return true
            case .idle, .preparing, .attaching, .failed, .cancelled: return false
            }
        }

        public var pid: Int32? {
            switch self {
            case .attached(let pid), .running(let pid): return pid
            case .idle, .preparing, .attaching, .failed, .cancelled: return nil
            }
        }
    }

    /// Something that happened to the session.
    public enum Event: Sendable, Equatable {
        case prepare(mode: Mode, device: DeviceClass)
        case attachStarted
        case attached(pid: Int32)
        case running(pid: Int32)
        case debuggerRefused(String)
        case appExited(pid: Int32)
        case keepAliveRenewed(at: Date)
        case tick(Date)
        case cancel
    }

    public private(set) var phase: Phase = .idle
    /// How long an attach may take before it is called a timeout.
    public let attachTimeout: TimeInterval
    /// How often the keep-alive must be renewed while the session is active.
    public let keepAliveInterval: TimeInterval
    /// Processes this session is tracking, so a multitask window can be counted.
    public private(set) var trackedProcesses: [Int32: String] = [:]
    /// Registered `.js` scripts, by name.
    public private(set) var scripts: [String] = []
    public private(set) var keepAliveRenewedAt: Date?

    /// The most scripts one registry holds.
    public static let maximumScripts = 32
    /// The largest script this build accepts.
    public static let maximumScriptBytes = 64 * 1_024

    public init(attachTimeout: TimeInterval = 20, keepAliveInterval: TimeInterval = 45) {
        self.attachTimeout = max(1, attachTimeout)
        self.keepAliveInterval = max(1, keepAliveInterval)
    }

    /// Resolves a requested mode against the device. `nil` when the pair cannot
    /// work, which the caller reports as `unsupportedMode`.
    public static func resolve(mode: Mode, device: DeviceClass) -> Mode? {
        switch (mode, device) {
        case (.auto, .txm): return .universal
        case (.auto, .arm64e): return .legacy
        case (.auto, .legacy): return .legacy
        case (.auto, .unknown): return nil
        case (.universal, .txm), (.universal, .arm64e), (.universal, .legacy): return .universal
        case (.universal, .unknown): return nil
        case (.legacy, .txm): return nil
        case (.legacy, _): return .legacy
        case (.maciOS, .txm): return nil
        case (.maciOS, _): return .maciOS
        case (.geode, .txm): return nil
        case (.geode, _): return .geode
        }
    }

    /// Registers a `.js` script, refusing anything that is not one.
    public mutating func registerScript(name: String, bytes: Int) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasSuffix(".js"), trimmed.count <= 128 else {
            throw Failure.scriptRejected("\(name) is not a .js script")
        }
        guard bytes > 0, bytes <= Self.maximumScriptBytes else {
            throw Failure.scriptRejected(
                "\(name) is \(bytes) bytes; the limit is "
                    + "\(Self.maximumScriptBytes)")
        }
        guard !scripts.contains(trimmed) else { return }
        guard scripts.count < Self.maximumScripts else {
            throw Failure.scriptRejected("the registry is full")
        }
        scripts.append(trimmed)
    }

    /// Applies one event. Events that do not belong to the phase are ignored, so a
    /// late callback cannot revive a cancelled session.
    public mutating func reduce(_ event: Event, now: Date = Date()) {
        switch event {
        case .cancel:
            phase = .cancelled
            trackedProcesses.removeAll()
            keepAliveRenewedAt = nil

        case .prepare(let mode, let device):
            let mayStart: Bool
            switch phase {
            case .idle:
                mayStart = true
            case .failed:
                mayStart = canRetryWithAnotherMode
            case .preparing, .attaching, .attached, .running, .cancelled:
                mayStart = false
            }
            guard mayStart else { return }
            guard let resolved = Self.resolve(mode: mode, device: device) else {
                phase = .failed(.unsupportedMode(mode: mode, device: device))
                return
            }
            phase = .preparing(mode: resolved, device: device)

        case .attachStarted:
            guard case .preparing(let mode, _) = phase else { return }
            phase = .attaching(mode: mode)
            // The timeout is measured from here, so a silent device is reported
            // instead of leaving the row spinning forever.
            keepAliveRenewedAt = now

        case .attached(let pid):
            guard case .attaching = phase else { return }
            phase = .attached(pid: pid)
            trackedProcesses[pid] = trackedProcesses[pid] ?? "app"
            keepAliveRenewedAt = now

        case .running(let pid):
            guard case .attached(let attached) = phase, attached == pid else { return }
            phase = .running(pid: pid)
            keepAliveRenewedAt = now

        case .debuggerRefused(let reason):
            guard phase.isActive || isAttaching else { return }
            phase = .failed(.debuggerRefused(reason))
            trackedProcesses.removeAll()
            keepAliveRenewedAt = nil

        case .appExited(let pid):
            trackedProcesses.removeValue(forKey: pid)
            if phase.pid == pid {
                phase = .failed(.appNotRunning)
                keepAliveRenewedAt = nil
            }

        case .keepAliveRenewed(let instant):
            guard phase.isActive || isAttaching else { return }
            keepAliveRenewedAt = instant

        case .tick(let instant):
            switch phase {
            case .attaching:
                guard let started = keepAliveRenewedAt else {
                    // No start recorded: nothing to time out against.
                    return
                }
                if instant.timeIntervalSince(started) > attachTimeout {
                    phase = .failed(.attachTimedOut)
                }
            case .attached, .running:
                guard let renewed = keepAliveRenewedAt else { return }
                if instant.timeIntervalSince(renewed) > keepAliveInterval {
                    phase = .failed(.keepAliveExpired)
                }
            case .idle, .preparing, .failed, .cancelled:
                return
            }
        }
    }

    private var isAttaching: Bool {
        if case .attaching = phase { return true }
        return false
    }

    /// Whether the session can still be retried with another mode.
    public var canRetryWithAnotherMode: Bool {
        guard case .failed(let failure) = phase else { return false }
        switch failure {
        case .unsupportedMode, .attachTimedOut, .debuggerRefused: return true
        case .appNotRunning, .keepAliveExpired, .scriptRejected: return false
        }
    }

    /// A one-line status for the row that starts the session.
    public var statusText: String {
        switch phase {
        case .idle: return "JIT is off"
        case .preparing(let mode, let device): return "Preparing \(mode.title) for \(device.title)"
        case .attaching(let mode): return "Attaching with \(mode.title)"
        case .attached: return "Debugger attached; relaunching the app"
        case .running(let pid): return "JIT enabled (pid \(pid))"
        case .failed(let failure): return failure.title
        case .cancelled: return "JIT session cancelled"
        }
    }
}
