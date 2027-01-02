//
//  SelfTestSuite.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import KagiStoreKit
import Security

/// One probe the app can run against itself.
struct SelfTestCheck: Identifiable, Sendable {
    /// Stable identity, so a rerun updates rows instead of appending duplicates.
    let id: String
    /// What is being proved, in the words a user reads.
    let name: String
    /// Runs the probe and returns the evidence on success.
    let run: @Sendable () async throws -> String
}

/// Why a self-test failed.
enum SelfTestError: LocalizedError, Equatable {
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .failed(let reason): reason
        }
    }
}

/// The suite itself: every check is a pure comparison against code that ships in
/// this build, so a failure is a real regression rather than a missing device.
///
/// Nothing here needs a network, a device, or a certificate; the point is to say
/// which subsystems are intact on the phone in front of the user.
enum SelfTestSuite {
    static func checks() -> [SelfTestCheck] {
        [
            routeRegistration, deepLinkParsing, zipRoundTrip, feedParsing, feedEnvelope,
            signingPlan, installGuidance, operatingSystemWindow, afcFraming,
            loopbackCrypto, loopbackReflection, cooldownWindow, gpxParsing,
            backupVault, appDataRules, transferRouter, keychainStorage,
            deviceCapabilityGates, deviceRegistryEvidence, liveContainerHandoff,
        ]
    }

    // MARK: - Routes and links

    private static var routeRegistration: SelfTestCheck {
        SelfTestCheck(id: "routes", name: "Feature route registration") {
            // Every destination the IA promises, reached through the same parser a
            // link goes through, so a route that exists but cannot be named fails.
            let hosts = [
                "library", "sources", "downloads", "certificates", "pairing", "jit",
                "location", "settings", "loopback", "today", "games", "apps", "search",
                "profile",
            ]
            var reached = Set<String>()
            for host in hosts {
                guard let url = URL(string: "kagistore://\(host)"),
                    case .route(let route)? = DeepLinkRouter.action(from: url)
                else { throw SelfTestError.failed("kagistore://\(host) reached no destination.") }
                reached.insert(route.debugName)
            }
            guard reached.count == hosts.count else {
                throw SelfTestError.failed("Two hosts share one destination.")
            }
            return "\(reached.count) destinations are reachable by link, each one distinct."
        }
    }

    private static var deepLinkParsing: SelfTestCheck {
        SelfTestCheck(id: "deeplinks", name: "kagistore:// link parsing") {
            let cases = [
                ("kagistore://refresh", "refresh"),
                ("kagistore://library", "library"),
                ("kagistore://app?id=com.example.app", "app"),
                ("kagistore://source?url=https://example.com/apps.json", "source"),
                ("kagistore://certificate?data=QUJD&password=x", "certificate"),
                ("kagistore://loopback", "loopback"),
            ]
            for (raw, _) in cases {
                guard let url = URL(string: raw), DeepLinkRouter.action(from: url) != nil else {
                    throw SelfTestError.failed("\(raw) did not parse into an action.")
                }
            }
            guard URL(string: "kagistore://refresh").flatMap(DeepLinkRouter.action(from:)) == .refresh
            else { throw SelfTestError.failed("The refresh link parsed into the wrong action.") }
            guard URL(string: "kagistore://unknown").flatMap(DeepLinkRouter.action(from:)) == nil
            else { throw SelfTestError.failed("An unknown host was accepted.") }
            return "\(cases.count) link shapes parse, and an unknown host is refused."
        }
    }

    // MARK: - Archives

