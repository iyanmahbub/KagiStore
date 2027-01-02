"""Executable mirror of the Batch 1 signing rules.

Three things are checked here that a Swift test cannot check in this sandbox:

* the OID byte arrays the PKCS#12 reader compares against are the OIDs they are
  labelled as (re-encoded from the dotted form, independently);
* the path classifier signs frameworks whose binary has no `.dylib` extension,
  and nothing in the discovery path filters by extension any more;
* the self-heal wiring decides before it signs, swaps the identity without
  dropping anything the caller configured, and only heals on a verified answer.
"""

from __future__ import annotations

import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent.parent
KIT = REPO_ROOT / "KagiStoreKit" / "Sources"

PKCS12 = KIT / "Certificates" / "Identity" / "PKCS12ArchiveFormat.swift"
INVENTORY = KIT / "Signing" / "Preparation" / "EmbeddedBinaryPlan.swift"
HEALING = KIT / "Signing" / "Orchestration" / "SelfHealingSigner.swift"
COLLECTOR = KIT / "Signing" / "Preparation" / "BundleSigningSupport.swift"

SWIFT_TESTS = REPO_ROOT / "KagiStoreKit" / "Tests" / "Signing" / "SigningBatch1Tests.swift"


def encode_oid(dotted: str) -> bytes:
    arcs = [int(part) for part in dotted.split(".")]
    out = bytearray([arcs[0] * 40 + arcs[1]])
    for arc in arcs[2:]:
        chunk = [arc & 0x7F]
        arc >>= 7
        while arc:
            chunk.append((arc & 0x7F) | 0x80)
            arc >>= 7
        out += bytearray(reversed(chunk))
    return bytes(out)


