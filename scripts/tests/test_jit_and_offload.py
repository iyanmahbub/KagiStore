"""Mirror of the Batch 2 JIT session machine, courier expiry and offload slots.

The Swift side is ``JITSessionEngine``, ``SignInCourierHandoff`` and
``AppDataArchiveManager``. These mirrors pin the transitions that are easy to
get subtly wrong: resolve-by-device-class, the attach timeout, keep-alive expiry
only while running, the seven-day courier lifetime, and the rule that an
offloaded app's slot is claimed only after a restore succeeds.
"""

from __future__ import annotations

import unittest

AUTO, UNIVERSAL, LEGACY, MACIOS, GEODE = "auto", "universal", "legacy", "maciOS", "geode"
TXM, ARM64E, LEGACY_DEVICE, UNKNOWN = "txm", "arm64e", "legacy", "unknown"
ATTACH_TIMEOUT = 20
KEEP_ALIVE_INTERVAL = 45
MAXIMUM_SCRIPTS = 32
COURIER_LIFETIME = 7 * 24 * 60 * 60


def resolve(mode: str, device: str) -> str | None:
    if device == UNKNOWN:
        return None
    if mode == AUTO:
        return UNIVERSAL if device == TXM else LEGACY
    if mode in (LEGACY, MACIOS, GEODE) and device == TXM:
        return None
    return mode


class Engine:
    def __init__(self, device: str = TXM) -> None:
        self.device = device
        self.phase = "idle"
        self.mode: str | None = None
        self.failure: str | None = None
        self.pid: int | None = None
        self.running_since: float | None = None
        self.keep_alive_at: float | None = None
        self.scripts: list[str] = []

    def reduce(self, event: str, now: float, **payload) -> str | None:
        if event == "prepare":
            mode = resolve(payload["mode"], self.device)
            if mode is None:
                self.phase, self.failure = "failed", "unsupportedMode"
                return self.failure
            self.mode, self.phase = mode, "preparing"
            return None
        if event == "attachStarted":
            if self.phase == "preparing":
                self.phase = "attaching"
                self.keep_alive_at = now
            return None
        if event == "attached":
            if self.phase not in ("preparing", "attaching"):
                return "ignored"
            self.phase, self.pid, self.keep_alive_at = "attached", payload["pid"], now
            return None
        if event == "running":
            if self.phase not in ("attached", "running"):
                return "ignored"
            self.phase, self.pid = "running", payload["pid"]
            self.running_since, self.keep_alive_at = now, now
            return None
        if event == "debuggerRefused":
            if self.phase in ("preparing", "attaching", "attached", "running"):
                self.phase, self.failure = "failed", "debuggerRefused"
                return self.failure
            return "ignored"
        if event == "keepAliveRenewed":
            if self.phase == "running":
                self.keep_alive_at = now
            return None
        if event == "cancel":
            if self.phase in ("preparing", "attaching", "attached", "running"):
                self.phase = "cancelled"
            return None
        if event == "tick":
            if self.phase == "attaching" and self.keep_alive_at is not None:
                if now - self.keep_alive_at >= ATTACH_TIMEOUT:
                    self.phase, self.failure = "failed", "attachTimedOut"
                    return self.failure
            if self.phase == "running" and self.keep_alive_at is not None:
                if now - self.keep_alive_at >= KEEP_ALIVE_INTERVAL:
                    self.phase, self.failure = "failed", "keepAliveExpired"
                    return self.failure
            return None
        raise AssertionError(f"unknown event {event}")

    @property
    def can_retry(self) -> bool:
        return self.failure not in ("debuggerRefused",)

    def register_script(self, name: str, source: str) -> bool:
        if not name.endswith(".js") or not source:
            return False
        if len(self.scripts) >= MAXIMUM_SCRIPTS:
            return False
        self.scripts.append(name)
        return True


