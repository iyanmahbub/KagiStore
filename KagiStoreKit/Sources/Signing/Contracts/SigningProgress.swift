//
//  SigningProgress.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// The stages a signing run moves through, in order. The names mirror
/// the backend's own reporting so a UI can map them one-to-one.
public enum SigningProgressStage: String, Sendable, Equatable {
    /// Which backend runs, and why, before any byte is written.
    case backendSelection
    /// The package is being unpacked for filesystem-level work.
    case unpacking
    /// Metadata edits and preparation run before anything is hashed.
    case preparing
    /// Tweak payloads are injected into the unpacked bundle.
    case injecting
    /// Mach-O images are being hashed and signed.
    case signing
    /// The signed workspace is being repacked into the output package.
    case repacking
}

/// One progress event from a signing run: where the run is, how far
/// along it is (0…1, monotonic), and optionally which file is active.
public struct SigningProgress: Sendable, Equatable {
    public let stage: SigningProgressStage
    public let fraction: Double
    public let detail: String?

    public init(stage: SigningProgressStage, fraction: Double, detail: String? = nil) {
        self.stage = stage
        self.fraction = min(max(fraction, 0), 1)
        self.detail = detail
    }
}
