//
//  DylibInjector.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Public signing-layer entry point for package injection. The implementation
/// is shared with the tweak/package workflow so signing and standalone package
/// preparation cannot diverge in path, architecture, or transaction policy.
public enum DylibInjector {
    public enum InjectionPathError: Error, Equatable {
        case notAbsolute(String)
        case notADylib(String)
    }

    /// Load-command path for a payload: must be absolute and look
    /// like a dylib so the linker entry is well formed.
    public static func loadCommandPath(for payload: String) throws -> String {
        guard payload.hasPrefix("/") else {
            throw InjectionPathError.notAbsolute(payload)
        }
        guard payload.hasSuffix(".dylib") else {
            throw InjectionPathError.notADylib(payload)
        }
        return payload
    }

    public static func loadCommandPaths(for payloads: [String]) throws -> [String] {
        try payloads.map { try loadCommandPath(for: $0) }
    }

    /// Reviews the complete payload set without modifying the app bundle.
    public static func review(
        payloads: [URL],
        into appDirectory: URL,
        options: InjectionOptions = InjectionOptions()
    ) throws -> PackageInjectionReview {
        try PackageInjector(options: options).review(
            payloads: payloads, into: appDirectory)
    }

    /// Applies a reviewed injection transaction to a staged app bundle.
    /// The caller must still re-sign and verify the resulting package.
    @discardableResult
    public static func inject(
        payloads: [URL],
        into appDirectory: URL,
        options: InjectionOptions = InjectionOptions()
    ) throws -> [String] {
        try PackageInjector(options: options).inject(
            payloads: payloads, into: appDirectory)
    }
}
