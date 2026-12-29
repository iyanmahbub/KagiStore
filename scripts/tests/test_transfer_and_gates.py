"""Mirror of the Batch 2 file-transfer router, tweak planner and escape gate.

``LocalFileTransferServer.route`` decides authorisation, path safety and upload
size before the socket is involved; ``TweakInjectionPlanner.plan`` decides what
is injected in what order; ``EscapeScanGate.decide`` decides whether a package
installs silently, warns, or is refused. All three are pure, so all three are
mirrored here.
"""

from __future__ import annotations

import base64
import hashlib
import unittest
from urllib.parse import unquote

MAXIMUM_COMPONENTS = 32
RUNTIME_STEPS = {"dylib", "framework", "bundle"}
ELEVATED_KEYS = {
    "platform-application",
    "com.apple.private.security.no-container",
    "get-task-allow",
    "task_for_pid-allow",
    "com.apple.system-task-ports",
    "com.apple.private.cs.debugger",
}


class Refusal(Exception):
    def __init__(self, kind: str, detail: str = "") -> None:
        super().__init__(kind)
        self.kind = kind
        self.detail = detail


def normalize(path: str) -> str:
    decoded = unquote(path)
    if "\0" in decoded:
        raise Refusal("pathOutsideWorkspace", path)
    components: list[str] = []
    for piece in decoded.split("/"):
        if piece in ("", "."):
            continue
        if piece == ".." or "\\" in piece:
            raise Refusal("pathOutsideWorkspace", path)
        components.append(piece)
    if len(components) > MAXIMUM_COMPONENTS:
        raise Refusal("tooLarge", str(MAXIMUM_COMPONENTS))
    return "/".join(components)


def route_for(method: str, path: str) -> str | None:
    if method == "OPTIONS":
        return "davOptions"
    if method == "PROPFIND":
        return "davPropfind"
    if method == "MKCOL":
        return "davMkcol"
    if method == "DELETE":
        return "davDelete"
    if method == "PUT":
        return "davPut"
    if method == "POST":
        return "upload" if path == "upload" else None
    if method == "GET":
        return "dropPage" if path == "" else "davGet"
    return None


def basic_pair(username: str, digest: str, header: str | None) -> bool:
    if not header or not header.lower().startswith("basic "):
        return False
    try:
        decoded = base64.b64decode(header.split(" ", 1)[1], validate=True).decode()
    except Exception:
        return False
    if ":" not in decoded:
        return False
    supplied_user, supplied_password = decoded.split(":", 1)
    if supplied_user != username:
        return False
    return hashlib.sha256(supplied_password.encode()).hexdigest() == digest


def route(
    method: str,
    path: str,
    *,
    auth: tuple[str, str] | None = None,
    header: str | None = None,
    content_length: int | None = None,
    maximum_upload: int = 4096,
) -> tuple[str, str] | Refusal:
    try:
        normalized = normalize(path)
    except Refusal as refusal:
        return refusal
    chosen = route_for(method, normalized)
    if chosen is None:
        return Refusal("methodNotAllowed")
    if chosen != "dropPage" and auth is not None:
        if header is None:
            return Refusal("unauthorized", "KagiStore")
        if not basic_pair(auth[0], auth[1], header):
            return Refusal("forbidden")
    if chosen in ("upload", "davPut"):
        if content_length is not None and content_length > maximum_upload:
            return Refusal("tooLarge", str(maximum_upload))
    return (chosen, normalized)


def digest(value: str) -> str:
    return hashlib.sha256(value.encode()).hexdigest()


def basic(pair: str) -> str:
    return "Basic " + base64.b64encode(pair.encode()).decode()


