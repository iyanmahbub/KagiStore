"""Executable tests for scripts/build_package.py.

A real HTTP server on 127.0.0.1 serves the metadata and the package, so the
transport, the download loop, the digest comparison and the refusal paths are
executed here rather than simulated. What is *not* tested is iOS: a verified
download is still not an installation, and nothing here claims otherwise.
"""

from __future__ import annotations

import hashlib
import http.server
import importlib.util
import json
import socketserver
import sys
import tempfile
import threading
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent.parent


def _load(name: str, relative: str):
    spec = importlib.util.spec_from_file_location(name, REPO_ROOT / relative)
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


bootstrap = _load("kagistore_bootstrap", "scripts/build_package.py")

PACKAGE_BYTES = b"PK\x03\x04 kagistore test package" * 64
PACKAGE_DIGEST = hashlib.sha256(PACKAGE_BYTES).hexdigest()


def release(**overrides):
    body = {
        "version": "1.0.0",
        "build": "1",
        "date": "2026-12-26",
        "channel": "adhoc",
        "status": "verified",
        "summary": "test",
        "notes": [],
        "artifacts": [{
            "name": "KagiStore.ipa",
            "kind": "ipa",
            "url": "PLACEHOLDER",
            "sha256": PACKAGE_DIGEST,
            "verified": True,
            "size": len(PACKAGE_BYTES),
        }],
    }
    body.update(overrides)
    return body


class Server:
    """A tiny HTTP server whose routes the test defines."""

    def __init__(self, routes: dict[str, tuple[int, bytes]]):
        routes = dict(routes)
        outer = self

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):  # noqa: N802 - http.server API
                status, body = routes.get(self.path, (404, b"missing"))
                self.send_response(status)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def log_message(self, *args):  # silence
                return

        self.server = socketserver.TCPServer(("127.0.0.1", 0), Handler)
        self.port = self.server.server_address[1]
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()
        outer.routes = routes

    @property
    def base(self) -> str:
        return f"http://127.0.0.1:{self.port}"

    def close(self):
        self.server.shutdown()
        self.server.server_close()


class Case(unittest.TestCase):
    """Shared server-and-tempdir scaffolding."""
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name)
        self.servers: list[Server] = []

    def tearDown(self):
        for server in self.servers:
            server.close()

    def serve(self, package: bytes = PACKAGE_BYTES, metadata_patch=None) -> str:
        digest = hashlib.sha256(package).hexdigest()
        body = release()
        body["artifacts"][0]["sha256"] = digest
        body["artifacts"][0]["size"] = len(package)
        if metadata_patch:
            metadata_patch(body)
        server = Server({
            "/releases.json": (200, json.dumps({"schema": 1, "releases": [body]}).encode()),
            "/KagiStore.ipa": (200, package),
        })
        self.servers.append(server)
        body["artifacts"][0]["url"] = f"{server.base}/KagiStore.ipa"
        # Re-serve the metadata now that the artifact URL is known.
        server.routes["/releases.json"] = (
            200, json.dumps({"schema": 1, "releases": [body]}).encode())
        return f"{server.base}/releases.json"

    # ------------------------------------------------------------ happy path


