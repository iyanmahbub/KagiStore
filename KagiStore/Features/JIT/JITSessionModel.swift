//
//  JITSessionModel.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Combine
import Foundation
import KagiStoreKit

/// The My Apps "Enable JIT" row.
///
/// `JITSessionEngine` is the state machine; this type is the presenter around
/// it: it holds the picker's selection, ticks the engine so a silent attach is
/// reported as a timeout, and turns the engine's phase into the strings a row
/// shows. Every transition still goes through `reduce`, so the UI cannot invent
/// a "running" state the engine never reached.
@MainActor
final class JITSessionModel: ObservableObject {
    /// How the engine is talked to; the app injects transport, the model does not.
    typealias EventSink = (JITSessionEngine.Event) -> Void

    /// The engine's phase, mirrored for SwiftUI.
    @Published private(set) var phase: JITSessionEngine.Phase = .idle
    /// The mode the picker currently shows.
    @Published var selectedMode: JITSessionEngine.Mode = .auto
    /// The device class last reported by the link, if any.
    @Published private(set) var deviceClass: JITSessionEngine.DeviceClass = .unknown
    /// Scripts in the registry, by name.
    @Published private(set) var scriptNames: [String] = []
    /// The refusal of the last rejected action, so the row can say why.
    @Published private(set) var lastRefusal: String?

    private var engine: JITSessionEngine
    private let send: EventSink
    private let clock: () -> Date

    init(
        engine: JITSessionEngine = JITSessionEngine(),
        clock: @escaping () -> Date = Date.init,
        send: @escaping EventSink = { _ in }
    ) {
        self.engine = engine
        self.clock = clock
        self.send = send
    }

    /// The modes the picker offers, in the order most likely to work first.
    var modes: [JITSessionEngine.Mode] { JITSessionEngine.Mode.allCases }

    var statusText: String { engine.statusText }
    var canRetry: Bool { engine.canRetryWithAnotherMode }
    var isActive: Bool { engine.phase.isActive }
    var trackedProcessCount: Int { engine.trackedProcesses.count }

    /// Whether the selected mode can work on the reported device class. The row
    /// greys the button out rather than starting a session that must fail.
    var selectionSupported: Bool {
        JITSessionEngine.resolve(mode: selectedMode, device: deviceClass) != nil
    }

    /// Why the selection cannot work, for the caption under the picker.
    var selectionExplanation: String? {
        guard !selectionSupported else { return nil }
        return "\(selectedMode.title) does not work on a \(deviceClass.title.lowercased())."
    }

    func update(deviceClass: JITSessionEngine.DeviceClass) {
        // The engine resolved the mode at prepare time; a device answer that
        // arrives later cannot rewrite it, so only the presenter changes.
        self.deviceClass = deviceClass
    }

    /// Starts a session with the picker's selection.
    func start(now: Date? = nil) {
        lastRefusal = nil
        guard selectionSupported else {
            lastRefusal = selectionExplanation
            return
        }
        let instant = now ?? clock()
        let event = JITSessionEngine.Event.prepare(mode: selectedMode, device: deviceClass)
        apply(event, at: instant)
        send(event)
    }

    /// Reports what the transport observed. The model does not decide whether an
    /// attach succeeded; it forwards the event and shows the result.
    func handle(_ event: JITSessionEngine.Event, now: Date? = nil) {
        apply(event, at: now ?? clock())
    }

    /// Called by the view's timer: lets the engine decide timeouts.
    func tick(now: Date? = nil) {
        apply(.tick(now ?? clock()), at: now ?? clock())
    }

    func cancel(now: Date? = nil) {
        let event = JITSessionEngine.Event.cancel
        apply(event, at: now ?? clock())
        send(event)
    }

    /// Adds a `.js` script, or reports why it was refused.
    func registerScript(name: String, bytes: Int) -> Bool {
        do {
            try engine.registerScript(name: name, bytes: bytes)
            scriptNames = engine.scripts
            lastRefusal = nil
            return true
        } catch let failure as JITSessionEngine.Failure {
            lastRefusal = failure.title
            return false
        } catch {
            lastRefusal = "The script was not accepted."
            return false
        }
    }

    /// The scripts a container guest could receive, in registry order.
    var scriptsForContainer: [String] { scriptNames }

    private func apply(_ event: JITSessionEngine.Event, at instant: Date) {
        engine.reduce(event, now: instant)
        phase = engine.phase
        scriptNames = engine.scripts
        if case .failed(let failure) = engine.phase {
            lastRefusal = failure.title
        }
    }
}

/// The devices a container already holds, for the My Apps inventory section.
struct LiveContainerInventory: Equatable {
    struct Guest: Identifiable, Equatable {
        let bundleIdentifier: String
        let displayName: String
        let version: String
        let container: String

        var id: String { "\(container)/\(bundleIdentifier)" }
    }

    let guests: [Guest]
    /// Which variants are installed, newest first.
    let installedVariants: [LiveContainerBridge.Variant]

    static let empty = LiveContainerInventory(guests: [], installedVariants: [])

    /// Builds the section from what the container directories declared.
    static func make(
        manifests: [GuestAppManifest], installedSchemes: [String]
    ) -> LiveContainerInventory {
        let guests = LiveContainerBridge.inventory(from: manifests).map { guest in
            Guest(
                bundleIdentifier: guest.bundleIdentifier,
                displayName: guest.displayName,
                version: guest.version,
                container: guest.hostContainer)
        }
        let installed = LiveContainerBridge.Variant.allCases
            .filter { installedSchemes.contains($0.scheme) }
            .sorted { lhs, rhs in
                (Int(lhs.name.last.map(String.init) ?? "") ?? 0)
                    > (Int(rhs.name.last.map(String.init) ?? "") ?? 0)
            }
        return LiveContainerInventory(guests: guests, installedVariants: installed)
    }

    var isEmpty: Bool { guests.isEmpty }

    /// The explanation shown when no variant is installed.
    var emptyExplanation: String { LiveContainerBridge.slotExplanation }
}