class FileTransferRouterMirrorTests(unittest.TestCase):
    def setUp(self) -> None:
        self.auth = ("kagi", digest("hunter2"))

    def test_the_drop_page_is_public_but_an_upload_is_not(self) -> None:
        self.assertEqual(route("GET", "/", auth=self.auth), ("dropPage", ""))
        refusal = route("POST", "/upload", auth=self.auth)
        self.assertIsInstance(refusal, Refusal)
        self.assertEqual(refusal.kind, "unauthorized")

    def test_a_wrong_password_is_forbidden(self) -> None:
        refusal = route("PUT", "/Example.ipa", auth=self.auth, header=basic("kagi:wrong"))
        self.assertEqual(refusal.kind, "forbidden")
        self.assertEqual(
            route("PUT", "/Example.ipa", auth=self.auth, header=basic("kagi:hunter2")),
            ("davPut", "Example.ipa"),
        )

    def test_traversal_is_refused_before_the_credential(self) -> None:
        for path in ["/../etc/passwd", "/%2e%2e/secret", "/a\\b"]:
            refusal = route("PUT", path, auth=self.auth, header=basic("kagi:hunter2"))
            self.assertIsInstance(refusal, Refusal, path)
            self.assertEqual(refusal.kind, "pathOutsideWorkspace", path)

    def test_normalisation_collapses_dots_and_slashes(self) -> None:
        self.assertEqual(normalize("/a//b/./c/"), "a/b/c")
        self.assertEqual(normalize("/"), "")

    def test_verbs_map_to_webdav(self) -> None:
        self.assertIsNone(route_for("POST", "Example.ipa"))
        self.assertEqual(route_for("GET", "Example.ipa"), "davGet")
        self.assertEqual(route_for("GET", ""), "dropPage")
        self.assertIsNone(route_for("PATCH", "x"))

    def test_an_oversized_upload_is_refused(self) -> None:
        self.assertEqual(
            route("PUT", "/big.ipa", content_length=8192, maximum_upload=1024).kind, "tooLarge"
        )
        self.assertEqual(
            route("PUT", "/ok.ipa", content_length=1024, maximum_upload=1024),
            ("davPut", "ok.ipa"),
        )


def plan_tweaks(packages: list[dict]) -> dict:
    enabled = [package for package in packages if package.get("enabled", True)]
    has_runtime = any(package.get("ellekit") for package in enabled)
    steps: list[dict] = []
    problems: list[tuple[str, str]] = []
    seen: set[str] = set()
    for package in enabled:
        kind = package["kind"]
        if kind == "appex":
            problems.append(("extensionPayloadRefused", package["name"]))
            continue
        if kind in RUNTIME_STEPS and not has_runtime:
            continue
        if package["path"] in seen:
            problems.append(("duplicatePath", package["path"]))
            continue
        seen.add(package["path"])
        steps.append(package)
    if any(package["kind"] in RUNTIME_STEPS for package in enabled) and not has_runtime:
        problems.insert(0, ("runtimeMissing", ""))
    return {
        "steps": [step["name"] for step in steps],
        "problems": problems,
        "isReady": not problems,
    }


class TweakPlannerMirrorTests(unittest.TestCase):
    def package(self, name: str, kind: str, ellekit: bool = False, enabled: bool = True) -> dict:
        return {
            "name": name,
            "kind": kind,
            "path": f"/tweaks/{name}.{kind}",
            "ellekit": ellekit,
            "enabled": enabled,
        }

    def test_without_the_runtime_nothing_is_injected(self) -> None:
        plan = plan_tweaks([self.package("A", "dylib")])
        self.assertEqual(plan["steps"], [])
        self.assertIn(("runtimeMissing", ""), plan["problems"])
        self.assertFalse(plan["isReady"])

    def test_with_the_runtime_the_order_is_preserved(self) -> None:
        plan = plan_tweaks(
            [
                self.package("ElleKit", "dylib", ellekit=True),
                self.package("A", "dylib"),
                self.package("B", "bundle"),
            ]
        )
        self.assertEqual(plan["steps"], ["ElleKit", "A", "B"])
        self.assertTrue(plan["isReady"])

    def test_an_extension_payload_is_refused_and_a_deb_is_carried(self) -> None:
        plan = plan_tweaks(
            [
                self.package("ElleKit", "dylib", ellekit=True),
                self.package("Widget", "appex"),
                self.package("Legacy", "deb"),
            ]
        )
        self.assertEqual(plan["steps"], ["ElleKit", "Legacy"])
        self.assertIn(("extensionPayloadRefused", "Widget"), plan["problems"])
        self.assertFalse(plan["isReady"])

    def test_a_disabled_tweak_is_not_injected(self) -> None:
        plan = plan_tweaks(
            [
                self.package("ElleKit", "dylib", ellekit=True),
                self.package("A", "dylib", enabled=False),
                self.package("B", "dylib"),
            ]
        )
        self.assertEqual(plan["steps"], ["ElleKit", "B"])


