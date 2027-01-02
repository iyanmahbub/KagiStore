"""The capabilities ported from `origin/master`, pinned to the files that carry them.

Each test names the file and the behaviour, so a later refactor that quietly drops
a port fails here instead of shipping.

Copyright © 2026 KagiStore. All rights reserved.
"""

from __future__ import annotations

import re
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]


def read(relative: str) -> str:
    return (REPO_ROOT / relative).read_text(encoding="utf-8")


class LoopbackResponderTests(unittest.TestCase):
    """A real Noise_IK responder, not a profile generator."""

    def test_the_construction_and_primitives_are_the_noise_ones(self):
        engine = read("KagiStoreKit/Sources/OnDevice/Loopback/LoopbackNoiseEngine.swift")
        self.assertIn("Noise_IKpsk2_25519_ChaChaPoly_BLAKE2s", engine)
        self.assertIn("ChaChaPoly.seal(", engine)
        self.assertIn("Curve25519.KeyAgreement.PrivateKey", engine)
        self.assertIn("recordReceivedCounter", engine, "replay protection must survive edits")
        blake = read("KagiStoreKit/Sources/OnDevice/Loopback/LoopbackBlake2s.swift")
        self.assertIn("0x6A09_E667", blake)

    def test_it_reflects_only_the_loopback_address(self):
        engine = read("KagiStoreKit/Sources/OnDevice/Loopback/LoopbackNoiseEngine.swift")
        self.assertIn("Array(bytes[16..<20]) == loopbackAddress", engine)

    def test_keys_are_stored_in_the_keychain(self):
        identity = read("KagiStoreKit/Sources/OnDevice/Loopback/LoopbackTunnelIdentity.swift")
        self.assertIn("kSecClassGenericPassword", identity)
        self.assertIn("kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly", identity)
        self.assertIn("SecRandomCopyBytes", identity)

    def test_a_port_conflict_is_a_state(self):
        server = read("KagiStoreKit/Sources/OnDevice/Loopback/LoopbackTunnelServer.swift")
        self.assertIn("case portInUse(String)", server)
        self.assertIn("EADDRINUSE", server)
        self.assertIn("NWListener", server)
        self.assertIn("127.0.0.1", read("KagiStoreKit/Sources/Devices/Transport/DeviceTransportRouter.swift"))

    def test_the_settings_screen_runs_it_and_says_what_it_does(self):
        section = read("KagiStore/Features/Settings/Connectivity/LoopbackResponderSection.swift")
        self.assertIn("Run local loopback responder", section)
        self.assertIn("model.status.message", section)
        self.assertIn("ShareLink(item:", section)
        settings = read("KagiStore/Features/Settings/SettingsView.swift")
        self.assertIn("LoopbackResponderSection()", settings)
        self.assertNotIn('"Direct device transport", value: "Unavailable"', settings)


class ParallelAFCTests(unittest.TestCase):
    """Four disjoint ranges over four AFC streams, sequential for small files."""

    def test_the_framing_is_afcs(self):
        packet = read("KagiStoreKit/Sources/Devices/AFC/AFCPacket.swift")
        self.assertIn("0x43, 0x46, 0x41, 0x36, 0x4C, 0x50, 0x41, 0x41", packet)
        self.assertIn("headerLength = 40", packet)
        self.assertIn("maximumPacketLength = 64 * 1_024 * 1_024", packet)

    def test_the_plan_splits_large_and_keeps_small_serial(self):
        upload = read("KagiStoreKit/Sources/Devices/AFC/ParallelAFCUpload.swift")
        self.assertIn("maximumLanes = 4", upload)
        self.assertIn("parallelThreshold", upload)
        self.assertIn("coversFileExactly", upload)

    def test_the_first_lane_truncates_and_the_rest_do_not(self):
        upload = read("KagiStoreKit/Sources/Devices/AFC/ParallelAFCUpload.swift")
        self.assertIn("try await lanes[0].open(truncating: true)", upload)
        self.assertIn("for lane in lanes.dropFirst() {", upload)
        self.assertIn("try await lane.open(truncating: false)", upload)

    def test_the_tests_prove_the_bytes_reconstruct(self):
        tests = read("KagiStoreKit/Tests/Devices/AFCParallelUploadTests.swift")
        self.assertIn("testFourLanesWriteEveryByteExactlyOnce", tests)
        self.assertIn("XCTAssertEqual(remote, bytes", tests)


