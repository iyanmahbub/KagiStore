//
//  ShareStaging.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Hand-off area for files the share extension receives.
///
/// The extension runs in its own process, so payloads travel through the
/// app group container: each item lands in the inbox under a ticket, the
/// host app claims the ticket named by its deep link, and the file moves
/// into private storage where the normal import paths take over.
public enum ShareStaging {
    public enum StagingError: Error, Equatable {
        case groupUnavailable
        case unknownTicket(String)
    }

    /// One claimed payload, moved out of the shared inbox.
    public struct ClaimedFile: Sendable {
        public let url: URL
        public let filename: String
    }

    /// The literal used when the embedded profile does not say otherwise.
    public static let fallbackGroupIdentifier = "group.app.kagistore.ios"

    /// The app group this build signs with, read from the embedded
    /// provisioning profile so the extension and host always agree.
    public static func groupIdentifier() -> String {
        guard
            let path = Bundle.main.path(
                forResource: "embedded",
                ofType: "mobileprovision"),
            let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
            let profile = try? ProvisioningProfile.parse(data),
            let groups = profile.entitlements["com.apple.security.application-groups"]
                as? [String],
            let first = groups.first, !first.isEmpty
        else {
            return fallbackGroupIdentifier
        }
        return first
    }

    /// Where staged files wait to be claimed.
    public static func inboxURL() -> URL? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: groupIdentifier())?
            .appendingPathComponent("ShareInbox", isDirectory: true)
    }

    /// Copies a file into the inbox and returns its ticket.
    public static func stage(fileAt source: URL, filename: String? = nil) throws -> String {
        guard let inbox = inboxURL() else { throw StagingError.groupUnavailable }
        try FileManager.default.createDirectory(
            at: inbox,
            withIntermediateDirectories: true)
        let ticket = UUID().uuidString.replacingOccurrences(of: "-", with: "")
            .lowercased()
        let name = sanitizedName(filename ?? source.lastPathComponent)
        let destination = inbox.appendingPathComponent("\(ticket)-\(name)")
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.copyItem(at: source, to: destination)
        return ticket
    }

    /// Writes bytes into the inbox and returns its ticket.
    public static func stage(data: Data, filename: String) throws -> String {
        guard let inbox = inboxURL() else { throw StagingError.groupUnavailable }
        try FileManager.default.createDirectory(
            at: inbox,
            withIntermediateDirectories: true)
        let ticket = UUID().uuidString.replacingOccurrences(of: "-", with: "")
            .lowercased()
        let destination = inbox.appendingPathComponent("\(ticket)-\(sanitizedName(filename))")
        try data.write(to: destination, options: .atomic)
        return ticket
    }

    /// Moves the ticket's file into temporary storage for import.
    public static func claim(ticket: String) throws -> ClaimedFile {
        guard let inbox = inboxURL() else { throw StagingError.groupUnavailable }
        let lowered = ticket.lowercased()
        let candidate =
            (try? FileManager.default.contentsOfDirectory(
                at: inbox, includingPropertiesForKeys: nil))?.first {
                $0.lastPathComponent.lowercased().hasPrefix(lowered + "-")
            }
        guard let file = candidate else {
            throw StagingError.unknownTicket(ticket)
        }
        let name = String(file.lastPathComponent.dropFirst(lowered.count + 1))
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("staged-\(lowered)-\(name)")
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: file, to: destination)
        return ClaimedFile(url: destination, filename: name)
    }

    /// Drops everything still waiting in the inbox.
    public static func clearInbox() {
        guard let inbox = inboxURL() else { return }
        let files =
            (try? FileManager.default.contentsOfDirectory(
                at: inbox, includingPropertiesForKeys: nil)) ?? []
        for file in files {
            try? FileManager.default.removeItem(at: file)
        }
    }

    private static func sanitizedName(_ name: String) -> String {
        let banned = CharacterSet(charactersIn: "/\\:\0")
        let cleaned = name.unicodeScalars.map { banned.contains($0) ? "_" : Character($0) }
        let trimmed = String(cleaned).trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? "payload" : trimmed
    }
}
