"""Executable mirror of the subnet-sweep rules.

The Swift planner cannot be compiled in this sandbox, so the arithmetic it
relies on — prefix masking, host counting, ascending targets, exclusion and
paging — is restated here from the specification and checked. Where the two
could drift, the Swift source is read as text and pinned: the constants, the
refusal order and the loop bounds.
"""

from __future__ import annotations

import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent.parent
SWIFT = REPO_ROOT / "KagiStoreKit" / "Sources" / "Devices" / "Discovery" / "SubnetSweep.swift"
SWIFT_TESTS = REPO_ROOT / "KagiStoreKit" / "Tests" / "Devices" / "SubnetSweepTests.swift"

MAXIMUM_HOSTS = 4_096
BROADEST_PREFIX = 16
DEFAULT_LIMIT = 254


def parse(text: str) -> int | None:
    parts = text.strip().split(".")
    if len(parts) != 4:
        return None
    value = 0
    for part in parts:
        if not part or len(part) > 3 or not part.isdigit() or not part.isascii():
            return None
        octet = int(part)
        if octet > 255:
            return None
        value = (value << 8) | octet
    return value


def dotted(value: int) -> str:
    return ".".join(str((value >> shift) & 0xFF) for shift in (24, 16, 8, 0))


def mask(prefix: int) -> int:
    if prefix <= 0:
        return 0
    if prefix >= 32:
        return 0xFFFFFFFF
    return (0xFFFFFFFF << (32 - prefix)) & 0xFFFFFFFF


def host_count(prefix: int) -> int:
    return max(0, (1 << (32 - prefix)) - 2)


def is_service_type(text: str) -> bool:
    parts = text.split(".")
    if len(parts) != 2:
        return False
    name, transport = parts
    if len(name) < 2 or not name.startswith("_"):
        return False
    if not all(c.isascii() and (c.isalnum() or c in "-_") for c in name):
        return False
    return transport in ("_tcp", "_udp")


def decide(
    address: str,
    prefix: int,
    excluding: list[str] | None = None,
    limit: int = DEFAULT_LIMIT,
    service_type: str = "_remotepairing._tcp",
) -> dict:
    excluding = excluding or []
    local = parse(address)
    if local is None:
        return {"refuse": ("notAnAddress", address)}
    if prefix < BROADEST_PREFIX or prefix > 32:
        return {"refuse": ("prefixOutOfRange", prefix)}
    network = local & mask(prefix)
    broadcast = network | (~mask(prefix) & 0xFFFFFFFF)
    hosts = host_count(prefix)
    if hosts <= 0:
        return {"refuse": ("noHosts", prefix)}
    if hosts > MAXIMUM_HOSTS:
        return {"refuse": ("tooBroad", hosts, MAXIMUM_HOSTS)}
    if limit < 1 or limit > MAXIMUM_HOSTS:
        return {"refuse": ("limitOutOfRange", limit, MAXIMUM_HOSTS)}
    if not is_service_type(service_type):
        return {"refuse": ("malformedServiceType", service_type)}

    excluded, ignored = set(), []
    for entry in excluding:
        parsed = parse(entry)
        if parsed is None:
            ignored.append(entry)
        else:
            excluded.add(parsed)

    targets, over_limit, excluded_count = [], 0, 0
    for address_value in range(network + 1, broadcast):
        if address_value in excluded:
            excluded_count += 1
        elif len(targets) < limit:
            targets.append(address_value)
        else:
            over_limit += 1

    if not targets:
        return {"refuse": ("everythingExcluded", hosts)}

    return {
        "subnet": f"{dotted(network)}/{prefix}",
        "targets": [dotted(t) for t in targets],
        "omitted": over_limit,
        "excluded": excluded_count,
        "ignored": ignored,
        "complete": over_limit == 0,
        "query": service_type + ".local",
    }