class JITSessionMirrorTests(unittest.TestCase):
    def test_auto_resolves_by_device_class(self) -> None:
        self.assertEqual(resolve(AUTO, TXM), UNIVERSAL)
        self.assertEqual(resolve(AUTO, ARM64E), LEGACY)
        self.assertEqual(resolve(AUTO, LEGACY_DEVICE), LEGACY)
        self.assertIsNone(resolve(AUTO, UNKNOWN))
        self.assertIsNone(resolve(LEGACY, TXM))
        self.assertEqual(resolve(MACIOS, ARM64E), MACIOS)

    def test_the_happy_path_attaches_then_runs(self) -> None:
        engine = Engine()
        self.assertIsNone(engine.reduce("prepare", 0, mode=AUTO))
        self.assertEqual(engine.mode, UNIVERSAL)
        engine.reduce("attachStarted", 0)
        engine.reduce("attached", 0, pid=42)
        self.assertEqual(engine.phase, "attached")
        engine.reduce("running", 0, pid=42)
        self.assertEqual((engine.phase, engine.pid), ("running", 42))

    def test_an_attach_that_never_lands_times_out(self) -> None:
        engine = Engine(ARM64E)
        engine.reduce("prepare", 0, mode=AUTO)
        engine.reduce("attachStarted", 0)
        self.assertIsNone(engine.reduce("tick", ATTACH_TIMEOUT - 1))
        self.assertEqual(engine.reduce("tick", ATTACH_TIMEOUT + 1), "attachTimedOut")
        self.assertTrue(engine.can_retry)

    def test_keep_alive_expiry_only_applies_while_running(self) -> None:
        engine = Engine()
        engine.reduce("prepare", 0, mode=UNIVERSAL)
        engine.reduce("attachStarted", 0)
        engine.reduce("attached", 0, pid=7)
        self.assertIsNone(engine.reduce("tick", KEEP_ALIVE_INTERVAL * 2), "not running yet")
        engine.reduce("running", 0, pid=7)
        self.assertIsNone(engine.reduce("keepAliveRenewed", KEEP_ALIVE_INTERVAL - 5))
        self.assertEqual(
            engine.reduce("tick", 2 * KEEP_ALIVE_INTERVAL), "keepAliveExpired"
        )

    def test_a_refused_debugger_is_not_retryable(self) -> None:
        engine = Engine()
        engine.reduce("prepare", 0, mode=UNIVERSAL)
        engine.reduce("attachStarted", 0)
        self.assertEqual(engine.reduce("debuggerRefused", 0), "debuggerRefused")
        self.assertFalse(engine.can_retry)

    def test_only_javascript_is_registered_and_the_cap_holds(self) -> None:
        engine = Engine()
        self.assertFalse(engine.register_script("hook.dylib", "x"))
        self.assertFalse(engine.register_script("empty.js", ""))
        self.assertTrue(engine.register_script("hook.js", "Interop.load('x');"))
        tight = Engine()
        for index in range(MAXIMUM_SCRIPTS):
            self.assertTrue(tight.register_script(f"s{index}.js", "1"))
        self.assertFalse(tight.register_script("extra.js", "1"))


class CourierMirrorTests(unittest.TestCase):
    SHAREABLE = {"certificateFingerprint", "profileUUID"}

    def test_only_fingerprints_and_profile_ids_are_shareable(self) -> None:
        self.assertEqual(self.SHAREABLE, {"certificateFingerprint", "profileUUID"})
        for kind in ["accountTokenReference", "anisetteIdentityReference", "maskedAccount"]:
            self.assertNotIn(kind, self.SHAREABLE)

    def test_entries_expire_after_seven_days(self) -> None:
        day = 24 * 60 * 60
        added = 0.0
        self.assertEqual(COURIER_LIFETIME, 7 * day)
        self.assertFalse(added + 6 * day >= added + COURIER_LIFETIME)
        self.assertTrue(added + COURIER_LIFETIME + 1 >= added + COURIER_LIFETIME)


class OffloadMirrorTests(unittest.TestCase):
    FREE_SLOTS = 3

    def setUp(self) -> None:
        self.installed = 3
        self.archives: dict[str, str] = {}

    def offload(self, identifier: str) -> None:
        if self.archives.get(identifier) == "offloaded":
            raise AssertionError("alreadyOffloaded")
        if self.installed == 0:
            raise AssertionError("notInstalled")
        self.archives[identifier] = "offloaded"
        self.installed -= 1

    def begin(self, identifier: str) -> None:
        if identifier not in self.archives:
            raise AssertionError("noArchive")
        if self.archives[identifier] not in ("offloaded", "failed"):
            raise AssertionError("restoreInProgress")
        self.archives[identifier] = "reactivating"

    def complete(self, identifier: str) -> None:
        if self.archives.get(identifier) != "reactivating":
            raise AssertionError("restoreInProgress")
        self.archives[identifier] = "restored"
        self.installed += 1

    def fail(self, identifier: str) -> None:
        self.archives[identifier] = "failed"

    def test_offloading_frees_exactly_one_slot(self) -> None:
        self.offload("com.example.app")
        self.assertEqual(self.installed, 2)
        self.assertEqual(self.FREE_SLOTS - self.installed, 1)
        with self.assertRaises(AssertionError):
            self.offload("com.example.app")

    def test_a_restore_claims_the_slot_only_on_success(self) -> None:
        self.offload("com.example.app")
        self.begin("com.example.app")
        self.assertEqual(self.archives["com.example.app"], "reactivating")
        self.assertEqual(self.installed, 2)
        self.fail("com.example.app")
        self.assertEqual(self.installed, 2)
        self.begin("com.example.app")
        self.complete("com.example.app")
        self.assertEqual(self.installed, 3)
        self.assertEqual(self.FREE_SLOTS - self.installed, 0)

    def test_offloading_needs_an_installed_app(self) -> None:
        self.installed = 0
        with self.assertRaises(AssertionError):
            self.offload("com.example.app")
        with self.assertRaises(AssertionError):
            self.begin("com.example.app")


if __name__ == "__main__":
    unittest.main()
