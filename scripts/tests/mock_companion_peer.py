"""Independent Companion Protocol v1 test peer.

This intentionally does not import `scripts.companion_protocol`: framing,
JSON decoding, negotiation, sequence checking, session tracking, correlation,
and cancellation are implemented separately from the reference client and
follow the written RFC instead.
"""
from __future__ import annotations

import asyncio
import json
import secrets
import ssl
import struct
import time
import uuid
from dataclasses import dataclass
from typing import Any

WIRE_VERSION = 1
WIRE_ALPN = "kagistore-companion/1"
WIRE_LIMIT = 65_536
WIRE_MAX_DEPTH = 32
WIRE_MAX_SESSION_REQUESTS = 4_096
WIRE_MAX_IN_FLIGHT = 32
PEER_CAPABILITIES = frozenset(
    {"host.status", "diagnostics.echo", "diagnostics.delay"}
)


class PeerProtocolError(Exception):
    pass


def _reject_peer_constant(value: str) -> None:
    raise PeerProtocolError(f"non-finite JSON number {value}")


def _pairs_no_duplicates(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
    value: dict[str, Any] = {}
    for key, item in pairs:
        if key in value:
            raise PeerProtocolError("duplicate JSON property")
        value[key] = item
    return value


def _check_peer_depth(value: Any, depth: int = 0) -> None:
    if depth > WIRE_MAX_DEPTH:
        raise PeerProtocolError("JSON nesting limit exceeded")
    if isinstance(value, dict):
        for child in value.values():
            _check_peer_depth(child, depth + 1)
    elif isinstance(value, list):
        for child in value:
            _check_peer_depth(child, depth + 1)


def _wire_encode(value: dict[str, Any]) -> bytes:
    body = json.dumps(
        value,
        ensure_ascii=True,
        allow_nan=False,
        sort_keys=True,
        separators=(",", ":"),
    ).encode("utf-8")
    if not body or len(body) > WIRE_LIMIT:
        raise PeerProtocolError("frame outside peer limit")
    return struct.pack(">I", len(body)) + body


async def _wire_read(reader: asyncio.StreamReader) -> dict[str, Any]:
    head = await reader.readexactly(4)
    size = struct.unpack(">I", head)[0]
    if size < 1 or size > WIRE_LIMIT:
        raise PeerProtocolError("invalid peer frame length")
    body = await reader.readexactly(size)
    value = json.loads(
        body.decode("utf-8", "strict"),
        object_pairs_hook=_pairs_no_duplicates,
        parse_constant=_reject_peer_constant,
    )
    if not isinstance(value, dict):
        raise PeerProtocolError("top level must be object")
    _check_peer_depth(value)
    return value


def peer_tls_context(ca: str, cert: str, key: str) -> ssl.SSLContext:
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(cert, key)
    context.load_verify_locations(cafile=ca)
    context.verify_mode = ssl.CERT_REQUIRED
    context.minimum_version = ssl.TLSVersion.TLSv1_3
    context.set_alpn_protocols([WIRE_ALPN])
    return context


def _valid_uuid_hex(value: Any) -> bool:
    if not isinstance(value, str) or len(value) != 32 or value.lower() != value:
        return False
    try:
        return uuid.UUID(hex=value).hex == value
    except ValueError:
        return False


def _san_uri(certificate: dict[str, Any], prefix: str) -> str | None:
    for kind, name in certificate.get("subjectAltName", ()):
        if kind == "URI" and name.startswith(prefix):
            return name[len(prefix) :]
    return None


@dataclass
class _PeerSession:
    identity: str
    client_id: str
    session_id: str
    expires_at: float
    last_sequence: int = 0
    request_ids: set[str] | None = None

    def __post_init__(self) -> None:
        self.request_ids = set()


class IndependentMockCompanion:
    """TLS 1.3 mutual-auth peer exposing diagnostics only; no install operation."""

    def __init__(
        self,
        *,
        tls_context: ssl.SSLContext,
        host_id: str = "host-1",
        authorized_clients: frozenset[str] = frozenset({"client-1"}),
        supported_versions: tuple[int, ...] = (WIRE_VERSION,),
        capabilities: frozenset[str] = PEER_CAPABILITIES,
        session_ttl: float = 30.0,
        before_response: Any = None,
    ) -> None:
        self.tls_context = tls_context
        self.host_id = host_id
        self.authorized_clients = authorized_clients
        self.supported_versions = supported_versions
        self.capabilities = capabilities
        self.session_ttl = session_ttl
        self.before_response = before_response
        self.server: asyncio.AbstractServer | None = None
        self.host = "127.0.0.1"
        self.port = 0
        self.sessions_created: list[str] = []
        self._connections: set[asyncio.Task[Any]] = set()

    async def start(self) -> "IndependentMockCompanion":
        self.server = await asyncio.start_server(
            self._accept, self.host, 0, ssl=self.tls_context
        )
        address = self.server.sockets[0].getsockname()
        self.port = int(address[1])
        return self

    async def close(self) -> None:
        if self.server is not None:
            self.server.close()
            await self.server.wait_closed()
            self.server = None
        tasks = tuple(self._connections)
        for task in tasks:
            task.cancel()
        if tasks:
            await asyncio.gather(*tasks, return_exceptions=True)
        self._connections.clear()

    async def _accept(
        self, reader: asyncio.StreamReader, writer: asyncio.StreamWriter
    ) -> None:
        task = asyncio.current_task()
        if task is not None:
            self._connections.add(task)
        lock = asyncio.Lock()
        active: dict[str, asyncio.Task[None]] = {}
        try:
            tls = writer.get_extra_info("ssl_object")
            if tls is None or tls.selected_alpn_protocol() != WIRE_ALPN:
                return
            cert = tls.getpeercert()
            client_id = _san_uri(cert, "urn:kagistore:client:")
            if client_id is None:
                return
            hello = await _wire_read(reader)
            if hello.get("type") != "hello" or hello.get("client_id") != client_id:
                await self._send_error(writer, lock, "AUTHENTICATION_FAILED", "client identity mismatch")
                return
            versions = hello.get("versions")
            if (
                not isinstance(versions, list)
                or not versions
                or len(versions) > 8
                or any(type(version) is not int or version < 1 for version in versions)
                or versions != sorted(set(versions))
            ):
                await self._send_error(writer, lock, "MALFORMED_MESSAGE", "invalid version offer")
                return
            nonce = hello.get("client_nonce")
            if not isinstance(nonce, str) or len(nonce) != 64:
                await self._send_error(writer, lock, "AUTHENTICATION_FAILED", "invalid client nonce")
                return
            try:
                bytes.fromhex(nonce)
            except ValueError:
                await self._send_error(writer, lock, "AUTHENTICATION_FAILED", "invalid client nonce")
                return
            if client_id not in self.authorized_clients:
                await self._send_error(writer, lock, "AUTHORIZATION_DENIED", "client identity is not enrolled")
                return
            common = sorted(set(versions or ()) & set(self.supported_versions), reverse=True)
            if not common:
                await self._send_error(writer, lock, "VERSION_MISMATCH", "no common protocol version")
                return
            selected = common[0]
            if selected != WIRE_VERSION:
                await self._send_error(writer, lock, "VERSION_MISMATCH", "peer only implements v1")
                return
            session_id = uuid.uuid4().hex
            session = _PeerSession(
                self.host_id,
                client_id,
                session_id,
                time.monotonic() + self.session_ttl,
            )
            self.sessions_created.append(session_id)
            await self._send(
                writer,
                lock,
                {
                    "type": "hello_ack",
                    "version": selected,
                    "host_id": self.host_id,
                    "client_id": client_id,
                    "client_nonce": nonce,
                    "server_nonce": secrets.token_hex(32),
                    "session_id": session_id,
                    "expires_in_ms": max(1, int(self.session_ttl * 1000)),
                    "capabilities": sorted(self.capabilities),
                },
            )
            while True:
                message = await _wire_read(reader)
                if message.get("session_id") != session.session_id:
                    await self._send_rejection(writer, lock, message, "AUTHENTICATION_FAILED", "wrong session")
                    return
                if message.get("version") != WIRE_VERSION:
                    await self._send_rejection(writer, lock, message, "VERSION_MISMATCH", "in-session downgrade")
                    return
                request_id = message.get("request_id")
                sequence = message.get("sequence")
                if not _valid_uuid_hex(request_id) or type(sequence) is not int:
                    await self._send_rejection(writer, lock, message, "MALFORMED_MESSAGE", "invalid correlation fields")
                    return
                if len(session.request_ids or ()) >= WIRE_MAX_SESSION_REQUESTS:
                    await self._send_rejection(writer, lock, message, "SESSION_EXPIRED", "session request budget exhausted")
                    return
                if time.monotonic() >= session.expires_at:
                    await self._send_rejection(writer, lock, message, "SESSION_EXPIRED", "new authentication required")
                    return
                if sequence != session.last_sequence + 1 or request_id in session.request_ids:
                    await self._send_rejection(writer, lock, message, "REPLAY_REJECTED", "sequence or request ID replay")
                    return
                session.last_sequence = sequence
                session.request_ids.add(request_id)
                kind = message.get("type")
                if kind == "cancel":
                    target = message.get("target_request_id")
                    operation = active.get(target) if isinstance(target, str) else None
                    cancelled = operation is not None and not operation.done()
                    if cancelled:
                        operation.cancel()
                    await self._send(
                        writer,
                        lock,
                        {
                            "type": "cancel_ack",
                            "version": WIRE_VERSION,
                            "session_id": session.session_id,
                            "sequence": sequence,
                            "request_id": request_id,
                            "target_request_id": target,
                            "cancelled": cancelled,
                        },
                    )
                    continue
                if kind != "request":
                    await self._send_rejection(writer, lock, message, "MALFORMED_MESSAGE", "unknown message type")
                    return
                if len(active) >= WIRE_MAX_IN_FLIGHT:
                    await self._send_rejection(writer, lock, message, "RESOURCE_LIMIT", "too many concurrent requests")
                    continue
                operation = asyncio.create_task(
                    self._serve_request(writer, lock, session, message, active)
                )
                active[request_id] = operation
        except (
            asyncio.IncompleteReadError,
            ConnectionError,
            ssl.SSLError,
            PeerProtocolError,
            json.JSONDecodeError,
            UnicodeDecodeError,
            RecursionError,
        ):
            pass
        finally:
            for operation in tuple(active.values()):
                operation.cancel()
            if active:
                await asyncio.gather(*active.values(), return_exceptions=True)
            writer.close()
            try:
                await writer.wait_closed()
            except (ConnectionError, ssl.SSLError):
                pass
            if task is not None:
                self._connections.discard(task)

    async def _serve_request(
        self,
        writer: asyncio.StreamWriter,
        lock: asyncio.Lock,
        session: _PeerSession,
        message: dict[str, Any],
        active: dict[str, asyncio.Task[None]],
    ) -> None:
        request_id = message["request_id"]
        sequence = message["sequence"]
        capability = message.get("capability")
        payload = message.get("payload")
        try:
            if not isinstance(payload, dict) or not isinstance(capability, str):
                raise _RemoteFailure("MALFORMED_MESSAGE", "payload/capability invalid")
            if capability not in session_capabilities(self.capabilities):
                raise _RemoteFailure("UNSUPPORTED_CAPABILITY", "capability not offered")
            if capability == "host.status":
                result: dict[str, Any] = {"state": "available", "host_id": session.identity}
            elif capability == "diagnostics.echo":
                delay = payload.get("delay_ms", 0)
                if type(delay) is not int or not 0 <= delay <= 2_000:
                    raise _RemoteFailure("MALFORMED_MESSAGE", "delay_ms outside mock bound")
                if delay:
                    await asyncio.sleep(delay / 1000)
                result = {"echo": payload.get("value")}
            elif capability == "diagnostics.delay":
                wait = payload.get("wait_ms")
                if type(wait) is not int or not 1 <= wait <= 30_000:
                    raise _RemoteFailure("MALFORMED_MESSAGE", "wait_ms outside mock bound")
                await asyncio.sleep(wait / 1000)
                result = {"completed": True}
            else:
                raise _RemoteFailure("UNSUPPORTED_CAPABILITY", "operation unavailable")
            if self.before_response is not None:
                await self.before_response(message, result)
            await self._send(
                writer,
                lock,
                {
                    "type": "response",
                    "version": WIRE_VERSION,
                    "session_id": session.session_id,
                    "sequence": sequence,
                    "request_id": request_id,
                    "status": "ok",
                    "payload": result,
                },
            )
        except asyncio.CancelledError:
            try:
                await self._send(
                    writer,
                    lock,
                    {
                        "type": "response",
                        "version": WIRE_VERSION,
                        "session_id": session.session_id,
                        "sequence": sequence,
                        "request_id": request_id,
                        "status": "error",
                        "error_code": "CANCELLED",
                        "message": "diagnostic request cancelled",
                    },
                )
            except (ConnectionError, ssl.SSLError):
                pass
            raise
        except _RemoteFailure as error:
            await self._send(
                writer,
                lock,
                {
                    "type": "response",
                    "version": WIRE_VERSION,
                    "session_id": session.session_id,
                    "sequence": sequence,
                    "request_id": request_id,
                    "status": "error",
                    "error_code": error.code,
                    "message": error.message,
                },
            )
        except (ConnectionError, ssl.SSLError):
            pass
        finally:
            active.pop(request_id, None)

    @staticmethod
    async def _send(
        writer: asyncio.StreamWriter, lock: asyncio.Lock, message: dict[str, Any]
    ) -> None:
        frame = _wire_encode(message)
        async with lock:
            if writer.is_closing():
                return
            writer.write(frame)
            await writer.drain()

    async def _send_error(
        self,
        writer: asyncio.StreamWriter,
        lock: asyncio.Lock,
        code: str,
        message: str,
    ) -> None:
        await self._send(writer, lock, {"type": "error", "error_code": code, "message": message})

    async def _send_rejection(
        self,
        writer: asyncio.StreamWriter,
        lock: asyncio.Lock,
        request: dict[str, Any],
        code: str,
        message: str,
    ) -> None:
        await self._send(
            writer,
            lock,
            {
                "type": "response",
                "version": WIRE_VERSION,
                "session_id": request.get("session_id"),
                "sequence": request.get("sequence"),
                "request_id": request.get("request_id"),
                "status": "error",
                "error_code": code,
                "message": message,
            },
        )


class _RemoteFailure(Exception):
    def __init__(self, code: str, message: str) -> None:
        self.code = code
        self.message = message
        super().__init__(message)


def session_capabilities(capabilities: frozenset[str]) -> frozenset[str]:
    return capabilities