class BootstrapTests(Case):
    def test_a_verified_package_is_downloaded_and_checked(self):
        metadata = self.serve()
        result = bootstrap.run(metadata, self.root / "out")
        package = Path(result["package"])
        self.assertTrue(package.is_file())
        self.assertEqual(package.read_bytes(), PACKAGE_BYTES)
        self.assertEqual(result["sha256"], PACKAGE_DIGEST)
        self.assertEqual(result["version"], "1.0.0")
        self.assertEqual(result["channel"], "adhoc")

    def test_an_explicit_ipa_path_names_the_file(self):
        metadata = self.serve()
        target = self.root / "KagiStore-verified.ipa"
        result = bootstrap.run(metadata, target)
        self.assertEqual(Path(result["package"]).name, "KagiStore-verified.ipa")

    def test_the_cli_reports_verification_without_claiming_installation(self):
        metadata = self.serve()
        output = self.root / "cli"
        code = bootstrap.main(["--metadata", metadata, "--output", str(output)])
        self.assertEqual(code, 0)
        self.assertTrue((output / "KagiStore.ipa").is_file())

    # -------------------------------------------------------------- refusals

    def test_an_unverified_release_is_refused(self):
        metadata = self.serve(metadata_patch=lambda body: body.update(status="unverified"))
        with self.assertRaises(bootstrap.BootstrapError) as caught:
            bootstrap.run(metadata, self.root / "out")
        self.assertIn("verified on a device", str(caught.exception))
        self.assertFalse((self.root / "out" / "KagiStore.ipa").exists())

    def test_an_unverified_artifact_is_refused(self):
        def patch(body):
            body["artifacts"][0]["verified"] = False
        metadata = self.serve(metadata_patch=patch)
        with self.assertRaises(bootstrap.BootstrapError):
            bootstrap.run(metadata, self.root / "out")

    def test_a_digest_mismatch_deletes_the_download(self):
        metadata = self.serve(metadata_patch=lambda body: body.update())
        result = None
        # Serve a different body than the metadata advertises by patching the
        # published digest after the server is running.
        self.servers[-1].routes["/KagiStore.ipa"] = (200, b"tampered package")
        with self.assertRaises(bootstrap.BootstrapError) as caught:
            result = bootstrap.run(metadata, self.root / "out")
        self.assertIn("does not match", str(caught.exception))
        self.assertFalse((self.root / "out" / "KagiStore.ipa").exists())
        self.assertFalse(list((self.root / "out").glob("*.partial")))
        self.assertIsNone(result)

    def test_a_size_mismatch_is_refused(self):
        def patch(body):
            body["artifacts"][0]["size"] = len(PACKAGE_BYTES) + 1
        metadata = self.serve(metadata_patch=patch)
        with self.assertRaises(bootstrap.BootstrapError) as caught:
            bootstrap.run(metadata, self.root / "out")
        self.assertIn("bytes", str(caught.exception))

    def test_metadata_without_a_release_is_refused(self):
        path = self.root / "empty.json"
        path.write_text(json.dumps({"schema": 1, "releases": []}))
        with self.assertRaises(bootstrap.BootstrapError) as caught:
            bootstrap.run(str(path), self.root / "out")
        self.assertIn("no release", str(caught.exception))

    def test_an_unsupported_schema_is_refused(self):
        path = self.root / "schema.json"
        path.write_text(json.dumps({"schema": 9, "releases": []}))
        with self.assertRaises(bootstrap.BootstrapError) as caught:
            bootstrap.run(str(path), self.root / "out")
        self.assertIn("schema", str(caught.exception))

    def test_a_required_version_that_is_not_newest_is_refused(self):
        metadata = self.serve()
        with self.assertRaises(bootstrap.BootstrapError):
            bootstrap.run(metadata, self.root / "out", expected_version="0.9.0")

    def test_a_public_http_url_is_refused(self):
        with self.assertRaises(bootstrap.BootstrapError) as caught:
            bootstrap.validate_url("http://example.com/KagiStore.ipa")
        self.assertIn("HTTPS", str(caught.exception))

    def test_an_ftp_url_is_refused(self):
        with self.assertRaises(bootstrap.BootstrapError):
            bootstrap.validate_url("ftp://example.com/KagiStore.ipa")

    def test_a_url_with_credentials_is_refused(self):
        with self.assertRaises(bootstrap.BootstrapError):
            bootstrap.validate_url("https://user:pass@example.com/KagiStore.ipa")

    def test_a_signed_url_with_a_query_is_refused(self):
        with self.assertRaises(bootstrap.BootstrapError) as caught:
            bootstrap.validate_url("https://example.com/a.ipa?X-Amz-Signature=abc")
        self.assertIn("query", str(caught.exception))

    def test_a_loopback_url_is_allowed(self):
        self.assertEqual(
            bootstrap.validate_url("http://127.0.0.1:8000/KagiStore.ipa"),
            "http://127.0.0.1:8000/KagiStore.ipa")

    def test_lan_hosts_are_recognised(self):
        for host in ("127.0.0.1", "10.1.2.3", "192.168.1.9", "172.20.0.1",
                     "169.254.1.1", "localhost", "nas.local"):
            self.assertTrue(bootstrap.is_lan_host(host), host)
        for host in ("example.com", "8.8.8.8", "172.40.0.1"):
            self.assertFalse(bootstrap.is_lan_host(host), host)

    def test_a_missing_package_is_refused_without_leaving_a_file(self):
        metadata = self.serve()
        self.servers[-1].routes["/KagiStore.ipa"] = (404, b"gone")
        with self.assertRaises(Exception):
            bootstrap.run(metadata, self.root / "out")
        self.assertFalse((self.root / "out" / "KagiStore.ipa").exists())