class ArithmeticTests(unittest.TestCase):
    def test_dotted_quads_round_trip(self) -> None:
        self.assertEqual(parse("192.168.1.20"), 3232235796)
        self.assertEqual(dotted(3232235796), "192.168.1.20")
        self.assertEqual(dotted(0), "0.0.0.0")
        self.assertEqual(dotted(0xFFFFFFFF), "255.255.255.255")

    def test_only_dotted_quads_are_accepted(self) -> None:
        for text in [
            "192.168.1", "192.168.1.", "192.168.1.256", "192.168.1.-1",
            "192.168.1.a", "192.168.1.1.1", "", " ", "0x7f.0.0.1", "192.168.1.0001",
        ]:
            self.assertIsNone(parse(text), text)

    def test_host_counts_match_the_network_math(self) -> None:
        self.assertEqual(host_count(24), 254)
        self.assertEqual(host_count(28), 14)
        self.assertEqual(host_count(30), 2)
        self.assertEqual(host_count(31), 0)
        self.assertEqual(host_count(32), 0)
        self.assertEqual(host_count(20), 4094)
        self.assertEqual(host_count(16), 65534)


class PlanTests(unittest.TestCase):
    def test_a_slash_24_asks_every_host_it_promises(self) -> None:
        plan = decide("192.168.1.20", 24)
        self.assertEqual(plan["subnet"], "192.168.1.0/24")
        self.assertEqual(len(plan["targets"]), 254)
        self.assertEqual(plan["targets"][0], "192.168.1.1")
        self.assertEqual(plan["targets"][-1], "192.168.1.254")
        self.assertEqual(plan["omitted"], 0)
        self.assertTrue(plan["complete"])
        self.assertEqual(plan["query"], "_remotepairing._tcp.local")

    def test_the_targets_are_ascending_and_inside_the_subnet(self) -> None:
        plan = decide("10.1.2.3", 28)
        self.assertEqual(plan["targets"], [f"10.1.2.{i}" for i in range(1, 15)])
        numeric = [parse(t) for t in plan["targets"]]
        self.assertEqual(numeric, sorted(numeric))
        self.assertNotIn("10.1.2.0", plan["targets"])
        self.assertNotIn("10.1.2.15", plan["targets"])

    def test_excluding_this_device_is_not_an_omission(self) -> None:
        plan = decide("192.168.1.20", 24, excluding=["192.168.1.20"])
        self.assertEqual(len(plan["targets"]), 253)
        self.assertEqual(plan["excluded"], 1)
        self.assertEqual(plan["omitted"], 0)
        self.assertTrue(plan["complete"])
        self.assertNotIn("192.168.1.20", plan["targets"])

    def test_the_limit_leaves_the_rest_for_the_next_sweep(self) -> None:
        plan = decide("192.168.1.20", 24, excluding=["192.168.1.20"], limit=100)
        self.assertEqual(len(plan["targets"]), 100)
        self.assertEqual(plan["omitted"], 153)
        self.assertFalse(plan["complete"])

    def test_an_unparsable_exclusion_is_reported_not_applied(self) -> None:
        plan = decide("192.168.1.20", 24, excluding=["printer.local", "192.168.1.20"])
        self.assertEqual(plan["ignored"], ["printer.local"])
        self.assertEqual(plan["excluded"], 1)
        self.assertEqual(len(plan["targets"]), 253)

    def test_a_slash_20_is_capped_at_the_default_limit(self) -> None:
        plan = decide("10.1.2.3", 20)
        self.assertEqual(plan["subnet"], "10.1.0.0/20")
        self.assertEqual(len(plan["targets"]), 254)
        self.assertEqual(plan["omitted"], 3840)

    def test_paging_covers_the_plan_exactly_once(self) -> None:
        targets = decide("192.168.1.20", 24)["targets"]
        for size in (1, 7, 100, 254, 255):
            pages = [targets[i : i + size] for i in range(0, len(targets), size)]
            self.assertEqual([t for page in pages for t in page], targets)
            self.assertEqual(len(pages), (len(targets) + size - 1) // size)


class RefusalTests(unittest.TestCase):
    def test_refusals_are_typed_and_ordered(self) -> None:
        self.assertEqual(decide("kitchen", 24)["refuse"], ("notAnAddress", "kitchen"))
        self.assertEqual(decide("192.168.1.20", 8)["refuse"], ("prefixOutOfRange", 8))
        self.assertEqual(decide("192.168.1.20", 15)["refuse"], ("prefixOutOfRange", 15))
        self.assertEqual(decide("192.168.1.20", 16)["refuse"], ("tooBroad", 65534, 4096))
        self.assertEqual(decide("192.168.1.20", 31)["refuse"], ("noHosts", 31))
        self.assertEqual(decide("192.168.1.20", 32)["refuse"], ("noHosts", 32))
        self.assertEqual(decide("192.168.1.20", 33)["refuse"], ("prefixOutOfRange", 33))
        self.assertEqual(decide("192.168.1.20", 24, limit=0)["refuse"], ("limitOutOfRange", 0, 4096))
        self.assertEqual(
            decide("192.168.1.20", 24, limit=4097)["refuse"], ("limitOutOfRange", 4097, 4096))
        self.assertEqual(
            decide("192.168.1.20", 24, service_type="remotepairing._tcp")["refuse"],
            ("malformedServiceType", "remotepairing._tcp"))

    def test_everything_excluded_is_a_refusal_not_an_empty_sweep(self) -> None:
        plan = decide("192.168.1.20", 24, excluding=[f"192.168.1.{i}" for i in range(1, 255)])
        self.assertEqual(plan["refuse"], ("everythingExcluded", 254))

    def test_service_types_are_shaped(self) -> None:
        for good in ("_remotepairing._tcp", "_http._tcp", "_raop._udp"):
            self.assertTrue(is_service_type(good), good)
        for bad in ("remotepairing._tcp", "_remotepairing", "_remote.pairing._tcp",
                    "_._tcp", "_x._sctp"):
            self.assertFalse(is_service_type(bad), bad)


class SwiftSourceContractTests(unittest.TestCase):
    def setUp(self) -> None:
        self.source = SWIFT.read_text(encoding="utf-8")

    def test_the_constants_are_the_ones_tested_here(self) -> None:
        self.assertIn("public static let maximumHosts = 4_096", self.source)
        self.assertIn("public static let broadestPrefix = 16", self.source)
        self.assertIn("guard prefixLength >= broadestPrefix, prefixLength <= 32 else", self.source)
        self.assertIn("public static let defaultLimit = 254", self.source)

    def test_the_refusal_order_puts_the_address_before_the_range(self) -> None:
        decide = self.source[self.source.index("public static func decide("):]
        order = [
            decide.index("return .refuse(.notAnAddress(address))"),
            decide.index("return .refuse(.prefixOutOfRange(prefixLength))"),
            decide.index("return .refuse(.noHosts(prefixLength: prefixLength))"),
            decide.index("return .refuse(.tooBroad(hosts: hosts, limit: maximumHosts))"),
            decide.index("return .refuse(.limitOutOfRange("),
            decide.index("return .refuse(.malformedServiceType(serviceType))"),
            decide.index("return .refuse(.everythingExcluded(count: hosts))"),
        ]
        self.assertEqual(order, sorted(order))

    def test_the_sweep_skips_the_network_and_broadcast(self) -> None:
        self.assertIn("let first = subnet.network + 1", self.source)
        self.assertIn("let last = subnet.broadcast - 1", self.source)
        self.assertIn("while address <= last", self.source)

    def test_the_loop_cannot_wrap_the_address(self) -> None:
        self.assertIn("if address == UInt32.max { break }", self.source)

    def test_masking_never_shifts_by_thirty_two(self) -> None:
        mask_block = self.source[self.source.index("private static func mask"):]
        mask_block = mask_block[: mask_block.index("    }\n\n    /// Why a subnet")]
        self.assertIn("if prefixLength <= 0 { return 0 }", mask_block)
        self.assertIn("if prefixLength >= 32 { return UInt32.max }", mask_block)

    def test_the_planner_opens_nothing(self) -> None:
        for forbidden in ("NWConnection", "Socket", "sendto", "URLSession", "NWBrowser"):
            self.assertNotIn(forbidden, self.source, forbidden)

    def test_the_swift_suite_covers_the_same_rules(self) -> None:
        tests = SWIFT_TESTS.read_text(encoding="utf-8")
        self.assertGreaterEqual(tests.count("func test"), 15)
        for name in (
            "testAFullSlashTwentyFourAsksEveryHostExceptNetworkAndBroadcast",
            "testTheLimitLeavesTheRestForTheNextSweep",
            "testExclusionsThatAreNotAddressesAreReported",
            "testEverythingExcludedIsRefused",
            "testABroadSweepIsRefused",
            "testPagesCoverThePlanWithoutOverlap",
        ):
            self.assertIn(name, tests)


if __name__ == "__main__":
    unittest.main()
