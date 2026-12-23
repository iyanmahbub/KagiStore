"""Executable local proof for Companion Protocol v1 (mock peer only)."""
from __future__ import annotations

import asyncio
import json
import ssl
import struct
import subprocess
import tempfile
import unittest
import uuid
from pathlib import Path
from typing import Any
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from companion_protocol import (
    ALPN_PROTOCOL,
    MAX_FRAME_BYTES,
    AuthorizationError,
    CompanionProtocolClient,
    ConnectionLost,
    HostIdentityError,
    MessageIntegrityError,
    PeerAuthenticationError,
    RequestCancelled,
    RequestTimeout,
    SessionExpired,
    UnsupportedCapability,
    VersionMismatch,
    client_tls_context,
)
from mock_companion_peer import IndependentMockCompanion, peer_tls_context


def _make_leaf(
    directory: Path,
    name: str,
    *,
    san: str,
    extended_usage: str,
    ca_certificate: Path,
    ca_key: Path,
) -> tuple[Path, Path]:
    key = directory / f"{name}.key"
    request = directory / f"{name}.csr"
    certificate = directory / f"{name}.pem"
    extensions = directory / f"{name}.ext"
    extensions.write_text(
        "[v3_req]\n"
        "basicConstraints=critical,CA:FALSE\n"
        "keyUsage=critical,digitalSignature\n"
        f"extendedKeyUsage={extended_usage}\n"
        f"subjectAltName={san}\n",
        encoding="utf-8",
    )
    subprocess.run(
        [
            "openssl", "req", "-new", "-newkey", "ec",
            "-pkeyopt", "ec_paramgen_curve:P-256", "-nodes",
            "-keyout", str(key), "-out", str(request),
            "-subj", f"/CN={name}",
        ],
        check=True,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    subprocess.run(
        [
            "openssl", "x509", "-req", "-in", str(request),
            "-CA", str(ca_certificate), "-CAkey", str(ca_key),
            "-CAcreateserial", "-out", str(certificate), "-days", "2",
            "-sha256", "-extfile", str(extensions), "-extensions", "v3_req",
        ],
        check=True,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    return certificate, key


def _test_frame(message: dict[str, Any]) -> bytes:
    data = json.dumps(message, sort_keys=True, separators=(",", ":")).encode()
    return struct.pack(">I", len(data)) + data


async def _test_read_frame(reader: asyncio.StreamReader) -> dict[str, Any]:
    length = struct.unpack(">I", await reader.readexactly(4))[0]
    return json.loads((await reader.readexactly(length)).decode())


class _TLSRecordTamperProxy:
    """Flips a TLS 1.3 encrypted handshake/application record byte in transit."""

    def __init__(self, target_port: int) -> None:
        self.target_port = target_port
        self.server: asyncio.AbstractServer | None = None
        self.port = 0
        self.tampered = asyncio.Event()
        self._connections: set[asyncio.Task[Any]] = set()

    async def start(self) -> None:
        self.server = await asyncio.start_server(self._accept, "127.0.0.1", 0)
        self.port = int(self.server.sockets[0].getsockname()[1])

    async def close(self) -> None:
        if self.server is not None:
            self.server.close()
            await self.server.wait_closed()
        for task in tuple(self._connections):
            task.cancel()
        if self._connections:
            await asyncio.gather(*self._connections, return_exceptions=True)

    async def _accept(
        self, client_reader: asyncio.StreamReader, client_writer: asyncio.StreamWriter
    ) -> None:
        task = asyncio.current_task()
        if task is not None:
            self._connections.add(task)
        upstream_writer: asyncio.StreamWriter | None = None
        try:
            upstream_reader, upstream_writer = await asyncio.open_connection(
                "127.0.0.1", self.target_port
            )
            await asyncio.gather(
                self._relay(client_reader, upstream_writer, flip=False),
                self._relay(upstream_reader, client_writer, flip=True),
            )
        except (asyncio.CancelledError, ConnectionError, OSError):
            pass
        finally:
            client_writer.close()
            if upstream_writer is not None:
                upstream_writer.close()
            for writer in (client_writer, upstream_writer):
                if writer is not None:
                    try:
                        await writer.wait_closed()
                    except (ConnectionError, OSError, ssl.SSLError):
                        pass
            if task is not None:
                self._connections.discard(task)

    async def _relay(
        self,
        reader: asyncio.StreamReader,
        writer: asyncio.StreamWriter,
        *,
        flip: bool,
    ) -> None:
        while True:
            header = await reader.readexactly(5)
            size = int.from_bytes(header[3:5], "big")
            payload = bytearray(await reader.readexactly(size))
            if flip and not self.tampered.is_set() and header[0] == 23 and payload:
                payload[-1] ^= 1
                self.tampered.set()
            writer.write(header + payload)
            await writer.drain()


class CompanionProtocolTests(unittest.IsolatedAsyncioTestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls._temporary = tempfile.TemporaryDirectory(prefix="kagi-companion-test-")
        cls.directory = Path(cls._temporary.name)
        ca_key = cls.directory / "ca.key"
        ca_certificate = cls.directory / "ca.pem"
        subprocess.run(
            [
                "openssl", "req", "-x509", "-newkey", "ec",
                "-pkeyopt", "ec_paramgen_curve:P-256", "-nodes",
                "-keyout", str(ca_key), "-out", str(ca_certificate),
                "-days", "2", "-subj", "/CN=KagiStore Local Test CA",
                "-addext", "basicConstraints=critical,CA:TRUE",
                "-addext", "keyUsage=critical,keyCertSign,cRLSign",
            ],
            check=True,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        cls.ca_certificate = ca_certificate
        cls.host_certificate, cls.host_key = _make_leaf(
            cls.directory, "host",
            san="IP:127.0.0.1,URI:urn:kagistore:host:host-1",
            extended_usage="serverAuth",
            ca_certificate=ca_certificate,
            ca_key=ca_key,
        )
        cls.wrong_host_certificate, cls.wrong_host_key = _make_leaf(
            cls.directory, "wrong-host",
            san="IP:127.0.0.2,URI:urn:kagistore:host:host-1",
            extended_usage="serverAuth",
            ca_certificate=ca_certificate,
            ca_key=ca_key,
        )
        cls.client_certificate, cls.client_key = _make_leaf(
            cls.directory, "client",
            san="URI:urn:kagistore:client:client-1",
            extended_usage="clientAuth",
            ca_certificate=ca_certificate,
            ca_key=ca_key,
        )
        cls.unauthorized_certificate, cls.unauthorized_key = _make_leaf(
            cls.directory, "unauthorized-client",
            san="URI:urn:kagistore:client:client-evil",
            extended_usage="clientAuth",
            ca_certificate=ca_certificate,
            ca_key=ca_key,
        )

    @classmethod
    def tearDownClass(cls) -> None:
        cls._temporary.cleanup()

    async def asyncSetUp(self) -> None:
        self.peer: IndependentMockCompanion | None = None
        self._loop = asyncio.get_running_loop()
        self._old_exception_handler = self._loop.get_exception_handler()

        def ignore_expected_tls_handshake_failure(loop: asyncio.AbstractEventLoop, context: dict[str, Any]) -> None:
            error = context.get("exception")
            message = context.get("message", "")
            if message == "Error on transport creation for incoming connection" and isinstance(
                error, (ConnectionResetError, ssl.SSLError)
            ):
                return
            if self._old_exception_handler is not None:
                self._old_exception_handler(loop, context)
            else:
                loop.default_exception_handler(context)

        self._loop.set_exception_handler(ignore_expected_tls_handshake_failure)

    async def asyncTearDown(self) -> None:
        if self.peer is not None:
            await self.peer.close()
        self._loop.set_exception_handler(self._old_exception_handler)

    async def _start_peer(
        self,
        *,
        host_certificate: Path | None = None,
        host_key: Path | None = None,
        **kwargs: Any,
    ) -> IndependentMockCompanion:
        context = peer_tls_context(
            str(self.ca_certificate),
            str(host_certificate or self.host_certificate),
            str(host_key or self.host_key),
        )
        peer = IndependentMockCompanion(tls_context=context, **kwargs)
        self.peer = await peer.start()
        return self.peer

    def _client(
        self,
        peer: IndependentMockCompanion,
        *,
        certificate: Path | None = None,
        private_key: Path | None = None,
        client_id: str = "client-1",
        context: ssl.SSLContext | None = None,
        session_limit: int = 300,
        versions: tuple[int, ...] = (1,),
    ) -> CompanionProtocolClient:
        tls = context or client_tls_context(
            ca_file=str(self.ca_certificate),
            certificate_file=str(certificate or self.client_certificate),
            private_key_file=str(private_key or self.client_key),
        )
        return CompanionProtocolClient(
            host="127.0.0.1",
            port=peer.port,
            expected_host_id="host-1",
            client_id=client_id,
            tls_context=tls,
            session_limit_seconds=session_limit,
            versions=versions,
        )

    async def test_mutual_tls_session_negotiates_capabilities_and_correlates_requests(self) -> None:
        peer = await self._start_peer()
        client = self._client(peer)
        try:
            session = await client.connect()
            self.assertEqual(session.protocol_version, 1)
            self.assertEqual(session.host_id, "host-1")
            self.assertEqual(session.client_id, "client-1")
            self.assertIn("diagnostics.echo", session.capabilities)
            self.assertNotIn("device.install", session.capabilities)

            slow_id = uuid.uuid4().hex
            fast_id = uuid.uuid4().hex
            slow = asyncio.create_task(
                client.request(
                    "diagnostics.echo",
                    {"value": "slow", "delay_ms": 120},
                    request_id=slow_id,
                )
            )
            fast = asyncio.create_task(
                client.request(
                    "diagnostics.echo",
                    {"value": "fast", "delay_ms": 0},
                    request_id=fast_id,
                )
            )
            self.assertEqual(await fast, {"echo": "fast"})
            self.assertEqual(await slow, {"echo": "slow"})
            self.assertEqual(
                await client.request("host.status", {}),
                {"state": "available", "host_id": "host-1"},
            )
            with self.assertRaises(UnsupportedCapability):
                await client.request("device.install", {"ipa": "must-not-be-sent"})
        finally:
            await client.close()

    async def test_unauthenticated_client_certificate_is_rejected_by_tls(self) -> None:
        peer = await self._start_peer()
        context = ssl.create_default_context(
            ssl.Purpose.SERVER_AUTH, cafile=str(self.ca_certificate)
        )
        context.minimum_version = ssl.TLSVersion.TLSv1_3
        context.set_alpn_protocols([ALPN_PROTOCOL])
        client = self._client(peer, context=context)
        try:
            with self.assertRaises((PeerAuthenticationError, ConnectionLost)):
                await client.connect()
        finally:
            await client.close()

    async def test_advertised_client_identity_must_match_client_certificate(self) -> None:
        peer = await self._start_peer()
        client = self._client(peer, client_id="forged-client-id")
        try:
            with self.assertRaises(PeerAuthenticationError):
                await client.connect()
        finally:
            await client.close()

    async def test_valid_but_unauthorized_client_is_denied_by_host_policy(self) -> None:
        peer = await self._start_peer(authorized_clients=frozenset({"client-1"}))
        client = self._client(
            peer,
            certificate=self.unauthorized_certificate,
            private_key=self.unauthorized_key,
            client_id="client-evil",
        )
        try:
            with self.assertRaises(AuthorizationError):
                await client.connect()
        finally:
            await client.close()

    async def test_invalid_host_identity_is_rejected_before_protocol_hello(self) -> None:
        peer = await self._start_peer(
            host_certificate=self.wrong_host_certificate,
            host_key=self.wrong_host_key,
        )
        client = self._client(peer)
        try:
            with self.assertRaises(HostIdentityError):
                await client.connect()
        finally:
            await client.close()

    async def test_session_expiry_requires_fresh_authentication(self) -> None:
        peer = await self._start_peer(session_ttl=0.12)
        client = self._client(peer, session_limit=1)
        try:
            first = await client.connect()
            await asyncio.sleep(0.16)
            with self.assertRaises(SessionExpired):
                await client.request("host.status", {})
            second = await client.connect()
            self.assertNotEqual(first.session_id, second.session_id)
            self.assertEqual(len(peer.sessions_created), 2)
        finally:
            await client.close()

    async def test_host_enforces_expiry_even_for_a_client_that_keeps_the_socket(self) -> None:
        peer = await self._start_peer(session_ttl=0.08)
        context = client_tls_context(
            ca_file=str(self.ca_certificate),
            certificate_file=str(self.client_certificate),
            private_key_file=str(self.client_key),
        )
        reader, writer = await asyncio.open_connection(
            "127.0.0.1", peer.port, ssl=context, server_hostname="127.0.0.1"
        )
        try:
            nonce = "01" * 32
            writer.write(_test_frame({
                "type": "hello", "versions": [1],
                "client_id": "client-1", "client_nonce": nonce,
            }))
            await writer.drain()
            hello = await _test_read_frame(reader)
            await asyncio.sleep(0.11)
            writer.write(_test_frame({
                "type": "request", "version": 1,
                "session_id": hello["session_id"], "sequence": 1,
                "request_id": uuid.uuid4().hex,
                "capability": "host.status", "payload": {},
            }))
            await writer.drain()
            response = await _test_read_frame(reader)
            self.assertEqual(response["error_code"], "SESSION_EXPIRED")
        finally:
            writer.close()
            await writer.wait_closed()

    async def test_replayed_request_is_rejected_by_peer(self) -> None:
        peer = await self._start_peer()
        context = client_tls_context(
            ca_file=str(self.ca_certificate),
            certificate_file=str(self.client_certificate),
            private_key_file=str(self.client_key),
        )
        reader, writer = await asyncio.open_connection(
            "127.0.0.1", peer.port, ssl=context, server_hostname="127.0.0.1"
        )
        try:
            writer.write(_test_frame({
                "type": "hello", "versions": [1],
                "client_id": "client-1", "client_nonce": "02" * 32,
            }))
            await writer.drain()
            hello = await _test_read_frame(reader)
            request = {
                "type": "request", "version": 1,
                "session_id": hello["session_id"], "sequence": 1,
                "request_id": uuid.uuid4().hex,
                "capability": "host.status", "payload": {},
            }
            writer.write(_test_frame(request))
            await writer.drain()
            first = await _test_read_frame(reader)
            self.assertEqual(first["status"], "ok")
            writer.write(_test_frame(request))
            await writer.drain()
            replay = await _test_read_frame(reader)
            self.assertEqual(replay["error_code"], "REPLAY_REJECTED")
        finally:
            writer.close()
            await writer.wait_closed()

    async def test_protocol_version_mismatch_is_not_downgraded(self) -> None:
        peer = await self._start_peer(supported_versions=(2,))
        client = self._client(peer)
        try:
            with self.assertRaises(VersionMismatch):
                await client.connect()
        finally:
            await client.close()

    async def test_tls_12_peer_cannot_downgrade_the_client(self) -> None:
        context = peer_tls_context(
            str(self.ca_certificate), str(self.host_certificate), str(self.host_key)
        )
        context.minimum_version = ssl.TLSVersion.TLSv1_2
        context.maximum_version = ssl.TLSVersion.TLSv1_2
        peer = await IndependentMockCompanion(tls_context=context).start()
        self.peer = peer
        client = self._client(peer)
        try:
            with self.assertRaises((PeerAuthenticationError, ConnectionLost)):
                await client.connect()
        finally:
            await client.close()

    async def test_tls_record_tampering_fails_integrity_verification(self) -> None:
        peer = await self._start_peer()
        proxy = _TLSRecordTamperProxy(peer.port)
        await proxy.start()
        client = CompanionProtocolClient(
            host="127.0.0.1",
            port=proxy.port,
            expected_host_id="host-1",
            client_id="client-1",
            tls_context=client_tls_context(
                ca_file=str(self.ca_certificate),
                certificate_file=str(self.client_certificate),
                private_key_file=str(self.client_key),
            ),
        )
        try:
            with self.assertRaises(MessageIntegrityError):
                await client.connect()
            self.assertTrue(proxy.tampered.is_set(), "proxy must corrupt an encrypted TLS record")
        finally:
            await client.close()
            await proxy.close()

    async def test_cancellation_is_correlated_and_timeout_requires_reconnect(self) -> None:
        peer = await self._start_peer()
        client = self._client(peer)
        try:
            await client.connect()
            request_id = uuid.uuid4().hex
            pending = asyncio.create_task(
                client.request(
                    "diagnostics.delay", {"wait_ms": 1_000},
                    request_id=request_id, timeout=2,
                )
            )
            await asyncio.sleep(0.05)
            self.assertTrue(await client.cancel_request(request_id))
            with self.assertRaises(RequestCancelled):
                await pending

            with self.assertRaises(RequestTimeout):
                await client.request(
                    "diagnostics.echo", {"value": "slow", "delay_ms": 500},
                    timeout=0.03,
                )
            self.assertIsNone(client.session)
            new_session = await client.connect()
            self.assertIsNotNone(new_session.session_id)
            self.assertEqual(await client.request("host.status", {}), {
                "state": "available", "host_id": "host-1"
            })
        finally:
            await client.close()

    async def test_capability_intersection_excludes_unimplemented_operations(self) -> None:
        peer = await self._start_peer(capabilities=frozenset({"host.status"}))
        client = self._client(peer)
        try:
            session = await client.connect()
            self.assertEqual(session.capabilities, frozenset({"host.status"}))
            with self.assertRaises(UnsupportedCapability):
                await client.request("diagnostics.echo", {"value": "not available"})
        finally:
            await client.close()

    async def test_frame_limits_and_duplicate_json_properties_are_rejected(self) -> None:
        from companion_protocol import MalformedMessage, _encode_frame, _read_frame
        from mock_companion_peer import PeerProtocolError, _wire_read

        with self.assertRaises(MalformedMessage):
            _encode_frame({"body": "x" * MAX_FRAME_BYTES})
        reader = asyncio.StreamReader()
        body = b'{"a":1,"a":2}'
        reader.feed_data(struct.pack(">I", len(body)) + body)
        with self.assertRaises(MalformedMessage):
            await _read_frame(reader)

        nonfinite_reader = asyncio.StreamReader()
        nonfinite = b'{"value":NaN}'
        nonfinite_reader.feed_data(struct.pack(">I", len(nonfinite)) + nonfinite)
        with self.assertRaises(MalformedMessage):
            await _read_frame(nonfinite_reader)

        deeply_nested = (b'{"x":' * 34) + b'0' + (b'}' * 34)
        nested_reader = asyncio.StreamReader()
        nested_reader.feed_data(struct.pack(">I", len(deeply_nested)) + deeply_nested)
        with self.assertRaises(MalformedMessage):
            await _read_frame(nested_reader)

        independent_nested = asyncio.StreamReader()
        independent_nested.feed_data(struct.pack(">I", len(deeply_nested)) + deeply_nested)
        with self.assertRaises(PeerProtocolError):
            await _wire_read(independent_nested)

        independent_reader = asyncio.StreamReader()
        independent_reader.feed_data(struct.pack(">I", len(nonfinite)) + nonfinite)
        with self.assertRaises(PeerProtocolError):
            await _wire_read(independent_reader)


if __name__ == "__main__":
    unittest.main()
