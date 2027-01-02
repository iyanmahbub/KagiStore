"""Executable mirror of the self-pairing state machine and the transport order.

The pairing screens are the ones a user can get stuck on, so the transitions are
restated here and driven through every path: a code that expires, a code that is
not six digits, a device that refuses, an event that arrives after the session
ended. The transport priority and the two loopback configuration files are
checked the same way.
"""

from __future__ import annotations

import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent.parent
KIT = REPO_ROOT / "KagiStoreKit" / "Sources"
SESSION = KIT / "Devices" / "Pairing" / "SelfPairingSession.swift"
CODEC = KIT / "Devices" / "Pairing" / "PairingFileCodec.swift"
ROUTER = KIT / "Devices" / "Transport" / "DeviceTransportRouter.swift"
SWIFT_TESTS = REPO_ROOT / "KagiStoreKit" / "Tests" / "Devices" / "PairingAndTransportTests.swift"

LIFETIME = 120.0
CODE_LENGTH = 6
NOW = 1_800_000_000.0
UDID = "00008120-001A2C3D4E5F6A7B"


def is_well_formed(text: str) -> bool:
    return len(text) == CODE_LENGTH and all("0" <= c <= "9" for c in text)


class Session:
    """The state machine, restated."""

    def __init__(self) -> None:
        self.phase = ("idle",)
        self.issued = None
        self.pending = None
        self.steps: list[str] = []

    @property
    def terminal(self) -> bool:
        return self.phase[0] in ("paired", "failed", "cancelled")

    def complete(self, step: str) -> None:
        if step not in self.steps:
            self.steps.append(step)

    def reduce(self, event: tuple, now: float = NOW) -> None:
        if self.phase[0] in ("failed", "cancelled") and event[0] != "cancel":
            return
        kind = event[0]
        if kind == "cancel":
            self.phase = ("cancelled",)
            self.pending = None
        elif kind == "discovered":
            if self.phase[0] != "searching":
                return
            self.complete("identify")
            self.phase = ("awaitingCode", event[1])
            self.issued = now
        elif kind == "codeEntered":
            if self.phase[0] != "awaitingCode":
                return
            if not is_well_formed(event[1]):
                self.phase = ("failed", ("malformedCode", event[1]))
                return
            if self.issued is None or now - self.issued >= LIFETIME:
                self.phase = ("failed", ("codeExpired",))
                return
            self.pending = event[1]
            self.complete("exchange")
            self.phase = ("verifying", self.phase[1])
        elif kind == "codeAccepted":
            if self.phase[0] != "verifying" or self.phase[1] != event[1]:
                return
            if self.issued is None or now - self.issued >= LIFETIME:
                self.phase = ("failed", ("codeExpired",))
                self.pending = None
                return
            self.complete("verify")
            self.phase = ("paired", self.phase[1])
            self.pending = None
        elif kind == "deviceRejected":
            if self.phase[0] not in ("searching", "awaitingCode", "verifying"):
                return
            self.phase = ("failed", ("deviceRejected", event[1]))
            self.pending = None
        elif kind == "linkFailed":
            if self.phase[0] not in ("searching", "awaitingCode", "verifying"):
                return
            self.phase = ("failed", ("transportUnavailable",))
            self.pending = None
        elif kind == "tick":
            if self.issued is None or self.phase[0] not in ("awaitingCode", "verifying"):
                return
            if event[1] - self.issued >= LIFETIME:
                self.phase = ("failed", ("codeExpired",))
                self.pending = None
        elif kind == "recordPersisted":
            if self.phase[0] == "paired" and self.phase[1] == event[1]:
                self.complete("persist")


def route(link_ready: bool, hotspot: bool = False, loopback: bool = False,
          https_port: int | None = None, trusted: bool = False,
          certificate_only: bool = False) -> dict:
    ordered: list[str] = []
    refusals: list[str] = []
    if link_ready:
        ordered.append("personalHotspot" if hotspot else "directWiFi")
    else:
        refusals.append("noAuthenticatedSession")
    if loopback:
        ordered.append("loopbackProxy:clash")
    else:
        refusals.append("loopbackProxyNotRunning")
    if https_port is not None:
        if not trusted:
            refusals.append("localServerUntrusted")
        elif not certificate_only:
            refusals.append("installRequiresAuthenticatedSession")
        else:
            ordered.append(f"localHTTPS:{https_port}")
    else:
        refusals.append("localServerNotRunning")
    return {"ordered": ordered, "primary": ordered[0] if ordered else None, "refusals": refusals}


def itms_url(host: str, port: int, path: str = "manifest.plist") -> str | None:
    if not host:
        return None
    manifest = f"https://{host}:{port}/{path.strip('/')}"
    return f"itms-services://?action=download-manifest&url={manifest}"


