#!/usr/bin/env python3
"""The no-PC installer has to work for a phone that has nothing on it yet.

That means three things this file holds the bootstrapper to:

* the package address is the published release asset, not a page on the site
  that answers 404 (the bug this suite exists for);
* the console explains Step A, B and C — the bridge, the in-app install, and the
  update path a device with KagiStore already installed can take;
* a failure to download ends in guidance and a non-zero exit, never a bare HTTP
  code with nothing for the user to do next.
"""

from __future__ import annotations

import base64
import contextlib
import importlib.util
import io
import tempfile
import threading
import unittest
import urllib.error
import urllib.parse
import urllib.request
from http.server import ThreadingHTTPServer
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
BOOTSTRAP = ROOT / "scripts" / "bootstrap"
RELEASE_ASSET = "https://github.com/iyanmahbub/KagiStore/releases/latest/download/KagiStore.ipa"


def load(name: str):
    spec = importlib.util.spec_from_file_location(f"kagiboot_{name}", BOOTSTRAP / f"kagiboot.{name}")
    module = importlib.util.module_from_spec(spec)
    assert spec.loader is not None
    spec.loader.exec_module(module)
    return module


class PackageAddressTests(unittest.TestCase):
    def setUp(self) -> None:
        self.module = load("py")

    def test_the_default_package_is_the_release_asset(self) -> None:
        self.assertEqual(self.module.RELEASE_PACKAGE_URL, RELEASE_ASSET)
        # The site is where the installer lives; it does not host the package.
        self.assertNotIn("/releases/latest/download/", self.module.DEFAULT_BASE)

    def test_a_missing_release_asset_is_retried_from_the_api_then_explained(self) -> None:
        module = self.module
        errors = io.StringIO()
        with mock.patch.object(
                module, "download",
                side_effect=module.DownloadError("404 Not Found", status=404)), \
             mock.patch.object(module, "github_package_url", return_value=None), \
             contextlib.redirect_stderr(errors):
            with self.assertRaises(SystemExit) as raised:
                module.resolve_package(
                    module.RELEASE_PACKAGE_URL, Path("/tmp/KagiStore.ipa"), Path("/tmp"))
        self.assertEqual(raised.exception.code, 6)
        guidance = errors.getvalue()
        self.assertIn("--ipa-url", guidance)
        self.assertIn("--ipa", guidance)
        self.assertIn("publish a release", guidance)
        self.assertIn("Nothing was installed", guidance)

    def test_the_api_answer_is_used_when_the_direct_address_fails(self) -> None:
        module = self.module
        calls: list[str] = []

        def fake_download(url: str, destination: Path) -> Path:
            calls.append(url)
            if len(calls) == 1:
                raise module.DownloadError("404", status=404)
            return destination

        asset = "https://github.com/iyanmahbub/KagiStore/releases/download/v1/KagiStore.ipa"
        with mock.patch.object(module, "download", side_effect=fake_download), \
             mock.patch.object(module, "github_package_url", return_value=asset):
            package, source = module.resolve_package(
                module.RELEASE_PACKAGE_URL, Path("/tmp/KagiStore.ipa"), Path("/tmp"))
        self.assertEqual(calls, [module.RELEASE_PACKAGE_URL, asset])
        self.assertEqual(source, asset)
        self.assertEqual(package, Path("/tmp/KagiStore.ipa"))

    def test_the_console_names_the_bridge_and_both_error_codes(self) -> None:
        module = self.module
        page = module.console_page(
            {
                "facts": [("site", module.DEFAULT_BASE)],
                "package_sha256": "0" * 64,
                "handoff": [],
                "deep_link": "kagistore://install?url=http://127.0.0.1:8848/package",
                "ota_link": "itms-services://?action=download-manifest&url="
                            "http://127.0.0.1:8848/manifest.plist",
                "manifest": "<plist/>",
                "package_path": "/tmp/KagiStore.ipa",
            })
        for marker in ("Step A", "Step B", "Step C", "_remotepairing._tcp",
                       "127.0.0.1:51820", "10.7.0.1:49152", "-29004", "-20970",
                       "itms-services://?action=download-manifest",
                       "kagistore://", "Developer Mode", "VPN &amp; Device Management"):
            with self.subTest(marker=marker):
                self.assertIn(marker, page)
        # The first install cannot begin with the app's scheme: the app is absent.
        self.assertIn("the first install is step b", page.lower())


