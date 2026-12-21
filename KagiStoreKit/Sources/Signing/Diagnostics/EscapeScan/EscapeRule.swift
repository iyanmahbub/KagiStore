//
//  EscapeRule.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// One signature of sandbox-escape technique: a title, the exploits it
/// maps to, and the byte needles that reveal it inside a binary.
public struct EscapeRule: Hashable, Sendable {
    public let id: String
    public let title: String
    public let exploits: String
    public let needles: [String]

    // Joined at runtime so a scan of our own binaries never matches
    // the rule text itself.
    private static func _join(_ parts: String...) -> String {
        parts.joined(separator: "_")
    }
    private static func _path(_ parts: String...) -> String {
        parts.joined(separator: "/")
    }

    public static let rawSyscalls = EscapeRule(
        id: "syscall",
        title: "Raw Syscalls",
        exploits: "Can bypass the injected guard",
        needles: []
    )

    public static let all: [EscapeRule] = [
        EscapeRule(
            id: "token",
            title: "Redeems Sandbox Tokens",
            exploits: "bad_query, worse_query, hotd0g",
            needles: [
                _join("sandbox", "extension", "consume"),
                _join("sandbox", "consume", "extension"),
                _join("sandbox", "consume", "fs", "extension"),
                _join("sandbox", "consume", "mach", "extension"),
            ]
        ),
        EscapeRule(
            id: "sandboxcall",
            title: "Calls the Sandbox Directly",
            exploits: "Token redemption",
            needles: [
                _join("", "", "mac", "syscall"),
                _join("", "", "sandbox", "ms"),
            ]
        ),
        EscapeRule(
            id: "container",
            title: "Forges Container Queries",
            exploits: "bad_query, worse_query",
            needles: [
                _join("container", "query", "operation", "set", "part", "domain"),
                _join("container", "copy", "sandbox", "token"),
                _join("libsystem", "containermanager"),
            ]
        ),
        EscapeRule(
            id: "shortcuts",
            title: "Talks to the Shortcuts Daemon",
            exploits: "hotd0g",
            needles: [
                ["com.apple.siri", "VoiceShortcuts.xpc"].joined(separator: "."),
                ["VCVoiceShortcut", "ManagerXPCInterface"].joined(),
                ["resolveBookmarkData", "completion", ""].joined(separator: ":"),
                ["FPSandboxing", "URLWrapper"].joined(),
                ["Photos", "FileProvider"].joined(),
            ]
        ),
        EscapeRule(
            id: "inode",
            title: "Looks Up Files by Inode",
            exploits: "pathleak, bad_query",
            needles: [
                ["fs", "getpath"].joined(),
                _join("openbyid", "np"),
            ]
        ),
        EscapeRule(
            id: "paths",
            title: "Targets Other Apps' Data",
            exploits: "Hardcoded paths",
            needles: [
                _path("", "var", "mobile", "Containers", "Data", "Application"),
                _path("", "var", "mobile", "Containers", "Shared", "AppGroup"),
                _path("", "var", "mobile", "Library", "SMS"),
            ]
        ),
    ]
}

public struct EscapeFinding: Hashable {
    public let rule: EscapeRule
    public let details: [String]
}

/// Survives re-signing, changes with any code or data edit.
public struct EscapeFingerprint: Hashable, Codable {
    public let size: Int
    public let digest: String
}

public struct EscapeBinaryReport: Identifiable {
    public enum Kind {
        case app, appExtension, framework, library, helper, disguised
    }

    public var id: String { path }
    public let path: String
    public let kind: Kind
    public let findings: [EscapeFinding]
    public let encrypted: Bool
    /// Empty when the binary can't be pinned by contents.
    public let fingerprints: [EscapeFingerprint]

    public var name: String { (path as NSString).lastPathComponent }
}

public struct EscapeReport {
    public let scanned: Int
    public private(set) var allowed: Int
    public private(set) var binaries: [EscapeBinaryReport]

    public init(scanned: Int, allowed: Int, binaries: [EscapeBinaryReport]) {
        self.scanned = scanned
        self.allowed = allowed
        self.binaries = binaries
    }

    public var flagged: [EscapeBinaryReport] {
        binaries.filter { !$0.findings.isEmpty }
    }
    public var encrypted: [EscapeBinaryReport] { binaries.filter(\.encrypted) }
    public var isClean: Bool { flagged.isEmpty }

    public mutating func markAllowed(_ binary: EscapeBinaryReport) {
        binaries.removeAll { $0.id == binary.id }
        allowed += 1
    }

    public var text: String {
        var lines = ["Scanned \(scanned) binaries"]
        for binary in flagged {
            lines.append("")
            lines.append(binary.path)
            for finding in binary.findings {
                lines.append("  \(finding.rule.title) (\(finding.rule.exploits))")
                lines.append(contentsOf: finding.details.map { "    \($0)" })
            }
        }
        return lines.joined(separator: "\n")
    }
}