class BusyServiceCooldownTests(unittest.TestCase):
    """A 503 pauses the endpoint for ten minutes instead of being retried."""

    def test_the_window_is_ten_minutes(self):
        cooldown = read("KagiStoreKit/Sources/Accounts/Sessions/ServiceBusyCooldown.swift")
        self.assertIn("defaultDuration: TimeInterval = 10 * 60", cooldown)
        self.assertIn("maximumHonouredDelay", cooldown)
        self.assertIn("retryAfterSeconds", cooldown)

    def test_the_portal_checks_before_it_sends_and_records_busy_answers(self):
        portal = read("KagiStoreKit/Sources/Accounts/AppleID/AppleDeveloperPortalClient.swift")
        self.assertIn("case serviceBusy(until: Date)", portal)
        guard = portal.index("ServiceBusyCooldown.shared.deadline()")
        request = portal.index("(data, response) = try await client.data(")
        self.assertLess(guard, request, "the pause must be consulted before the request is sent")
        self.assertIn("response.statusCode == 503 || response.statusCode == 429", portal)
        self.assertIn('forHTTPHeaderField: "Retry-After"', portal)

    def test_the_store_publishes_the_deadline_and_the_screen_counts_down(self):
        store = read("KagiStore/App/State/SigningStore.swift")
        self.assertIn("serviceBusyUntil", store)
        card = read("KagiStore/Features/Certificates/ApplePortalCooldownCard.swift")
        self.assertIn("TimelineView(.periodic(from: .now, by: 1))", card)
        self.assertIn("Try again in", card)
        certificates = read("KagiStore/Features/Certificates/CertificatesView.swift")
        self.assertIn("ApplePortalCooldownCard(until: busyUntil)", certificates)


class PostSignVerificationTests(unittest.TestCase):
    """The page-hash check exists and runs after signing, before the output replaces."""

    def test_both_signers_verify_deeply_after_signing(self):
        for signer in (
            "KagiStoreKit/Sources/Signing/Engines/Standard/Signing/StandardSigner.swift",
            "KagiStoreKit/Sources/Signing/Engines/Native/Signing/NativeSigner.swift",
        ):
            with self.subTest(signer=signer):
                source = read(signer)
                self.assertIn("StructuralVerifier.verify(", source)
                self.assertIn("SignatureVerifier.verify(", source)
                self.assertLess(
                    source.index("SignatureVerifier.verify("),
                    source.index("return SigningResult("),
                )

    def test_the_automatic_chain_tries_all_three(self):
        selector = read("KagiStoreKit/Sources/Signing/Orchestration/SignerSelector.swift")
        self.assertIn("[.core, .standard, .native]", selector)

    def test_page_hashes_are_actually_recomputed(self):
        verifier = read(
            "KagiStoreKit/Sources/Signing/Engines/Native/Verification/SignatureVerifier.swift"
        )
        self.assertIn("pageHashMismatch", verifier)
        self.assertIn("pageHashesVerified", verifier)


class StudioToolsTests(unittest.TestCase):
    def test_the_url_scheme_lab_resolves_before_it_opens(self):
        lab = read("KagiStore/Features/Tools/URLSchemeTesterView.swift")
        self.assertIn("DeepLinkRouter.action(from: url)", lab)
        self.assertIn("openURL(candidateURL)", lab)
        tools = read("KagiStore/Features/Tools/ToolsView.swift")
        self.assertIn("case .urlScheme: AnyView(URLSchemeTesterView())", tools)

    def test_the_comparison_screen_already_existed_and_is_still_wired(self):
        inspector = read("KagiStore/Features/Tools/IPAInspectionView.swift")
        self.assertIn("comparisonSection", inspector)
        self.assertIn("PackageComparisonService", read("KagiStore/Features/Library/LibraryView.swift"))

    def test_gpx_playback_is_in_the_location_tool(self):
        location = read("KagiStore/Features/Tools/LocationView.swift")
        self.assertIn("playbackCard", location)
        self.assertIn("isPlaying", location)


class BatchCloneTests(unittest.TestCase):
    def test_the_plan_is_pure_and_capped(self):
        cloner = read("KagiStoreKit/Sources/IPA/Modification/BatchCloner.swift")
        self.assertIn("maximumClones = 20", cloner)
        self.assertIn('identifierInfix = ".clone."', cloner)
        self.assertIn("BundleIdentifierPolicy.isValid(identifier)", cloner)

    def test_writing_reuses_the_handled_edit_path(self):
        cloner = read("KagiStoreKit/Sources/IPA/Modification/BatchCloner.swift")
        self.assertIn("IPAPackageWorkspace.extract(", cloner)
        self.assertIn("PackageEditor().apply(options, to: appBundle)", cloner)
        self.assertIn("IPAPackageWorkspace.repack(", cloner)

    def test_the_screen_imports_what_it_writes(self):
        view = read("KagiStore/Features/Tools/BatchCloneView.swift")
        self.assertIn("BatchCloner.write(", view)
        self.assertIn("libraryStore.importStagedPackage(at: url)", view)
        self.assertIn("tools.batchClone.create", view)