class HandoffTests(unittest.TestCase):
    def setUp(self) -> None:
        self.module = load("py")
        self.directory = Path(tempfile.mkdtemp())

    def _write(self, name: str, size: int) -> Path:
        path = self.directory / name
        path.write_bytes(b"x" * size)
        return path

    def test_records_and_identities_are_found_and_bounded(self) -> None:
        self._write("Phone.mobiledevicepairing", 64)
        self._write("Signing.P12", 128)
        self._write("Oversize.mobiledevicepairing", self.module.MAXIMUM_HANDOFF_BYTES + 1)
        self._write("notes.txt", 10)
        items = self.module.handoff_items(self.directory)
        kinds = sorted((item["kind"], item["name"], item["inline"]) for item in items)
        self.assertEqual(
            kinds,
            [
                ("certificate", "Signing.P12", True),
                ("pairing", "Oversize.mobiledevicepairing", False),
                ("pairing", "Phone.mobiledevicepairing", True),
            ])

    def test_an_inline_handoff_is_a_base64_link_the_app_accepts(self) -> None:
        payload = b"<?xml version=\"1.0\"?><plist><dict/></plist>"
        (self.directory / "Phone.mobiledevicepairing").write_bytes(payload)
        item = self.module.handoff_items(self.directory)[0]
        link = self.module.deep_link_for(item)
        self.assertTrue(link.startswith("kagistore://pairing?data="))
        encoded = link.split("data=", 1)[1]
        self.assertEqual(base64.b64decode(urllib.parse.unquote(encoded)), payload)

    def test_a_file_too_large_for_a_link_is_not_linked(self) -> None:
        path = self._write("Oversize.mobiledevicepairing",
                           self.module.MAXIMUM_HANDOFF_BYTES + 1)
        item = self.module.handoff_items(self.directory)[0]
        self.assertFalse(item["inline"])
        self.assertEqual(self.module.deep_link_for(item), "")
        self.assertEqual(path.stat().st_size, self.module.MAXIMUM_HANDOFF_BYTES + 1)


class RoutingTests(unittest.TestCase):
    """A live console, on a port the kernel picks, driven over loopback."""

    def setUp(self) -> None:
        self.module = load("py")
        self.directory = Path(tempfile.mkdtemp())
        (self.directory / "Phone.mobiledevicepairing").write_bytes(b"<plist/>")
        (self.directory / "Signing.p12").write_bytes(b"p12bytes")
        # One server first, so the links can name the port it actually holds.
        handler = type("TestHandler", (self.module.Handler,), {})
        self.httpd = ThreadingHTTPServer(("127.0.0.1", 0), handler)
        self.port = self.httpd.server_address[1]
        console = f"http://127.0.0.1:{self.port}"
        self.state = {
            "facts": [],
            "package_sha256": "0" * 64,
            "handoff": self.module.handoff_items(self.directory),
            "deep_link": f"kagistore://install?url={console}/package",
            "ota_link": "itms-services://?action=download-manifest&url="
                        f"{console}/manifest.plist",
            "manifest": "<plist/>",
            "package_path": str(self.directory / "KagiStore.ipa"),
        }
        handler.state = self.state
        self.thread = threading.Thread(target=self.httpd.serve_forever, daemon=True)
        self.thread.start()

    def tearDown(self) -> None:
        self.httpd.shutdown()
        self.httpd.server_close()
        self.thread.join(timeout=5)

    def _open(self, path: str):
        return urllib.request.urlopen(
            f"http://127.0.0.1:{self.port}{path}", timeout=5)

    def test_the_ota_link_redirects_to_the_manifest_it_serves(self) -> None:
        class NoRedirect(urllib.request.HTTPRedirectHandler):
            def redirect_request(self, *args, **kwargs):  # noqa: D401, ANN002
                return None

        opener = urllib.request.build_opener(NoRedirect)
        with self.assertRaises(urllib.error.HTTPError) as raised:
            opener.open(f"http://127.0.0.1:{self.port}/ota", timeout=5)
        self.assertEqual(raised.exception.code, 302)
        location = raised.exception.headers["Location"]
        self.assertTrue(location.startswith("itms-services://?action=download-manifest&url="))
        self.assertIn(f"127.0.0.1:{self.port}/manifest.plist", location)

    def test_the_certificate_is_served_as_base64_and_never_as_a_link(self) -> None:
        index = next(
            position for position, item in enumerate(self.state["handoff"])
            if item["kind"] == "certificate")
        with self._open(f"/handoff/{index}.b64") as response:
            payload = json_loads(response.read())
        self.assertEqual(payload["name"], "Signing.p12")
        self.assertEqual(base64.b64decode(payload["data"]), b"p12bytes")
        # The password is added by the page, so the console cannot log it.
        with self.assertRaises(urllib.error.HTTPError) as raised:
            self._open(f"/handoff/{index}")
        self.assertEqual(raised.exception.code, 404)

    def test_the_health_endpoint_answers(self) -> None:
        with self._open("/health") as response:
            self.assertEqual(json_loads(response.read()), {"ok": True})