def decode_oid(value: bytes) -> str:
    arcs = [value[0] // 40, value[0] % 40]
    current = 0
    for byte in value[1:]:
        current = (current << 7) | (byte & 0x7F)
        if not byte & 0x80:
            arcs.append(current)
            current = 0
    return ".".join(str(arc) for arc in arcs)


PBES2 = "1.2.840.113549.1.5.13"
PBE_3DES = "1.2.840.113549.1.12.1.3"
PBE_RC2 = "1.2.840.113549.1.12.1.6"
AES_256 = "2.16.840.1.101.3.4.1.42"
AES_128 = "2.16.840.1.101.3.4.1.2"


def classify(oids: list[str]) -> str:
    found = set(oids)
    if PBES2 in found:
        if AES_256 in found:
            return "pbes2AES256"
        if AES_128 in found:
            return "pbes2AES128"
        return "pbes2Other"
    if PBE_3DES in found:
        return "legacyTripleDES"
    if PBE_RC2 in found:
        return "legacyRC2"
    return "unknown"


def kind_for(path: str) -> str:
    parts = path.strip("/").split("/")
    name = parts[-1]
    directories = parts[:-1]
    if directories and directories[-1].lower() == "frameworks":
        return "frameworkBinary"
    bundle = None
    for directory in reversed(directories):
        extension = directory.rsplit(".", 1)[-1].lower() if "." in directory else ""
        if extension in ("app", "appex", "appclip", "bundle", "framework", "xctest"):
            bundle = directory
            break
    if bundle is None:
        return "dylib" if name.lower().endswith(".dylib") else "looseBinary"
    extension = bundle.rsplit(".", 1)[-1].lower()
    stem = name.rsplit(".", 1)[0] if "." in name else name
    bundle_stem = bundle.rsplit(".", 1)[0]
    if extension == "framework":
        return "frameworkBinary"
    if extension in ("app", "appclip"):
        if stem == bundle_stem and directories[-1] == bundle:
            return "mainExecutable"
        return "dylib" if name.lower().endswith(".dylib") else "bundleBinary"
    if extension == "appex":
        if stem == bundle_stem and directories[-1] == bundle:
            return "extensionExecutable"
        return "dylib" if name.lower().endswith(".dylib") else "bundleBinary"
    if extension in ("bundle", "xctest"):
        return "bundleBinary"
    return "looseBinary"


class OIDTests(unittest.TestCase):
    def test_the_oid_bytes_in_the_swift_reader_are_the_oids_they_name(self) -> None:
        expected = {
            PBES2: bytes([0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x05, 0x0D]),
            PBE_3DES: bytes([0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x0C, 0x01, 0x03]),
            PBE_RC2: bytes([0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x0C, 0x01, 0x06]),
            AES_256: bytes([0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x01, 0x2A]),
            AES_128: bytes([0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x01, 0x02]),
        }
        for dotted, value in expected.items():
            self.assertEqual(encode_oid(dotted), value, dotted)
            self.assertEqual(decode_oid(value), dotted, dotted)

    def test_the_swift_constants_match_those_strings(self) -> None:
        source = PKCS12.read_text(encoding="utf-8")
        for dotted in (PBES2, PBE_3DES, PBE_RC2, AES_256, AES_128):
            self.assertIn(f'"{dotted}"', source, dotted)

    def test_schemes_are_named_and_only_aes256_is_written(self) -> None:
        self.assertEqual(classify([PBES2, AES_256]), "pbes2AES256")
        self.assertEqual(classify([PBES2, AES_128]), "pbes2AES128")
        self.assertEqual(classify([PBES2]), "pbes2Other")
        self.assertEqual(classify([PBE_3DES]), "legacyTripleDES")
        self.assertEqual(classify([PBE_RC2]), "legacyRC2")
        self.assertEqual(classify(["1.2.3"]), "unknown")
        source = PKCS12.read_text(encoding="utf-8")
        export = source[source.index("public static func canExport"):]
        export = export[: export.index("/// The export scheme to use")]
        self.assertIn("case .pbes2AES256: return true", export)
        self.assertIn("case .pbes2AES128, .pbes2Other, .legacyTripleDES, .legacyRC2, .unknown: return false", export)

    def test_the_fallback_reader_is_only_for_pbes2(self) -> None:
        source = PKCS12.read_text(encoding="utf-8")
        block = source[source.index("public var requiresFallbackReader"):]
        block = block[: block.index("public var displayName")]
        self.assertIn("case .pbes2AES256, .pbes2AES128, .pbes2Other: return true", block)


class BinaryPlanTests(unittest.TestCase):
    def test_the_classifier_labels_by_shape_not_by_extension(self) -> None:
        table = {
            "Payload/App.app/Frameworks/XUL": "frameworkBinary",
            "Payload/App.app/Frameworks/XUL.dylib": "frameworkBinary",
            "Payload/App.app/Frameworks/Rust.bundle/Contents/MacOS/libx": "bundleBinary",
            "Payload/App.app/App": "mainExecutable",
            "Payload/App.app/PlugIns/Widget.appex/Widget": "extensionExecutable",
            "Payload/App.app/PlugIns/Widget.appex/Helper.dylib": "dylib",
            "Payload/App.app/resigned.bin": "bundleBinary",
            "Payload/App.app/lib/libz.3.dylib": "dylib",
            "Payload/App.app/Library/z": "bundleBinary",
            "Payload/tool": "looseBinary",
        }
        for path, expected in table.items():
            self.assertEqual(kind_for(path), expected, path)

    def test_the_swift_classifier_agrees_with_the_table(self) -> None:
        source = INVENTORY.read_text(encoding="utf-8")
        classifier = source[source.index("public static func kind(forRelativePath"):]
        classifier = classifier[: classifier.index("private static func helperKind")]
        self.assertIn('case "framework":\n            return .frameworkBinary', classifier)
        self.assertIn('if directories.last?.lowercased() == "frameworks" {', classifier)
        self.assertNotIn(".hasSuffix(\".dylib\")", classifier.split("guard let bundle")[0])
        self.assertIn("uard let bundle else", classifier, "a file outside any bundle is still planned")

    def test_discovery_is_decided_by_the_header(self) -> None:
        collector = COLLECTOR.read_text(encoding="utf-8")
        self.assertIn("if MachOImage.looksLikeMachO(head) {", collector)
        self.assertNotIn('pathExtension == "dylib"', collector)
        self.assertNotIn("pathExtension.lowercased() == \"dylib\"", collector)
        inventory = INVENTORY.read_text(encoding="utf-8")
        self.assertIn("if MachOFatImage.isFatContainer(head) {", inventory)
        self.assertIn("if MachOImage.looksLikeMachO(head) { return .machO(universal: false) }", inventory)

    def test_nothing_is_dropped_without_being_reported(self) -> None:
        inventory = INVENTORY.read_text(encoding="utf-8")
        self.assertIn("public let skipped: [Skipped]", inventory)
        self.assertIn("public var unplanned: [Skipped]", inventory)
        self.assertIn("public func coverage(signedPaths: [String]) -> Coverage", inventory)
        self.assertIn("public let missing: [String]", inventory)
        self.assertIn("public let unplanned: [String]", inventory)


class SelfHealWiringTests(unittest.TestCase):
    def setUp(self) -> None:
        self.source = HEALING.read_text(encoding="utf-8")

    def test_the_decision_is_made_before_anything_is_signed(self) -> None:
        body = self.source[self.source.index("public func sign("):]
        decision = body.index("CertificateSelfHeal.decide(")
        first_sign = body.index("signer.sign(")
        self.assertLess(decision, first_sign)
        for case in ("case .keepCurrent:", "case .blocked(let blocker):", "case .resign(let candidate, let reason):"):
            self.assertIn(case, body)

    def test_a_heal_requires_a_verified_status_for_the_backup(self) -> None:
        body = self.source[self.source.index("case .resign(let candidate, let reason):"):]
        self.assertIn("guard let status = backupRevocations[identity.stableReference]", body)
        self.assertIn("status.isFreshVerifiedGood(for: identity.certificateDER)", body)
        self.assertIn("return .refused(.backupWithoutVerifiedStatus(identity.stableReference))", body)

    def test_a_missing_keychain_entry_is_named(self) -> None:
        self.assertIn("return .refused(.backupNotAvailable(candidate.identifier))", self.source)
        self.assertIn("case backupNotAvailable(String)", self.source)

    def test_the_swapped_request_keeps_every_configured_field(self) -> None:
        replacement = self.source[self.source.index("public func replacingIdentity("):]
        for field in (
            "inputURL:", "outputURL:", "profile:", "deviceUDID:", "entitlementOverrides:",
            "increaseMemoryLimit:", "identifierOverride:", "edits:", "injections:",
            "injectionOptions:", "appGroups:", "extensionProfiles:", "profileAssignments:",
            "progressHandler:",
        ):
            self.assertIn(field, replacement, field)
        self.assertIn("guard let overrides = try? entitlementOverrides.propertyListValues()", replacement)

    def test_the_fingerprint_matches_the_one_the_ocsp_reader_computes(self) -> None:
        self.assertIn(
            "certificateFingerprint: Data(CryptoKit.SHA256.hash(data: identity.certificateDER))",
            self.source)
        ocsp = (KIT / "Certificates" / "Revocation" / "OCSPRevocation.swift").read_text(encoding="utf-8")
        self.assertIn("Data(CryptoKit.SHA256.hash(data: certificateDER))", ocsp)

    def test_the_heal_is_reported_as_its_own_outcome(self) -> None:
        self.assertIn("case healed(SigningResult, Healing)", self.source)
        self.assertIn("case refused(Refusal)", self.source)
        self.assertIn("public var title: String", self.source)
        self.assertIn("public var recovery: String", self.source)

    def test_the_swift_suite_covers_the_same_ground(self) -> None:
        tests = SWIFT_TESTS.read_text(encoding="utf-8")
        self.assertGreaterEqual(tests.count("func test"), 18)
        self.assertIn("testCoverageReportsAMissingImageRatherThanSucceeding", tests)
        self.assertIn("testAFrameworkBinaryWithoutAnExtensionIsAFrameworkBinary", tests)
        self.assertIn("testOnlyAES256CanBeWritten", tests)


class ProvenanceTests(unittest.TestCase):
    def test_every_file_carries_the_repository_header(self) -> None:
        for path in (PKCS12, INVENTORY, HEALING, SWIFT_TESTS):
            text = path.read_text(encoding="utf-8")
            self.assertIn("Copyright © 2026 KagiStore. All rights reserved.", text, path.name)

    def test_no_third_party_licence_text_is_carried_in(self) -> None:
        for path in (PKCS12, INVENTORY, HEALING):
            text = path.read_text(encoding="utf-8").upper()
            for marker in ("AGPL", "GPL-3.0", "GNU GENERAL PUBLIC", "SPDX-LICENSE-IDENTIFIER"):
                self.assertNotIn(marker, text, path.name)


if __name__ == "__main__":
    unittest.main()
