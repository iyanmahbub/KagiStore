//
//  EligibleSignerFallbackError.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Explicit opt-in for a signer failure that happened before it touched
/// signing authorization or produced/verifed any output. Ordinary signing,
/// profile, entitlement, certificate, verification, and cancellation errors
/// are never eligible for another backend.
struct EligibleSignerFallbackError: Error, LocalizedError, Equatable, Sendable {
    let message: String

    var errorDescription: String? { message }
}