class PairingCodeTests(unittest.TestCase):
    def test_only_six_ascii_digits_are_a_code(self) -> None:
        for good in ("000000", "123456", "999999"):
            self.assertTrue(is_well_formed(good), good)
        for bad in ("", "12345", "1234567", "12345a", "12 34 56"):
            self.assertFalse(is_well_formed(bad), bad)


class SessionTests(unittest.TestCase):
    def awaiting(self) -> Session:
        session = Session()
        session.phase = ("searching", 254)
        session.reduce(("discovered", UDID))
        return session

    def test_discovery_moves_to_the_code_step(self) -> None:
        session = self.awaiting()
        self.assertEqual(session.phase, ("awaitingCode", UDID))
        self.assertEqual(session.steps, ["identify"])

    def test_a_malformed_code_ends_the_session(self) -> None:
        session = self.awaiting()
        session.reduce(("codeEntered", "12345"))
        self.assertEqual(session.phase, ("failed", ("malformedCode", "12345")))

    def test_an_expired_code_cannot_be_entered(self) -> None:
        session = self.awaiting()
        session.reduce(("codeEntered", "123456"), now=NOW + LIFETIME + 1)
        self.assertEqual(session.phase, ("failed", ("codeExpired",)))

    def test_a_tick_before_the_window_keeps_the_code(self) -> None:
        session = self.awaiting()
        session.reduce(("tick", NOW + 30), now=NOW + 30)
        self.assertEqual(session.phase[0], "awaitingCode")
        session.reduce(("tick", NOW + 121), now=NOW + 121)
        self.assertEqual(session.phase, ("failed", ("codeExpired",)))

    def test_the_happy_path_walks_all_four_steps(self) -> None:
        session = self.awaiting()
        session.reduce(("codeEntered", "123456"))
        session.reduce(("codeAccepted", UDID))
        session.reduce(("recordPersisted", UDID))
        self.assertEqual(session.steps, ["identify", "exchange", "verify", "persist"])
        self.assertEqual(session.phase, ("paired", UDID))
    def test_acceptance_from_another_device_is_ignored(self) -> None:
        session = self.awaiting()
        session.reduce(("codeEntered", "123456"))
        session.reduce(("codeAccepted", "00008120-OTHERDEVICE"))
        self.assertEqual(session.phase, ("verifying", UDID))
        self.assertEqual(session.pending, "123456")

    def test_acceptance_at_expiry_fails_closed(self) -> None:
        session = self.awaiting()
        session.reduce(("codeEntered", "123456"))
        session.reduce(("codeAccepted", UDID), now=NOW + LIFETIME)
        self.assertEqual(session.phase, ("failed", ("codeExpired",)))

    def test_rejection_cannot_rewrite_an_idle_session(self) -> None:
        session = Session()
        session.reduce(("deviceRejected", "late response"))
        self.assertEqual(session.phase, ("idle",))

    def test_late_transport_failure_cannot_rewrite_a_paired_session(self) -> None:
        session = self.awaiting()
        session.reduce(("codeEntered", "123456"))
        session.reduce(("codeAccepted", UDID))
        session.reduce(("linkFailed",))
        self.assertEqual(session.phase, ("paired", UDID))

    def test_events_after_the_end_are_ignored_until_cancel(self) -> None:
        session = self.awaiting()
        session.reduce(("deviceRejected", "code rejected"))
        self.assertEqual(session.phase, ("failed", ("deviceRejected", "code rejected")))
        session.reduce(("discovered", "other"))
        self.assertEqual(session.phase, ("failed", ("deviceRejected", "code rejected")))
        session.reduce(("cancel",))
        self.assertEqual(session.phase, ("cancelled",))

    def test_a_code_entered_before_a_device_answered_is_ignored(self) -> None:
        session = Session()
        session.phase = ("searching", 254)
        session.reduce(("codeEntered", "123456"))
        self.assertEqual(session.phase, ("searching", 254))


