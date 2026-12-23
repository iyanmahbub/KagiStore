//
//  SigningPolicyStore.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// The exact shared signing policy and optional preset attribution a new run
/// observes. Verification remains mandatory for every captured configuration.
public struct SigningPolicySnapshot: Sendable, Equatable {
    public let configuration: SigningConfiguration
    public let presetID: UUID?
    public let presetName: String?

    public init(configuration: SigningConfiguration, presetID: UUID? = nil, presetName: String? = nil) {
        self.configuration = SigningConfiguration(
            selection: configuration.selection,
            allowFallback: configuration.allowFallback,
            verifyAfterSigning: true)
        self.presetID = presetID
        self.presetName = presetName
    }
}

/// Small lock-backed snapshot shared by the main-actor preferences store and
/// the async install/signing pipeline. Runs capture one immutable policy at
/// their start, so preference changes never mutate an in-flight operation.
public final class SigningPolicyStore: @unchecked Sendable {
    private let lock = NSLock()
    private var value: SigningPolicySnapshot

    public init(_ initial: SigningPolicySnapshot = .init(configuration: .default)) {
        value = initial
    }

    public func snapshot() -> SigningPolicySnapshot {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    public func update(_ next: SigningPolicySnapshot) {
        lock.lock()
        value = next
        lock.unlock()
    }
}