def decide(
    *, findings: int, encrypted: bool, entitlements: dict[str, object], policy: str = "warn"
) -> dict:
    warnings = []
    if findings:
        warnings.append("escapePrimitive")
    if encrypted:
        warnings.append("encryptedBinary")
    if any(key in ELEVATED_KEYS and value for key, value in entitlements.items()):
        warnings.append("elevatedEntitlement")
    if not warnings:
        decision = "install"
    elif policy == "refuse":
        decision = "refuse"
    elif policy == "allow":
        decision = "install"
    else:
        decision = "installWithWarning"
    return {
        "decision": decision,
        "canInstall": decision != "refuse",
        "warnings": warnings,
        "blocksUnattended": bool(warnings),
    }


class EscapeGateMirrorTests(unittest.TestCase):
    def test_a_clean_package_installs_silently(self) -> None:
        result = decide(findings=0, encrypted=False, entitlements={})
        self.assertEqual(result["decision"], "install")
        self.assertFalse(result["blocksUnattended"])

    def test_an_elevated_entitlement_warns_or_refuses_by_policy(self) -> None:
        warned = decide(findings=0, encrypted=False, entitlements={"get-task-allow": True})
        self.assertEqual(warned["warnings"], ["elevatedEntitlement"])
        self.assertTrue(warned["canInstall"])
        self.assertEqual(warned["decision"], "installWithWarning")
        refused = decide(
            findings=0, encrypted=False, entitlements={"get-task-allow": True}, policy="refuse"
        )
        self.assertFalse(refused["canInstall"])
        self.assertEqual(refused["decision"], "refuse")

    def test_an_encrypted_binary_is_a_warning_even_without_a_finding(self) -> None:
        result = decide(findings=0, encrypted=True, entitlements={})
        self.assertEqual(result["warnings"], ["encryptedBinary"])

    def test_the_elevated_key_list_is_the_six_known_ones(self) -> None:
        self.assertEqual(len(ELEVATED_KEYS), 6)
        for key in ["platform-application", "get-task-allow"]:
            self.assertIn(key, ELEVATED_KEYS)


class PresetMirrorTests(unittest.TestCase):
    def satisfied(self, expected: object, granted: object) -> bool:
        if isinstance(expected, list):
            return isinstance(granted, list) and set(expected) <= set(granted)
        if isinstance(expected, bool):
            return granted is True
        if isinstance(expected, str):
            return isinstance(granted, str) and granted == expected
        return False

    def test_subset_and_exact_semantics(self) -> None:
        self.assertTrue(self.satisfied(["a", "b"], ["a", "b", "c"]))
        self.assertFalse(self.satisfied(["a"], ["b"]))
        self.assertFalse(self.satisfied(True, False))
        self.assertTrue(self.satisfied(True, True))
        self.assertFalse(self.satisfied(True, None))
        self.assertFalse(self.satisfied("x", ["x"]))

    def test_the_jit_preset_is_the_one_free_accounts_can_use(self) -> None:
        presets = {
            "increased-memory-limit": True,
            "network-extensions": True,
            "debug-jit": False,
            "file-provider": True,
        }
        free = [name for name, paid in presets.items() if not paid]
        self.assertEqual(free, ["debug-jit"])


if __name__ == "__main__":
    unittest.main()