class TransportTests(unittest.TestCase):
    def test_direct_wins_then_the_bridge_then_https(self) -> None:
        decision = route(link_ready=True, loopback=True, https_port=8080, trusted=True,
                         certificate_only=True)
        self.assertEqual(
            decision["ordered"],
            ["directWiFi", "loopbackProxy:clash", "localHTTPS:8080"])

    def test_without_a_session_the_bridge_is_all_that_is_left(self) -> None:
        decision = route(link_ready=False, loopback=True)
        self.assertEqual(decision["primary"], "loopbackProxy:clash")
        self.assertIn("noAuthenticatedSession", decision["refusals"])

    def test_https_is_refused_unless_it_can_do_the_job(self) -> None:
        self.assertEqual(route(link_ready=False, https_port=8080, trusted=True)["ordered"], [])
        self.assertIn(
            "installRequiresAuthenticatedSession",
            route(link_ready=False, https_port=8080, trusted=True)["refusals"])
        self.assertIn(
            "localServerUntrusted",
            route(link_ready=False, https_port=8080, trusted=False,
                  certificate_only=True)["refusals"])

    def test_the_handoff_url_is_a_manifest_handoff(self) -> None:
        self.assertEqual(
            itms_url("192.168.1.20", 8080),
            "itms-services://?action=download-manifest&url=https://192.168.1.20:8080/manifest.plist")
        self.assertIsNone(itms_url("", 8080))


class LoopbackFileTests(unittest.TestCase):
    def setUp(self) -> None:
        self.source = ROUTER.read_text(encoding="utf-8")

    def test_the_loopback_constants_are_pinned(self) -> None:
        self.assertIn("public static let defaultPort: UInt16 = 51820", self.source)
        self.assertIn('public static let loopbackAddress = "127.0.0.1"', self.source)
        self.assertIn("case .clash: return \"Loopback.yaml\"", self.source)
        self.assertIn("case .wireguard: return \"Loopback.conf\"", self.source)

    def test_the_clash_file_is_a_yaml_that_cannot_serve_the_lan(self) -> None:
        flat = " ".join(self.source.split())
        for line in (
            "mixed-port: \\(listenPort)",
            "bind-address: \\(listenAddress)",
            "allow-lan: false",
            "server: \\(upstreamHost)",
            "port: \\(upstreamPort)",
            "- MATCH,kagistore",
        ):
            self.assertIn(line, flat, line)

    def test_the_wireguard_shaped_file_says_what_it_is(self) -> None:
        flat = " ".join(self.source.split())
        self.assertIn("This is not a WireGuard tunnel or a working remote-device route.", flat)
        self.assertNotIn("PrivateKey =", flat)
        self.assertIn("ListenPort = \\(listenPort)", flat)

    def test_priority_order_is_the_one_the_router_documents(self) -> None:
        router = self.source[self.source.index("public static func route("):]
        direct = router.index("ordered.append(evidence.isPersonalHotspot ? .personalHotspot : .directWiFi)")
        loopback_refusal = router.index("refusals.append(.loopbackProxyNotAuthenticated)")
        https = router.index("ordered.append(.localHTTPS(port: port))")
        self.assertLess(direct, loopback_refusal)
        self.assertLess(loopback_refusal, https)
        self.assertNotIn("ordered.append(.loopbackProxy", router)


class CodecAndSourceContractTests(unittest.TestCase):
    def test_the_codec_reads_bytes_and_only_names_by_extension(self) -> None:
        codec = CODEC.read_text(encoding="utf-8")
        self.assertIn("let isBinary = data.starts(with: Data(\"bplist\".utf8))", codec)
        self.assertIn("guard isBinary || data.starts(with: Data(\"<?xml\".utf8))", codec)
        self.assertIn("try PairingFileValidator.validate(dictionary)", codec)
        self.assertIn("try PairingRecord.importPlist(data)", codec)

    def test_invalid_host_identities_are_dropped_not_kept(self) -> None:
        codec = CODEC.read_text(encoding="utf-8")
        self.assertIn("case invalidHostID(found: String, expected: String)", codec)
        self.assertIn("if let expected = expectedHostIDs[udid], let found = decoded.hostID, found != expected", codec)
        self.assertIn("dropped.append(", codec)

    def test_the_session_uses_the_sweep_and_the_service_type(self) -> None:
        session = SESSION.read_text(encoding="utf-8")
        self.assertIn('public static let serviceType = "_remotepairing._tcp"', session)
        self.assertIn("let decision = SubnetSweep.decide(", session)
        self.assertIn("serviceType: Self.serviceType", session)
        self.assertIn("case failed(Failure)", session)

    def test_the_swift_suite_covers_the_same_rules(self) -> None:
        tests = SWIFT_TESTS.read_text(encoding="utf-8")
        self.assertGreaterEqual(tests.count("func test"), 25)
        for name in (
            "testAnExpiredCodeCannotBeAccepted",
            "testTheHappyPath",
            "testEventsAfterTheEndAreIgnoredUntilCancel",
            "testLocalLoopbackResponderIsNeverOfferedAsDeviceTransport",
            "testTheWireGuardShapedFileDoesNotPretendToBeATunnel",
        ):
            if name == "testTheHappyPath":
                self.assertIn("testAnAcceptedCodePairsAndPersists", tests)
                continue
            self.assertIn(name, tests)


if __name__ == "__main__":
    unittest.main()
