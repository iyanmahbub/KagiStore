//
//  DylibInjector.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Planning layer for dylib injection: validates payload paths and
/// derives the load-command entries they need. The Mach-O writing
/// itself stays behind the injection pipeline, which is deliberately
/// separate from every signing backend.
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
}