class RollbackAndPolicyTests(unittest.TestCase):
    def test_one_copy_per_app_and_pruning(self):
        store = read("KagiStoreKit/Sources/Updates/UpdateRollbackStore.swift")
        self.assertIn("backupsPerApp = 1", store)
        self.assertIn("maximumBackups = 12", store)
        self.assertIn("func prune(keeping", store)

    def test_updates_screen_lists_restores_and_deletes(self):
        updates = read("KagiStore/Features/Updates/UpdatesView.swift")
        self.assertIn("Rollback copies", updates)
        self.assertIn("await libraryStore.importStagedPackage(at: record.backupArchiveURL)", updates)
        self.assertIn("rollbackStore.deleteBackup(id: record.id)", updates)

    def test_skip_and_ignore_policies_still_exist(self):
        updates = read("KagiStore/Features/Updates/UpdatesView.swift")
        self.assertIn("entry.updatesIgnored", updates)
        self.assertIn("entry.skippedVersion", updates)


class SpotlightTests(unittest.TestCase):
    def test_indexing_is_domain_scoped_and_opt_in(self):
        indexer = read("KagiStoreKit/Sources/Apps/Spotlight/LibrarySpotlightIndexer.swift")
        self.assertIn('domainIdentifier = "com.kagistore.library"', indexer)
        self.assertIn("CSSearchableItem", indexer)
        self.assertIn("guard enabled else", indexer)

    def test_settings_owns_the_choice(self):
        settings = read("KagiStore/Features/Settings/SettingsView.swift")
        self.assertIn('@AppStorage("kagi.spotlight.libraryIndexing")', settings)
        self.assertIn("Index library in Spotlight", settings)


class SelfTestTests(unittest.TestCase):
    def test_the_suite_covers_the_twelve_domains(self):
        suite = read("KagiStore/Features/Settings/Diagnostics/SelfTestSuite.swift")
        for check in (
            "routeRegistration",
            "deepLinkParsing",
            "zipRoundTrip",
            "feedParsing",
            "signingPlan",
            "installGuidance",
            "operatingSystemWindow",
            "afcFraming",
            "loopbackCrypto",
            "loopbackReflection",
            "cooldownWindow",
            "gpxParsing",
            "backupVault",
            "transferRouter",
            "keychainStorage",
        ):
            with self.subTest(check=check):
                self.assertIn(check, suite)

    def test_the_runner_streams_and_is_reachable(self):
        runner = read("KagiStore/Features/Settings/Diagnostics/SelfTestRunnerView.swift")
        self.assertIn("for index in rows.indices", runner)
        self.assertIn("await Task.yield()", runner)
        settings = read("KagiStore/Features/Settings/SettingsView.swift")
        self.assertIn("SelfTestRunnerView()", settings)
        destination = settings[settings.index("SelfTestRunnerView()") :]
        self.assertIn(".kagiEnvironment()", destination[: destination.index("}") + 1])

    def test_the_probe_runs_a_real_handshake(self):
        probe = read("KagiStoreKit/Sources/OnDevice/Loopback/LoopbackTunnelProbe.swift")
        self.assertIn("handshakeRoundTrips", probe)
        self.assertIn("responder.handle(", probe)

    def test_no_self_test_touches_the_network(self):
        suite = read("KagiStore/Features/Settings/Diagnostics/SelfTestSuite.swift")
        for banned in ("URLSession", "https://api", "NWConnection"):
            with self.subTest(banned=banned):
                self.assertNotIn(banned, suite)


class ControlCentreTests(unittest.TestCase):
    def test_the_five_controls_exist_and_are_ios_18_gated(self):
        controls = read("Extensions/Widgets/Controls/KagiStoreControlCentre.swift")
        self.assertEqual(controls.count("ControlWidget {"), 5)
        self.assertEqual(
            controls.count("@available(iOSApplicationExtension 18.0, *)"),
            5,
            "every control must be gated, not silently inert on iOS 17",
        )
        for kind in (
            "com.kagistore.control.search",
            "com.kagistore.control.import-ipa",
            "com.kagistore.control.download-copied-link",
            "com.kagistore.control.sign-latest-ipa",
            "com.kagistore.control.certificate-expiry",
        ):
            with self.subTest(kind=kind):
                self.assertIn(kind, controls)

    def test_the_widget_target_compiles_the_folder(self):
        project = read("project.yml")
        self.assertIn("path: Extensions/Widgets", project)


class NoLeftoversTests(unittest.TestCase):
    def test_no_reference_checkout_is_left_in_the_tree(self):
        offenders = []
        for path in REPO_ROOT.rglob("*"):
            if ".git" in path.parts or not path.is_file():
                continue
            if path.suffix not in {".swift", ".py", ".md", ".yml", ".json"}:
                continue
            # This file names the patterns it forbids, which is not a leftover.
            if path.name == "test_master_port.py":
                continue
            text = path.read_text(encoding="utf-8", errors="ignore")
            if re.search(r"/tmp/ref-repos|origin/master:KagiStoreCore", text):
                offenders.append(str(path.relative_to(REPO_ROOT)))
        self.assertEqual(offenders, [])


if __name__ == "__main__":
    unittest.main()