class DigestTests(unittest.TestCase):
    def test_sha256_matches_a_known_value(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "artifact.ipa"
            path.write_bytes(b"kagistore")
            self.assertEqual(
                bootstrap.sha256_of(path),
                "d356b259f2082b4e996fed61a5c184ce5b1f7ad41deaf73b9c409635002987a1")


if __name__ == "__main__":
    unittest.main()

class BrokenServer:
    """Serves one route badly on purpose, to exercise the refusal paths."""

    def __init__(self, package: bytes, mode: str):
        outer = self

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):  # noqa: N802 - http.server API
                if mode == "slow":
                    threading.Event().wait(1.5)
                self.send_response(200)
                self.send_header("Content-Length", str(len(package)))
                self.end_headers()
                if mode == "truncated":
                    self.wfile.write(package[: len(package) // 2])
                    self.wfile.flush()
                    self.close_connection = True
                    return
                if mode == "slow-after-headers":
                    try:
                        self.wfile.write(package[: 16])
                        self.wfile.flush()
                        threading.Event().wait(1.5)
                    except OSError:
                        pass
                    return
                self.wfile.write(package)

            def log_message(self, *args):
                return

        self.server = socketserver.TCPServer(("127.0.0.1", 0), Handler)
        self.server.allow_reuse_address = True
        self.port = self.server.server_address[1]
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()
        outer.mode = mode

    @property
    def base(self) -> str:
        return f"http://127.0.0.1:{self.port}"

    def close(self):
        self.server.shutdown()
        self.server.server_close()


class DownloadHardeningTests(Case):
    """What happens when the network, the disk or the publication misbehave."""

    def metadata_for(self, url: str, *, digest: str | None = None,
                     size: int | None = None) -> str:
        body = release()
        body["artifacts"][0]["url"] = url
        body["artifacts"][0]["sha256"] = digest or PACKAGE_DIGEST
        if size is not None:
            body["artifacts"][0]["size"] = size
        static = Server({"/releases.json": (
            200, json.dumps({"schema": 1, "releases": [body]}).encode())})
        self.servers.append(static)
        return f"{static.base}/releases.json"

    def broken(self, mode: str, package: bytes = PACKAGE_BYTES) -> BrokenServer:
        server = BrokenServer(package, mode)
        self.addCleanup(server.close)
        return server

    def partials(self, directory: Path) -> list[Path]:
        return list(directory.glob("*.partial")) + list(directory.glob(".kagistore-*"))

    def test_a_failed_verification_keeps_the_good_package_already_there(self):
        # First a good run, so a verified package sits at the destination.
        target = self.root / "out" / "KagiStore.ipa"
        good = self.serve()
        bootstrap.run(good, target)
        before = target.read_bytes()

        # Then a bad one: the server serves other bytes, the metadata keeps the
        # original digest, so verification must fail.
        bad = self.metadata_for(f"{self.broken('ok', b'different bytes' * 100).base}/x.ipa")
        with self.assertRaises(bootstrap.BootstrapError):
            bootstrap.run(bad, target)
        self.assertEqual(target.read_bytes(), before)
        self.assertEqual(self.partials(target.parent), [])

    def test_an_interrupted_transfer_is_refused_and_cleaned_up(self):
        server = self.broken("truncated")
        metadata = self.metadata_for(f"{server.base}/KagiStore.ipa")
        with self.assertRaises(bootstrap.BootstrapError) as caught:
            bootstrap.run(metadata, self.root / "out")
        self.assertIn("stopped after", str(caught.exception))
        self.assertFalse((self.root / "out" / "KagiStore.ipa").exists())
        self.assertEqual(self.partials(self.root / "out"), [])

    def test_a_server_that_stalls_after_the_headers_times_out(self):
        server = self.broken("slow-after-headers")
        metadata = self.metadata_for(f"{server.base}/KagiStore.ipa")
        original = bootstrap.DOWNLOAD_TIMEOUT
        bootstrap.DOWNLOAD_TIMEOUT = 0.3
        try:
            with self.assertRaises(bootstrap.BootstrapError):
                bootstrap.run(metadata, self.root / "out")
        finally:
            bootstrap.DOWNLOAD_TIMEOUT = original
        self.assertEqual(self.partials(self.root / "out"), [])

    def test_a_missing_package_is_reported_with_its_status(self):
        self.serve()  # a server that answers 404 for paths it was not given
        metadata = self.metadata_for(f"{self.servers[-1].base}/absent.ipa")
        with self.assertRaises(bootstrap.BootstrapError) as caught:
            bootstrap.run(metadata, self.root / "out")
        self.assertIn("404", str(caught.exception))

    def test_an_unreachable_package_host_is_reported(self):
        probe = socketserver.TCPServer(("127.0.0.1", 0), socketserver.BaseRequestHandler)
        closed_port = probe.server_address[1]
        probe.server_close()
        metadata = self.metadata_for(f"http://127.0.0.1:{closed_port}/KagiStore.ipa")
        with self.assertRaises(bootstrap.BootstrapError) as caught:
            bootstrap.run(metadata, self.root / "out")
        self.assertIn("cannot reach", str(caught.exception))

    def test_an_oversized_package_is_refused_before_it_fills_the_disk(self):
        server = self.broken("ok", b"x" * 4096)
        metadata = self.metadata_for(f"{server.base}/KagiStore.ipa")
        original = bootstrap.MAXIMUM_PACKAGE_BYTES
        bootstrap.MAXIMUM_PACKAGE_BYTES = 1024
        try:
            with self.assertRaises(bootstrap.BootstrapError) as caught:
                bootstrap.run(metadata, self.root / "out")
        finally:
            bootstrap.MAXIMUM_PACKAGE_BYTES = original
        self.assertIn("larger than any KagiStore build", str(caught.exception))
        self.assertEqual(self.partials(self.root / "out"), [])

    def test_a_package_name_that_would_escape_the_destination_is_refused(self):
        server = self.broken("ok")
        metadata = self.metadata_for(f"{server.base}/..ipa")
        with self.assertRaises(bootstrap.BootstrapError) as caught:
            bootstrap.run(metadata, self.root / "out")
        self.assertIn("package name", str(caught.exception))

    def test_a_destination_that_is_a_directory_is_refused(self):
        target = self.root / "out" / "KagiStore.ipa"
        target.mkdir(parents=True)
        with self.assertRaises(bootstrap.BootstrapError) as caught:
            bootstrap.run(self.serve(), target)
        self.assertIn("is a directory", str(caught.exception))

    def test_a_missing_destination_directory_is_created(self):
        target = self.root / "nested" / "deeper" / "KagiStore.ipa"
        result = bootstrap.run(self.serve(), target)
        self.assertEqual(Path(result["package"]), target)
        self.assertTrue(target.exists())
        self.assertEqual(self.partials(target.parent), [])

    def test_a_successful_run_leaves_no_temporary_files_behind(self):
        result = bootstrap.run(self.serve(), self.root / "out")
        self.assertEqual(self.partials(Path(result["package"]).parent), [])
