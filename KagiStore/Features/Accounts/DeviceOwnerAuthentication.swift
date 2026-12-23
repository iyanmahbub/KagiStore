//
//  DeviceOwnerAuthentication.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import LocalAuthentication

/// Face ID, Touch ID, or passcode confirmation for every flow that reveals private signing material.
enum DeviceOwnerAuthentication {
    enum Failure: LocalizedError {
        /// The person dismissed the prompt, so callers stay silent instead of showing an error.
        case cancelled
        /// The device cannot evaluate the policy, for example because no passcode is set.
        case unavailable(String)
        /// The prompt finished without confirming the device owner.
        case denied

        var errorDescription: String? {
            switch self {
            case .cancelled: return "Authentication was cancelled."
            case .unavailable(let message): return message
            case .denied: return "Authentication was not completed."
            }
        }
    }

    /// Returns once the device owner is confirmed and throws a ``Failure`` otherwise.
    @MainActor
    static func require(reason: String) async throws {
        let context = LAContext()
        var policyError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &policyError) else {
            throw Failure.unavailable(
                policyError?.localizedDescription
                    ?? "Set a device passcode, Face ID, or Touch ID to continue."
            )
        }
        do {
            let authenticated = try await context.evaluatePolicy(
                .deviceOwnerAuthentication,
                localizedReason: reason
            )
            guard authenticated else { throw Failure.denied }
        } catch let error as LAError where isCancellation(error.code) {
            throw Failure.cancelled
        }
    }

    private static func isCancellation(_ code: LAError.Code) -> Bool {
        code == .userCancel || code == .systemCancel || code == .appCancel
    }
}