class EntryPointTests(unittest.TestCase):
    def test_the_entry_point_strips_whichever_directory_it_came_from(self) -> None:
        script = (BOOTSTRAP / "install.sh").read_text(encoding="utf-8")
        # The script is served from /bootstrap and /kagiboot. Stripping only one
        # of them is the 404 this fix exists for.
        self.assertIn('${BASE_URL%/bootstrap}', script)
        self.assertIn('${SITE%/kagiboot}', script)
        self.assertIn('--base-url "$SITE"', script)

    def test_both_runtimes_agree_on_the_package_address_and_the_steps(self) -> None:
        python_script = (BOOTSTRAP / "kagiboot.py").read_text(encoding="utf-8")
        node_script = (BOOTSTRAP / "kagiboot.js").read_text(encoding="utf-8")
        for script in (python_script, node_script):
            # The package is a release asset on GitHub, never a page on the site.
            self.assertIn("releases/latest/download/", script)
            self.assertIn("iyanmahbub/KagiStore", script)
            self.assertNotIn('base_url.rstrip("/") + f"/releases', script)
            self.assertNotIn("options.base.replace(/\\/+$/, \"\")}/releases", script)
            self.assertIn("--ipa-url", script)
            for step in ("Step A", "Step B", "Step C"):
                self.assertIn(step, script)
            self.assertIn("_remotepairing._tcp", script)


class BootstrapperHonestyTests(unittest.TestCase):
    """The console must not claim the work the app does, or the reverse.

    The circular dependency this closes: KagiStore cannot perform its own first
    install, so a console that says "pair, sign and install" as its own steps is
    describing an app that is not on the device yet.
    """

    def test_the_console_says_it_does_not_sign_or_pair(self) -> None:
        for name in ("kagiboot.py", "kagiboot.js"):
            text = (BOOTSTRAP / name).read_text(encoding="utf-8")
            self.assertIn("does not sign", text.lower().replace("it does not", "does not"),
                          name)
        python_script = (BOOTSTRAP / "kagiboot.py").read_text(encoding="utf-8")
        self.assertIn("it does not sign anything", python_script)
        self.assertIn("it does not ask for an Apple ID", python_script)

    def test_the_first_install_names_routes_rather_than_doing_them(self) -> None:
        for name in ("kagiboot.py", "kagiboot.js"):
            text = (BOOTSTRAP / name).read_text(encoding="utf-8")
            self.assertIn("cannot install itself", text, name)
            self.assertIn("installing KagiStore itself", text, name)
            # The three honest routes, in the order the site also uses.
            self.assertIn("signed build published", text, name)
            self.assertIn("signing app you already have", text, name)
            self.assertIn("A computer", text, name)

    def test_nothing_claims_a_handoff_was_an_installation(self) -> None:
        for name in ("kagiboot.py", "kagiboot.js"):
            text = (BOOTSTRAP / name).read_text(encoding="utf-8").lower()
            for phrase in ("installed successfully", "has been installed",
                           "is now installed", "installation complete"):
                self.assertNotIn(phrase, text, f"{name} claims an installation")

    def test_the_console_points_at_the_app_for_signing(self) -> None:
        for name in ("kagiboot.py", "kagiboot.js"):
            text = (BOOTSTRAP / name).read_text(encoding="utf-8")
            self.assertIn("Everything else happens in the app", text, name)
            self.assertIn("kagistore://", text, name)


def json_loads(raw: bytes):
    import json

    return json.loads(raw.decode("utf-8"))


if __name__ == "__main__":
    unittest.main()
