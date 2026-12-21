//
//  SigningResult.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// What a signing run produced.
public struct SigningResult: Equatable, Sendable {
    public let outputURL: URL
    /// Bundle identifier of the signed app.
    public let bundleIdentifier: String
    /// How many Mach-O images were signed.
    public let signedImageCount: Int
    /// UUID of the embedded provisioning profile.
    public let profileUUID: String
    /// Duration of the run.
    public let duration: TimeInterval
    /// Non-fatal observations the signer attached (expiring inputs,
    /// wildcard profiles, dropped entitlements, backend fallback).
    public let warnings: [String]

    public init(
        outputURL: URL, bundleIdentifier: String,
        signedImageCount: Int, profileUUID: String,
        duration: TimeInterval,
        warnings: [String] = []
    ) {
        self.outputURL = outputURL
        self.bundleIdentifier = bundleIdentifier
        self.signedImageCount = signedImageCount
        self.profileUUID = profileUUID
        self.duration = duration
        self.warnings = warnings
    }
}