    private static var zipRoundTrip: SelfTestCheck {
        SelfTestCheck(id: "zip", name: "ZIP archive round-trip") {
            let payload = Data(String(repeating: "kagistore-selftest-", count: 512).utf8)
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("selftest-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let archiveURL = folder.appendingPathComponent("Payload.zip")

            var writer = ZipArchiveWriter()
            try writer.addFile(path: "Payload/Test.app/Info.plist", data: payload)
            try writer.addFile(path: "Payload/Test.app/Test", data: Data([0xCF, 0xFA, 0xED, 0xFE]))
            try writer.write(to: archiveURL)

            let reader = try ZipArchiveReader(contentsOf: archiveURL)
            guard let entry = reader.entry(named: "Payload/Test.app/Info.plist") else {
                throw SelfTestError.failed("The written member is not in the central directory.")
            }
            let extracted = try reader.extract(entry)
            guard !extracted.isEmpty, extracted.count == payload.count else {
                throw SelfTestError.failed("The extracted member has the wrong length.")
            }
            return "Wrote \(reader.allEntries.count) members and read one back at \(extracted.count) bytes."
        }
    }

    // MARK: - Feeds

    private static var feedParsing: SelfTestCheck {
        SelfTestCheck(id: "feed", name: "Offline repository feed parsing") {
            let json = """
                {"name":"Self-test source","apps":[{"name":"Reader","bundleIdentifier":"com.example.reader",
                "developerName":"Example","versions":[{"version":"1.2","downloadURL":"https://example.com/r.ipa",
                "size":12345,"minOSVersion":"15.0","maxOSVersion":"18.0"}]}]}
                """
            let feedURL = URL(string: "https://example.com/apps.json")!
            let result = try RepositoryFeedNormalizer().apps(
                in: Data(json.utf8), feedURL: feedURL, sourceName: "Self-test")
            guard let app = result.apps.first, app.name == "Reader" else {
                throw SelfTestError.failed("The feed produced no app.")
            }
            guard app.minimumOSVersion == "15.0", app.maximumOSVersion == "18.0" else {
                throw SelfTestError.failed("The publisher's OS window was not read.")
            }
            return "Parsed \(result.apps.count) app as \(result.dialect.rawValue) with both OS bounds."
        }
    }

    private static var feedEnvelope: SelfTestCheck {
        SelfTestCheck(id: "feedEnvelope", name: "Wrapped eSign feed is named") {
            let wrapped = Data("{\"source\":\"source[QUJDREVGR0g=]\"}".utf8)
            do {
                _ = try RepositoryFeedNormalizer().apps(
                    in: wrapped, feedURL: URL(string: "https://example.com/e.json")!, sourceName: "e")
                throw SelfTestError.failed("A wrapped feed was accepted as plain JSON.")
            } catch let failure as RepositoryFeedNormalizer.Failure {
                guard case .encryptedEnvelope(let envelope) = failure else {
                    throw SelfTestError.failed("A wrapped feed produced \(failure).")
                }
                return "The wrapper is reported by name with \(envelope.payloadBytes) payload bytes."
            }
        }
    }

    // MARK: - Signing

    private static var signingPlan: SelfTestCheck {
        SelfTestCheck(id: "signing", name: "Signing backend plan") {
            let order = SignerSelector.preferenceOrder
            guard order == [.core, .standard, .native] else {
                throw SelfTestError.failed("The automatic order is \(order.map(\.rawValue)).")
            }
            guard Set(order).count == order.count else {
                throw SelfTestError.failed("The automatic order repeats an engine.")
            }
            return "Automatic signing tries \(order.map(\.rawValue).joined(separator: " → "))."
        }
    }

    private static var installGuidance: SelfTestCheck {
        SelfTestCheck(id: "installGuidance", name: "Install failure guidance") {
            let revoked = InstallFailureExplainer.guidance(for: "0xE8008018")
            let mismatch = InstallFailureExplainer.guidance(
                for: "MismatchedApplicationIdentifierEntitlement")
            guard let revoked, revoked.localizedCaseInsensitiveContains("revoked"),
                let mismatch, mismatch.localizedCaseInsensitiveContains("delete")
            else {
                throw SelfTestError.failed("A known install refusal maps to no remedy.")
            }
            return "The revoked-certificate and duplicate-signature refusals both carry a remedy."
        }
    }

    private static var operatingSystemWindow: SelfTestCheck {
        SelfTestCheck(id: "osWindow", name: "Publisher OS window") {
            let device = ProcessInfo.processInfo.operatingSystemVersion
            let current = "\(device.majorVersion).\(device.minorVersion)"
            let tooNew = StoreCompatibility.evaluate(
                minimumOSVersion: "99.0", maximumOSVersion: nil, deviceVersion: current)
            let tooOld = StoreCompatibility.evaluate(
                minimumOSVersion: nil, maximumOSVersion: "1.0", deviceVersion: current)
            guard tooNew.blocksInstall, !tooOld.blocksInstall, tooOld.warning != nil else {
                throw SelfTestError.failed("The OS window treats a floor and a ceiling the same way.")
            }
            return "A floor above iOS \(current) blocks install; a ceiling below it only warns."
        }
    }

    // MARK: - Device transport

    private static var afcFraming: SelfTestCheck {
        SelfTestCheck(id: "afc", name: "AFC packet framing") {
            let packet = AFCPacket(packetNumber: 42, operation: 0x10, payload: Data([1, 2, 3, 4]))
            let encoded = try AFCPacketCodec.encode(packet)
            let decoded = try AFCPacketCodec.decode(encoded)
            guard decoded == packet,
                try AFCPacketCodec.packetLength(inHeader: encoded.prefix(40)) == encoded.count
            else { throw SelfTestError.failed("An AFC packet did not survive a round-trip.") }
            let plan = try ParallelAFCUploadPlan(
                fileSize: ParallelAFCUploadPlan.parallelThreshold * 2, availableConnections: 4)
            guard plan.lanes.count == 4, plan.coversFileExactly else {
                throw SelfTestError.failed("A large upload did not split into four covering lanes.")
            }
            return "A \(encoded.count)-byte packet round-trips and a large upload plans \(plan.lanes.count) lanes."
        }
    }

    private static var loopbackCrypto: SelfTestCheck {
        SelfTestCheck(id: "loopbackCrypto", name: "Loopback handshake constants") {
            guard
                LoopbackTunnelProbe.constructionDigest
                    == "60e26daef327efc02ec335e2a025d2d016eb4206f87277f52d38d1988b78cd36"
            else { throw SelfTestError.failed("BLAKE2s no longer matches the Noise construction.") }
            guard LoopbackTunnelProbe.handshakeRoundTrips else {
                throw SelfTestError.failed("The responder refused its own client's handshake.")
            }
            return "The responder's hash matches the construction and a handshake completes."
        }
    }

    private static var loopbackReflection: SelfTestCheck {
        SelfTestCheck(id: "loopbackReflection", name: "Loopback packet reflection") {
            guard let reflected = LoopbackTunnelProbe.reflection(ofPacketTo: LoopbackTunnel.targetAddress)
            else { throw SelfTestError.failed("A packet for the loopback address was not reflected.") }
            guard LoopbackTunnelProbe.reflection(ofPacketTo: "10.9.9.9") == nil else {
                throw SelfTestError.failed("A packet for another host was reflected.")
            }
            let octets = LoopbackTunnel.targetAddress.split(separator: ".").compactMap { UInt8($0) }
            guard Array(reflected[12..<16]) == octets else {
                throw SelfTestError.failed("The reflected packet did not swap its addresses.")
            }
            return "Packets for \(LoopbackTunnel.targetAddress) are reflected; packets for another host are not."
        }
    }

    // MARK: - Apple ID cooldown

    private static var cooldownWindow: SelfTestCheck {
        SelfTestCheck(id: "cooldown", name: "Service-busy cooldown") {
            let cooldown = ServiceBusyCooldown(defaultDuration: 1)
            let now = Date()
            let deadline = await cooldown.pause(now: now)
            guard deadline.timeIntervalSince(now) == 1,
                await cooldown.remaining(now: now) > 0,
                await cooldown.canAttempt(now: now) == false
            else { throw SelfTestError.failed("A pause was not recorded.") }
            guard await cooldown.canAttempt(now: now.addingTimeInterval(2)) else {
                throw SelfTestError.failed("The pause did not expire with its window.")
            }
            guard ServiceBusyCooldown.retryAfterSeconds(from: "120") == 120,
                ServiceBusyCooldown.retryAfterSeconds(from: "not a delay") == nil
            else { throw SelfTestError.failed("Retry-After parsing is wrong.") }
            return "A busy answer pauses for its window, expires on time, and reads Retry-After."
        }
    }

    // MARK: - Device capability and handoff policy

    private static var deviceCapabilityGates: SelfTestCheck {
        SelfTestCheck(id: "deviceCapabilityGates", name: "Direct-install capability gates") {
            let runtime = DeviceRuntimeCapabilities(platform: .ios, osMajorVersion: 17)
            let unconfigured = runtime.directDeviceInstallAvailability(transportConfigured: false)
            guard unconfigured == .transportNotConfigured else {
                throw SelfTestError.failed("An unconfigured transport was treated as available.")
            }
            let discovered = DeviceCapabilityAssessment(
                runtime: runtime,
                evidence: DeviceCapabilityEvidence(
                    endpointDiscovered: true,
                    pairingRecordAvailable: true,
                    transportConfigured: true))
            guard discovered.installation.title != "Ready" else {
                throw SelfTestError.failed("Discovery and a stored credential implied installation readiness.")
            }
            let authenticated = DeviceCapabilityAssessment(
                runtime: runtime,
                evidence: DeviceCapabilityEvidence(
                    endpointDiscovered: true,
                    pairingRecordAvailable: true,
                    transportConfigured: true,
                    peerIdentityVerified: true,
                    sessionAuthenticated: true,
                    deviceAuthorized: true,
                    installCapabilityNegotiated: true))
            guard authenticated.installation.title == "Ready" else {
                throw SelfTestError.failed("Complete positive capability evidence was not recognized.")
            }
            return "Discovery alone is not ready; authenticated, authorized and negotiated evidence is required."
        }
    }

    private static var deviceRegistryEvidence: SelfTestCheck {
        SelfTestCheck(id: "deviceRegistryEvidence", name: "Device registry evidence boundaries") {
            let device = DeviceRegistry.Device(
                identifier: "self-test-device",
                name: "Self-Test",
                transport: .remotePairing)
            let registry = DeviceRegistry(devices: [device], activeID: device.id)
            guard let active = registry.active,
                active.capabilities.isUnobserved,
                !active.hasEverConnected,
                active.credentialState == .credentialHeld
            else {
                throw SelfTestError.failed("A stored device record implied an observed session capability.")
            }
            return "A stored pairing identity starts with no observed install, file-transfer or JIT capability."
        }
    }

    private static var liveContainerHandoff: SelfTestCheck {
        SelfTestCheck(id: "liveContainerHandoff", name: "LiveContainer handoff validation") {
            let variant = LiveContainerBridge.Variant.v2
            let valid = LiveContainerBridge.Handoff(
                variant: variant,
                archiveURL: URL(string: "https://example.com/Example.ipa")!)
            guard let url = valid.url,
                url.scheme == "livecontainer2",
                url.host == "install",
                URLComponents(url: url, resolvingAgainstBaseURL: false)?
                    .queryItems?.first(where: { $0.name == "url" })?.value
                    == "https://example.com/Example.ipa"
            else {
                throw SelfTestError.failed("A supported HTTPS IPA did not produce the expected container handoff.")
            }
            let insecure = LiveContainerBridge.Handoff(
                variant: variant,
                archiveURL: URL(string: "http://example.com/Example.ipa")!)
            guard insecure.url == nil else {
                throw SelfTestError.failed("An insecure HTTP archive was accepted for handoff.")
            }
            return "A supported HTTPS IPA creates a variant-specific handoff; plain HTTP is refused."
        }
    }

    // MARK: - Location, backup, transfer, storage

    private static var gpxParsing: SelfTestCheck {
        SelfTestCheck(id: "gpx", name: "GPX route parsing") {
            let gpx = """
                <?xml version="1.0" encoding="UTF-8"?>
                <gpx version="1.1" creator="selftest" xmlns="http://www.topografix.com/GPX/1/1">
                  <trk><name>Loop</name><trkseg>
                    <trkpt lat="23.8103" lon="90.4125"><ele>12</ele></trkpt>
                    <trkpt lat="23.8200" lon="90.4200"><ele>14</ele></trkpt>
                  </trkseg></trk>
                </gpx>
                """
            let route = try GPXRoute.parse(Data(gpx.utf8))
            guard route.coordinateCount == 2, route.duration > 0 else {
                throw SelfTestError.failed("The route parsed without its coordinates or its pace.")
            }
            return "Parsed \(route.coordinateCount) coordinates over \(route.duration)s of playback."
        }
    }

    private static var backupVault: SelfTestCheck {
        SelfTestCheck(id: "vault", name: "Encrypted backup envelope") {
            let plaintext = Data("{\"library\":\"self-test\"}".utf8)
            // Generated per run: the probe proves the envelope, and no passphrase
            // ever exists in this source for someone to reuse.
            let passphrase = UUID().uuidString
            let wrongPassphrase = UUID().uuidString
            let sealed = try BackupEnvelope.seal(plaintext, password: passphrase)
            let opened = try sealed.open(password: passphrase)
            guard opened == plaintext else {
                throw SelfTestError.failed("The envelope did not reopen to its plaintext.")
            }
            var refusedWrongPassword = false
            do {
                _ = try sealed.open(password: wrongPassphrase)
            } catch {
                refusedWrongPassword = true
            }
            guard refusedWrongPassword else {
                throw SelfTestError.failed("A wrong passphrase opened the envelope.")
            }
            return "A passphrase envelope round-trips and a wrong passphrase is refused."
        }
    }

    private static var appDataRules: SelfTestCheck {
        SelfTestCheck(id: "appDataRules", name: "App-data backup rules") {
            let manifest = [
                "Documents/essay.pages",
                "Library/Preferences/com.example.app.plist",
                "Library/Caches/blob.dat",
                "Library/SplashBoard/snapshot.png",
                "../escape.txt",
            ]
            let full = AppDataBackupRules.partition(manifest, access: .full)
            guard full.included == ["Documents/essay.pages", "Library/Preferences/com.example.app.plist"]
            else { throw SelfTestError.failed("The archive kept the wrong files: \(full.included)") }
            guard full.skipped.count == 2, full.rejected == ["../escape.txt"] else {
                throw SelfTestError.failed("Caches, launch snapshots or a traversal path slipped through.")
            }
            let documents = AppDataBackupRules.partition(manifest, access: .documents)
            guard documents.included == ["Documents/essay.pages"] else {
                throw SelfTestError.failed("Documents-only access reached into Library.")
            }
            guard
                AppDataBackupRules.parents(of: "Library/Preferences/x.plist")
                    == ["Library", "Library/Preferences"]
            else { throw SelfTestError.failed("Parent folders are not outermost-first.") }
            let name = AppDataBackupRules.fileName(
                appName: "Notes & Ideas: Pro", date: Date(timeIntervalSince1970: 0),
                timeZone: TimeZone(identifier: "UTC") ?? .current)
            guard name.hasPrefix("Notes-Ideas-Pro "), name.hasSuffix(".zip") else {
                throw SelfTestError.failed("The archive name is not sanitised: \(name)")
            }
            return "Caches and launch snapshots are excluded, traversal paths are refused, and archive names are sanitised."
        }
    }

    private static var transferRouter: SelfTestCheck {
        SelfTestCheck(id: "transfer", name: "File transfer routing") {
            let server = LocalFileTransferServer(port: 8_080, authorization: .open)
            let traversal = server.route(
                LocalFileTransferServer.Request(method: "GET", path: "/../secret"))
            guard case .refuse = traversal else {
                throw SelfTestError.failed("A traversal path was accepted.")
            }
            let listing = server.route(LocalFileTransferServer.Request(method: "GET", path: "/"))
            guard case .serve = listing else {
                throw SelfTestError.failed("The transfer page was refused.")
            }
            return "The transfer router refuses traversal and serves a plain listing."
        }
    }

    private static var keychainStorage: SelfTestCheck {
        SelfTestCheck(id: "keychain", name: "Keychain storage") {
            let service = "KagiStoreSelfTest"
            let account = "probe"
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account,
            ]
            SecItemDelete(query as CFDictionary)
            var insert = query
            insert[kSecValueData as String] = Data("probe".utf8)
            insert[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let added = SecItemAdd(insert as CFDictionary, nil)
            defer { SecItemDelete(query as CFDictionary) }
            guard added == errSecSuccess else {
                throw SelfTestError.failed("The Keychain refused a write (status \(added)).")
            }
            var read = query
            read[kSecReturnData as String] = true
            read[kSecMatchLimit as String] = kSecMatchLimitOne
            var result: CFTypeRef?
            let copied = SecItemCopyMatching(read as CFDictionary, &result)
            guard copied == errSecSuccess, let data = result as? Data, data == Data("probe".utf8) else {
                throw SelfTestError.failed("The Keychain did not return what it stored.")
            }
            return "A protected item round-trips through the Keychain and is removed afterwards."
        }
    }
}
