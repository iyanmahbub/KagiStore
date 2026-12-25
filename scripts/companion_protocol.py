"""KagiStore Companion Protocol v1 reference client.

This module proves the transport-neutral message/session rules in
`docs/engineering/companion-protocol-v1.md`. It is not wired to the iOS app,
Apple RemotePairing, or installation. TLS is delegated to Python's platform
OpenSSL binding; application code never implements cryptographic primitives.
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
from typing import Any, Protocol

PROTOCOL_VERSION = 1
ALPN_PROTOCOL = "kagistore-companion/1"
MAX_FRAME_BYTES = 65_536
MAX_NESTING = 32
MAX_SESSION_SECONDS = 300
MAX_SESSION_REQUESTS = 4_096
MAX_IN_FLIGHT_REQUESTS = 32


class CompanionError(Exception):
    """Base error for protocol, transport, authentication, and remote failures."""


class PeerAuthenticationError(CompanionError):
    pass


class HostIdentityError(PeerAuthenticationError):
    pass


class ClientIdentityError(PeerAuthenticationError):
    pass


class AuthorizationError(CompanionError):
    pass


class VersionMismatch(CompanionError):
    pass


class ProtocolDowngrade(CompanionError):
    pass


class SessionExpired(CompanionError):
    pass


class ReplayRejected(CompanionError):
    pass


class MessageIntegrityError(CompanionError):
    pass


class MalformedMessage(CompanionError):
    pass


class ConnectionLost(CompanionError):
    pass


class RequestTimeout(CompanionError):
    pass


class RequestCancelled(CompanionError):
    pass


class UnsupportedCapability(CompanionError):
    pass


class RemoteOperationError(CompanionError):
    def __init__(self, code: str, message: str = "") -> None:
        self.code = code
        super().__init__(f"{code}: {message}" if message else code)


class AsyncByteTransport(Protocol):
    """Framed-object I/O seam; concrete transports own authenticated channels."""

    async def send(self, message: dict[str, Any]) -> None: ...

    async def receive(self) -> dict[str, Any]: ...

    async def close(self) -> None: ...


@dataclass(frozen=True)
class SessionInfo:
    session_id: str
    host_id: str
    client_id: str
    protocol_version: int
    capabilities: frozenset[str]
    expires_at_monotonic: float


@dataclass
class _PendingRequest:
    sequence: int
    future: asyncio.Future[dict[str, Any]]
    is_cancel: bool = False
    target_request_id: str | None = None


def client_tls_context(
    *, ca_file: str, certificate_file: str, private_key_file: str
) -> ssl.SSLContext:
    """Build a TLS 1.3+ mTLS client context; key bytes stay in the TLS provider."""
    context = ssl.create_default_context(ssl.Purpose.SERVER_AUTH, cafile=ca_file)
    context.load_cert_chain(certificate_file, private_key_file)
    context.minimum_version = ssl.TLSVersion.TLSv1_3
    context.set_alpn_protocols([ALPN_PROTOCOL])
    if context.verify_mode != ssl.CERT_REQUIRED or not context.check_hostname:
        raise ValueError("mutual TLS and hostname verification are required")
    return context


def server_tls_context(
    *, ca_file: str, certificate_file: str, private_key_file: str
) -> ssl.SSLContext:
    """Build a TLS 1.3+ server context requiring a CA-authenticated client cert."""
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(certificate_file, private_key_file)
    context.load_verify_locations(cafile=ca_file)
    context.verify_mode = ssl.CERT_REQUIRED
    context.minimum_version = ssl.TLSVersion.TLSv1_3
    context.set_alpn_protocols([ALPN_PROTOCOL])
    return context


def _object_without_duplicate_keys(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
    result: dict[str, Any] = {}
    for key, value in pairs:
        if key in result:
            raise MalformedMessage(f"duplicate JSON member {key!r}")
        result[key] = value
    return result


def _reject_constant(value: str) -> None:
    raise MalformedMessage(f"non-finite JSON number {value}")


def _check_json_depth(value: Any, depth: int = 0) -> None:
    if depth > MAX_NESTING:
        raise MalformedMessage("JSON nesting limit exceeded")
    if isinstance(value, dict):
        for key, child in value.items():
            if not isinstance(key, str):
                raise MalformedMessage("JSON object keys must be strings")
            _check_json_depth(child, depth + 1)
    elif isinstance(value, list):
        for child in value:
            _check_json_depth(child, depth + 1)


def _encode_frame(message: dict[str, Any], maximum: int = MAX_FRAME_BYTES) -> bytes:
    try:
        body = json.dumps(
            message,
            ensure_ascii=True,
            allow_nan=False,
            sort_keys=True,
            separators=(",", ":"),
        ).encode("utf-8")
    except (TypeError, ValueError, RecursionError) as error:
        raise MalformedMessage("message is not a bounded JSON value") from error
    if not body or len(body) > maximum:
        raise MalformedMessage(f"frame size {len(body)} exceeds 1..{maximum}")
    return struct.pack(">I", len(body)) + body


async def _read_frame(
    reader: asyncio.StreamReader, maximum: int = MAX_FRAME_BYTES
) -> dict[str, Any]:
    try:
        header = await reader.readexactly(4)
        size = struct.unpack(">I", header)[0]
        if not 1 <= size <= maximum:
            raise MalformedMessage(f"frame length {size} exceeds 1..{maximum}")
        body = await reader.readexactly(size)
    except asyncio.IncompleteReadError as error:
        raise ConnectionLost("peer closed during a frame") from error
    except ssl.SSLError as error:
        raise MessageIntegrityError("TLS record authentication failed") from error
    try:
        value = json.loads(
            body.decode("utf-8", errors="strict"),
            object_pairs_hook=_object_without_duplicate_keys,
            parse_constant=_reject_constant,
        )
    except CompanionError:
        raise
    except (UnicodeDecodeError, json.JSONDecodeError, RecursionError) as error:
        raise MalformedMessage("frame is not valid bounded UTF-8 JSON") from error
    if not isinstance(value, dict):
        raise MalformedMessage("top-level frame must be a JSON object")
    _check_json_depth(value)
    return value


class TLSStreamTransport:
    """TLS-backed framed transport. The protocol layer can inject another transport."""

    def __init__(
        self,
        reader: asyncio.StreamReader,
        writer: asyncio.StreamWriter,
        *,
        maximum_frame_bytes: int = MAX_FRAME_BYTES,
        io_timeout: float = 5.0,
    ) -> None:
        self._reader = reader
        self._writer = writer
        self._maximum = maximum_frame_bytes
        self._io_timeout = io_timeout
        self.peer_host_id: str | None = None
        self._write_lock = asyncio.Lock()

    @classmethod
    async def connect(
        cls,
        host: str,
        port: int,
        context: ssl.SSLContext,
        *,
        timeout: float,
        expected_host_id: str,
        maximum_frame_bytes: int = MAX_FRAME_BYTES,
    ) -> "TLSStreamTransport":
        if context.verify_mode != ssl.CERT_REQUIRED or not context.check_hostname:
            raise ValueError("TLS client context must require trusted host identity")
        context.minimum_version = max(context.minimum_version, ssl.TLSVersion.TLSv1_3)
        try:
            reader, writer = await asyncio.wait_for(
                asyncio.open_connection(
                    host,
                    port,
                    ssl=context,
                    server_hostname=host,
                    ssl_handshake_timeout=timeout,
                ),
                timeout=timeout,
            )
        except ssl.SSLCertVerificationError as error:
            raise HostIdentityError("host certificate or DNS identity rejected") from error
        except ssl.SSLError as error:
            reason = str(getattr(error, "reason", "")).upper()
            if any(token in reason for token in (
                "BAD_RECORD_MAC", "DECRYPTION_FAILED", "BAD_DECRYPT", "RECORD_LAYER_FAILURE"
            )):
                raise MessageIntegrityError("TLS record authentication failed") from error
            raise PeerAuthenticationError("TLS 1.3 mutual authentication failed") from error
        except (OSError, asyncio.TimeoutError) as error:
            raise ConnectionLost("TLS connection could not be established") from error
        transport = cls(
            reader,
            writer,
            maximum_frame_bytes=maximum_frame_bytes,
            io_timeout=timeout,
        )
        ssl_object = writer.get_extra_info("ssl_object")
        if ssl_object is None or ssl_object.selected_alpn_protocol() != ALPN_PROTOCOL:
            await transport.close()
            raise ProtocolDowngrade("required companion ALPN was not negotiated")
        peer = ssl_object.getpeercert()
        if _host_identity(peer) != expected_host_id:
            await transport.close()
            raise HostIdentityError("host certificate URI identity does not match the pinned host ID")
        transport.peer_host_id = expected_host_id
        return transport

    async def send(self, message: dict[str, Any]) -> None:
        frame = _encode_frame(message, self._maximum)
        async with self._write_lock:
            if self._writer.is_closing():
                raise ConnectionLost("connection is closed")
            self._writer.write(frame)
            try:
                await asyncio.wait_for(self._writer.drain(), timeout=self._io_timeout)
            except ssl.SSLError as error:
                raise MessageIntegrityError("TLS record authentication failed") from error
            except (OSError, asyncio.TimeoutError) as error:
                raise ConnectionLost("TLS send failed or timed out") from error

    async def receive(self) -> dict[str, Any]:
        try:
            return await asyncio.wait_for(
                _read_frame(self._reader, self._maximum), timeout=self._io_timeout
            )
        except ssl.SSLError as error:
            raise MessageIntegrityError("TLS record authentication failed") from error
        except asyncio.TimeoutError as error:
            raise RequestTimeout("TLS receive timed out") from error

    async def close(self) -> None:
        if not self._writer.is_closing():
            self._writer.close()
        try:
            await self._writer.wait_closed()
        except (OSError, ssl.SSLError):
            pass


def _host_identity(certificate: dict[str, Any]) -> str | None:
    for kind, value in certificate.get("subjectAltName", ()):
        if kind == "URI" and isinstance(value, str):
            prefix = "urn:kagistore:host:"
            if value.startswith(prefix):
                return value[len(prefix) :]
    return None


def _client_identity(certificate: dict[str, Any]) -> str | None:
    for kind, value in certificate.get("subjectAltName", ()):
        if kind == "URI" and isinstance(value, str):
            prefix = "urn:kagistore:client:"
            if value.startswith(prefix):
                return value[len(prefix) :]
    return None


class CompanionProtocolClient:
    """Authenticated session protocol over an injected framed byte transport."""

    def __init__(
        self,
        *,
        host: str,
        port: int,
        expected_host_id: str,
        client_id: str,
        tls_context: ssl.SSLContext,
        versions: tuple[int, ...] = (PROTOCOL_VERSION,),
        supported_capabilities: frozenset[str] = frozenset(
            {"host.status", "diagnostics.echo", "diagnostics.delay"}
        ),
        io_timeout: float = 5.0,
        session_limit_seconds: int = MAX_SESSION_SECONDS,
        transport_factory: Any = TLSStreamTransport.connect,
    ) -> None:
        if (
            not versions
            or len(versions) > 8
            or any(type(version) is not int or version < 1 for version in versions)
            or tuple(sorted(set(versions))) != versions
        ):
            raise ValueError("protocol versions must be up to eight unique positive integers in increasing order")
        if PROTOCOL_VERSION not in versions:
            raise ValueError("client must include protocol version 1")
        if not 1 <= session_limit_seconds <= MAX_SESSION_SECONDS:
            raise ValueError("session lifetime limit must be 1..300 seconds")
        self.host = host
        self.port = port
        self.expected_host_id = expected_host_id
        self.client_id = client_id
        self._tls_context = tls_context
        self._versions = versions
        self._capabilities = supported_capabilities
        self._io_timeout = io_timeout
        self._session_limit = session_limit_seconds
        self._transport_factory = transport_factory
        self._transport: AsyncByteTransport | None = None
        self._session: SessionInfo | None = None
        self._next_sequence = 0
        self._used_request_ids: set[str] = set()
        self._pending: dict[str, _PendingRequest] = {}
        self._reader_task: asyncio.Task[None] | None = None
        self._send_lock = asyncio.Lock()

    @property
    def session(self) -> SessionInfo | None:
        return self._session

    async def connect(self) -> SessionInfo:
        await self.close()
        try:
            transport = await self._transport_factory(
                self.host,
                self.port,
                self._tls_context,
                timeout=self._io_timeout,
                expected_host_id=self.expected_host_id,
            )
        except CompanionError:
            raise
        except ssl.SSLCertVerificationError as error:
            raise HostIdentityError("host certificate rejected") from error
        except ssl.SSLError as error:
            raise PeerAuthenticationError("mutual TLS authentication failed") from error
        self._transport = transport
        client_nonce = secrets.token_hex(32)
        try:
            await transport.send(
                {
                    "type": "hello",
                    "versions": list(self._versions),
                    "client_id": self.client_id,
                    "client_nonce": client_nonce,
                }
            )
            response = await asyncio.wait_for(transport.receive(), timeout=self._io_timeout)
        except asyncio.CancelledError:
            await self.close()
            raise
        except Exception:
            await self.close()
            raise
        if response.get("type") == "error":
            await self.close()
            self._raise_remote_error(response)
        if response.get("type") != "hello_ack":
            await self.close()
            raise MalformedMessage("expected hello_ack")
        version = response.get("version")
        if version != PROTOCOL_VERSION or version not in self._versions:
            await self.close()
            raise VersionMismatch("host selected an unoffered protocol version")
        if response.get("client_nonce") != client_nonce:
            await self.close()
            raise PeerAuthenticationError("hello nonce was not bound to the TLS session")
        host_id = response.get("host_id")
        if host_id != self.expected_host_id:
            await self.close()
            raise HostIdentityError("authenticated certificate identity and host ID disagree")
        if response.get("client_id") != self.client_id:
            await self.close()
            raise ClientIdentityError("host did not bind the configured client certificate identity")
        server_nonce = response.get("server_nonce")
        if not isinstance(server_nonce, str) or len(server_nonce) != 64:
            await self.close()
            raise MalformedMessage("server nonce must contain 32 random bytes as hex")
        try:
            bytes.fromhex(server_nonce)
        except ValueError as error:
            await self.close()
            raise MalformedMessage("server nonce is not hexadecimal") from error
        session_id = response.get("session_id")
        try:
            parsed_session_id = uuid.UUID(hex=session_id)
        except (ValueError, TypeError, AttributeError) as error:
            await self.close()
            raise MalformedMessage("session_id must be a UUID") from error
        if parsed_session_id.hex != session_id:
            await self.close()
            raise MalformedMessage("session_id must use canonical lowercase hex")
        lifetime_ms = response.get("expires_in_ms")
        if type(lifetime_ms) is not int or not 1 <= lifetime_ms <= self._session_limit * 1000:
            await self.close()
            raise MalformedMessage("host supplied invalid session lifetime")
        capabilities = response.get("capabilities")
        if not isinstance(capabilities, list) or len(capabilities) > 128 or any(
            not isinstance(item, str) or len(item) > 128 for item in capabilities
        ) or len(set(capabilities)) != len(capabilities):
            await self.close()
            raise MalformedMessage("capability list is malformed")
        self._session = SessionInfo(
            session_id=session_id,
            host_id=host_id,
            client_id=self.client_id,
            protocol_version=version,
            capabilities=frozenset(capabilities) & self._capabilities,
            expires_at_monotonic=time.monotonic() + lifetime_ms / 1000,
        )
        self._next_sequence = 0
        self._used_request_ids.clear()
        self._reader_task = asyncio.create_task(self._reader_loop())
        return self._session

    async def request(
        self,
        capability: str,
        payload: dict[str, Any],
        *,
        timeout: float | None = None,
        request_id: str | None = None,
    ) -> dict[str, Any]:
        session = self._require_session()
        if capability not in session.capabilities:
            raise UnsupportedCapability(capability)
        identifier = request_id or uuid.uuid4().hex
        self._validate_request_id(identifier)
        if len(self._pending) >= MAX_IN_FLIGHT_REQUESTS - 1:
            raise CompanionError("in-flight request limit reached (one control slot reserved)")
        if identifier in self._used_request_ids:
            raise ReplayRejected("request ID was already used in this session")
        sequence = self._next_seq()
        self._used_request_ids.add(identifier)
        future = asyncio.get_running_loop().create_future()
        self._pending[identifier] = _PendingRequest(sequence, future)
        try:
            await self._send(
                {
                    "type": "request",
                    "version": PROTOCOL_VERSION,
                    "session_id": session.session_id,
                    "sequence": sequence,
                    "request_id": identifier,
                    "capability": capability,
                    "payload": payload,
                }
            )
            response = await asyncio.wait_for(
                asyncio.shield(future), timeout=timeout or self._io_timeout
            )
        except asyncio.TimeoutError as error:
            abandoned = self._pending.pop(identifier, None)
            if abandoned is not None and not abandoned.future.done():
                abandoned.future.cancel()
            await self._invalidate_session()
            raise RequestTimeout(
                "request timed out; remote outcome is unknown and was not retried"
            ) from error
        except asyncio.CancelledError:
            # A caller cancelling its task is explicit cancellation. Try the
            # protocol cancel before discarding the connection; if the outcome
            # is uncertain, close rather than reusing the session.
            try:
                await asyncio.shield(self.cancel_request(identifier))
            except Exception:
                await self._invalidate_session()
            raise
        finally:
            self._pending.pop(identifier, None)
        if response.get("type") != "response":
            raise MalformedMessage("expected response frame")
        if response.get("status") == "error":
            code = response.get("error_code")
            if code == "SESSION_EXPIRED":
                await self._invalidate_session()
                raise SessionExpired("host expired the session")
            if code == "REPLAY_REJECTED":
                await self._invalidate_session()
                raise ReplayRejected("host rejected replayed request")
            if code == "CANCELLED":
                raise RequestCancelled("host acknowledged request cancellation")
            raise RemoteOperationError(str(code), str(response.get("message", "")))
        result = response.get("payload")
        if not isinstance(result, dict):
            raise MalformedMessage("response payload must be an object")
        return result

    async def cancel_request(
        self, target_request_id: str, *, timeout: float | None = None
    ) -> bool:
        session = self._require_session()
        self._validate_request_id(target_request_id)
        target = self._pending.get(target_request_id)
        if target is None:
            return False
        if len(self._pending) >= MAX_IN_FLIGHT_REQUESTS:
            raise CompanionError("maximum in-flight request count reached")
        cancel_id = uuid.uuid4().hex
        if cancel_id in self._used_request_ids:
            raise ReplayRejected("generated cancellation ID was already used")
        sequence = self._next_seq()
        self._used_request_ids.add(cancel_id)
        future = asyncio.get_running_loop().create_future()
        self._pending[cancel_id] = _PendingRequest(
            sequence, future, is_cancel=True, target_request_id=target_request_id
        )
        try:
            await self._send(
                {
                    "type": "cancel",
                    "version": PROTOCOL_VERSION,
                    "session_id": session.session_id,
                    "sequence": sequence,
                    "request_id": cancel_id,
                    "target_request_id": target_request_id,
                }
            )
            response = await asyncio.wait_for(
                asyncio.shield(future), timeout=timeout or self._io_timeout
            )
            return response.get("type") == "cancel_ack" and response.get("cancelled") is True
        except asyncio.TimeoutError as error:
            await self._invalidate_session()
            raise RequestTimeout("cancellation acknowledgement timed out") from error
        finally:
            self._pending.pop(cancel_id, None)

    def _require_session(self) -> SessionInfo:
        session = self._session
        if session is None or self._transport is None:
            raise ConnectionLost("no authenticated companion session")
        if time.monotonic() >= session.expires_at_monotonic:
            raise SessionExpired("local session lease expired; re-authentication required")
        return session

    def _next_seq(self) -> int:
        if self._next_sequence >= MAX_SESSION_REQUESTS:
            raise SessionExpired("session request limit reached; authenticate a fresh session")
        self._next_sequence += 1
        return self._next_sequence

    async def _send(self, message: dict[str, Any]) -> None:
        transport = self._transport
        if transport is None:
            raise ConnectionLost("no active transport")
        async with self._send_lock:
            await transport.send(message)

    async def _reader_loop(self) -> None:
        try:
            while self._transport is not None:
                message = await self._transport.receive()
                self._dispatch(message)
        except asyncio.CancelledError:
            raise
        except Exception as error:
            failure = error if isinstance(error, CompanionError) else ConnectionLost(str(error))
            for pending in tuple(self._pending.values()):
                if not pending.future.done():
                    pending.future.set_exception(failure)
            await self.close()

    def _dispatch(self, message: dict[str, Any]) -> None:
        if message.get("version") != PROTOCOL_VERSION:
            raise VersionMismatch("response version changed within session")
        session = self._session
        if session is None or message.get("session_id") != session.session_id:
            raise PeerAuthenticationError("response is not bound to the active session")
        request_id = message.get("request_id")
        pending = self._pending.get(request_id) if isinstance(request_id, str) else None
        if pending is None:
            raise ReplayRejected("unsolicited or duplicate response ID")
        if message.get("sequence") != pending.sequence:
            raise ReplayRejected("response sequence does not match its request")
        if pending.is_cancel:
            if (
                message.get("type") != "cancel_ack"
                or message.get("target_request_id") != pending.target_request_id
            ):
                raise MalformedMessage("cancellation response correlation failed")
        elif message.get("type") != "response":
            raise MalformedMessage("unexpected response message type")
        if not pending.future.done():
            pending.future.set_result(message)

    async def _invalidate_session(self) -> None:
        await self.close()

    async def close(self) -> None:
        task = self._reader_task
        self._reader_task = None
        if task is not None and task is not asyncio.current_task():
            task.cancel()
            try:
                await task
            except asyncio.CancelledError:
                pass
        transport = self._transport
        self._transport = None
        self._session = None
        if transport is not None:
            await transport.close()
        for pending in tuple(self._pending.values()):
            if not pending.future.done():
                pending.future.set_exception(ConnectionLost("session closed"))
        self._pending.clear()

    @staticmethod
    def _validate_request_id(identifier: str) -> None:
        try:
            parsed = uuid.UUID(hex=identifier)
        except (ValueError, AttributeError) as error:
            raise MalformedMessage("request ID must be a UUID") from error
        if parsed.hex != identifier:
            raise MalformedMessage("request ID must use canonical lowercase hex")

    @staticmethod
    def _raise_remote_error(message: dict[str, Any]) -> None:
        code = message.get("error_code")
        detail = str(message.get("message", ""))
        if code == "VERSION_MISMATCH":
            raise VersionMismatch(detail or "no common protocol version")
        if code == "AUTHORIZATION_DENIED":
            raise AuthorizationError(detail or "client is not authorized")
        if code == "AUTHENTICATION_FAILED":
            raise PeerAuthenticationError(detail or "authentication failed")
        raise RemoteOperationError(str(code), detail)
