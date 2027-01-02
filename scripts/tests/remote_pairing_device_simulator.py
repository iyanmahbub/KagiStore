#!/usr/bin/env python3
"""Independent device-role simulator for KagiStore's iOS 27 Pair-Setup host.

Run this from another device on the same trusted LAN while KagiStore displays
its six-digit pairing code:

    python3 scripts/tests/remote_pairing_device_simulator.py \
      --host 192.168.1.20 --port 49152 --code 123456 \
      --udid 00008140-0000000000000000

The host port must be the one actually advertised by Bonjour. This harness
does not scan guessed ports. It implements the client side independently and
verifies M2/M4, decrypts M6, and validates the accessory's Ed25519 signature.
It needs the Python 'cryptography' package; it is deliberately not run by the
repository's deferred validation workflow.
"""
from __future__ import annotations

import argparse
import base64
import hashlib
import hmac
import json
import secrets
import socket
import sys
from typing import Any

try:
    from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey, Ed25519PrivateKey
    from cryptography.hazmat.primitives.ciphers.aead import ChaCha20Poly1305
    from cryptography.hazmat.primitives.serialization import Encoding, PublicFormat
except ImportError as error:  # pragma: no cover - environment-dependent CLI guard
    raise SystemExit(
        "The simulator requires the 'cryptography' Python package. "
        "Install it in an isolated test environment and retry."
    ) from error


MAGIC = b"RPPairing"
MAX_FRAME = 65_535
WIDTH = 384
GENERATOR = 5
PAIR_SETUP_USER = b"Pair-Setup"
N = int(
    (
        "FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD129024E088A67CC74"
        "020BBEA63B139B22514A08798E3404DDEF9519B3CD3A431B302B0A6DF25F1437"
        "4FE1356D6D51C245E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7ED"
        "EE386BFB5A899FA5AE9F24117C4B1FE649286651ECE45B3DC2007CB8A163BF05"
        "98DA48361C55D39A69163FA8FD24CF5F83655D23DCA3AD961C62F356208552BB"
        "9ED529077096966D670C354E4ABC9804F1746C08CA18217C32905E462E36CE3B"
        "E39E772C180E86039B2783A2EC07A28FB5C55DF06F4C52C9DE2BCBF695581718"
        "3995497CEA956AE515D2261898FA051015728E5A8AAAC42DAD33170D04507A33"
        "A85521ABDF1CBA64ECFB850458DBEF0A8AEA71575D060C7DB3970F85A6E1E4C7"
        "ABF5AE8CDB0933D71E8C94E04A25619DCEE3D2261AD2EE6BF12FFA06D98A0864"
        "D87602733EC86A64521F2B18177B200CBBE117577A615D6C770988C0BAD946E2"
        "08E24FA074E5AB3143DB5BFCE0FD108E4B82D120A93AD2CAFFFFFFFFFFFFFFFF"
    ),
    16,
)


def sha512(*parts: bytes) -> bytes:
    digest = hashlib.sha512()
    for part in parts:
        digest.update(part)
    return digest.digest()


def minimal(value: int) -> bytes:
    return value.to_bytes(max(1, (value.bit_length() + 7) // 8), "big")


def padded(value: int) -> bytes:
    return value.to_bytes(WIDTH, "big")


def hkdf_sha512(ikm: bytes, salt: bytes, info: bytes, length: int = 32) -> bytes:
    prk = hmac.new(salt, ikm, hashlib.sha512).digest()
    output = bytearray()
    block = b""
    counter = 1
    while len(output) < length:
        block = hmac.new(prk, block + info + bytes((counter,)), hashlib.sha512).digest()
        output.extend(block)
        counter += 1
    return bytes(output[:length])


def tlv_encode(fields: list[tuple[int, bytes]]) -> bytes:
    output = bytearray()
    for kind, value in fields:
        if not value:
            output.extend((kind, 0))
            continue
        for offset in range(0, len(value), 255):
            chunk = value[offset : offset + 255]
            output.extend((kind, len(chunk)))
            output.extend(chunk)
    return bytes(output)


def tlv_decode(data: bytes) -> dict[int, bytes]:
    fields: dict[int, bytes] = {}
    previous_type: int | None = None
    previous_chunk_length = 0
    offset = 0
    while offset < len(data):
        if offset + 2 > len(data):
            raise ValueError("truncated TLV8 header")
        kind, length = data[offset], data[offset + 1]
        start = offset + 2
        end = start + length
        if end > len(data):
            raise ValueError("truncated TLV8 value")
        chunk = data[start:end]
        if (
            kind in fields
            and kind == previous_type
            and previous_chunk_length == 255
            and kind != 0xFF
        ):
            fields[kind] += chunk
        elif kind in fields:
            raise ValueError(f"duplicate TLV8 field 0x{kind:02x}")
        else:
            fields[kind] = chunk
        previous_type = kind
        previous_chunk_length = length
        offset = end
    return fields


def opack_length(output: bytearray, size: int, inline: int, ladder: tuple[int, int, int, int]) -> None:
    if size <= 0x20:
        output.append(inline + size)
    elif size <= 0xFF:
        output.extend((ladder[0], size))
    elif size <= 0xFFFF:
        output.append(ladder[1])
        output.extend(size.to_bytes(2, "little"))
    elif size <= 0xFFFFFFFF:
        output.append(ladder[2])
        output.extend(size.to_bytes(4, "little"))
    else:
        output.append(ladder[3])
        output.extend(size.to_bytes(8, "little"))


def opack_encode(value: Any) -> bytes:
    """Encode the scalar/dictionary subset used by the Pair-Setup M5 identity."""
    output = bytearray()

    def write(item: Any) -> None:
        if item is True:
            output.append(0x01)
        elif item is False:
            output.append(0x02)
        elif isinstance(item, int):
            if item <= 0x27:
                output.append(item + 8)
            elif item <= 0xFF:
                output.extend((0x30, item))
            elif item <= 0xFFFF:
                output.append(0x31)
                output.extend(item.to_bytes(2, "little"))
            else:
                raise ValueError("OPACK integer outside simulator subset")
        elif isinstance(item, str):
            raw = item.encode("utf-8")
            opack_length(output, len(raw), 0x40, (0x61, 0x62, 0x63, 0x64))
            output.extend(raw)
        elif isinstance(item, bytes):
            opack_length(output, len(item), 0x70, (0x91, 0x92, 0x93, 0x94))
            output.extend(item)
        elif isinstance(item, dict):
            if len(item) >= 15:
                raise ValueError("OPACK dictionary too large for simulator subset")
            output.append(0xE0 + len(item))
            for key, child in item.items():
                if not isinstance(key, str):
                    raise ValueError("OPACK dictionary keys must be strings")
                write(key)
                write(child)
        else:
            raise TypeError(f"unsupported OPACK value: {type(item).__name__}")

    write(value)
    return bytes(output)


def opack_decode(data: bytes) -> Any:
    """Decode the string/data/bool/int/dictionary subset used by host M6."""
    offset = 0

    def take(size: int) -> bytes:
        nonlocal offset
        if offset + size > len(data):
            raise ValueError("truncated OPACK")
        result = data[offset : offset + size]
        offset += size
        return result

    def sized_length(tag: int, inline: int) -> int:
        threshold = inline + 0x21
        if tag < threshold:
            return tag - inline
        width = {0: 1, 1: 2, 2: 4, 3: 8}.get(tag - threshold)
        if width is None:
            raise ValueError("invalid OPACK length tag")
        return int.from_bytes(take(width), "little")

    def read() -> Any:
        tag = take(1)[0]
        if tag == 0x01:
            return True
        if tag == 0x02:
            return False
        if 0x08 <= tag <= 0x2F:
            return tag - 8
        if 0x30 <= tag <= 0x33:
            return int.from_bytes(take(1 << (tag - 0x30)), "little")
        if 0x40 <= tag <= 0x64:
            return take(sized_length(tag, 0x40)).decode("utf-8")
        if 0x70 <= tag <= 0x94:
            return take(sized_length(tag, 0x70))
        if 0xE0 <= tag <= 0xEF:
            count = tag - 0xE0
            result: dict[str, Any] = {}
            for _ in range(count):
                key = read()
                if not isinstance(key, str) or key in result:
                    raise ValueError("invalid or duplicate OPACK dictionary key")
                result[key] = read()
            return result
        raise ValueError(f"unsupported OPACK tag 0x{tag:02x}")

    result = read()
    if offset != len(data):
        raise ValueError("trailing OPACK bytes")
    return result


class PairingPeer:
    def __init__(self, host: str, port: int, timeout: float = 20.0) -> None:
        self.socket = socket.create_connection((host, port), timeout=timeout)
        self.socket.settimeout(timeout)
        self.send_sequence = 0
        self.receive_sequence = 0

    def close(self) -> None:
        self.socket.close()

    def _read_exact(self, size: int) -> bytes:
        result = bytearray()
        while len(result) < size:
            chunk = self.socket.recv(size - len(result))
            if not chunk:
                raise EOFError("KagiStore closed the pairing connection")
            result.extend(chunk)
        return bytes(result)

    def send_value(self, value: dict[str, Any]) -> None:
        envelope = {
            "message": {"plain": {"_0": value}},
            "originatedBy": "host",
            "sequenceNumber": self.send_sequence,
        }
        body = json.dumps(
            envelope, ensure_ascii=True, allow_nan=False, separators=(",", ":")
        ).encode("utf-8")
        if not body or len(body) > MAX_FRAME:
            raise ValueError("RPPairing frame exceeds the protocol limit")
        self.socket.sendall(MAGIC + len(body).to_bytes(2, "big") + body)
        self.send_sequence += 1

    def receive_value(self) -> dict[str, Any]:
        marker = self._read_exact(len(MAGIC))
        if marker != MAGIC:
            raise ValueError("unexpected RPPairing frame marker")
        length = int.from_bytes(self._read_exact(2), "big")
        if not 1 <= length <= MAX_FRAME:
            raise ValueError("invalid RPPairing frame length")
        envelope = json.loads(self._read_exact(length).decode("utf-8"))
        if envelope.get("originatedBy") != "device":
            raise ValueError("server frame has the wrong origin role")
        if envelope.get("sequenceNumber") != self.receive_sequence:
            raise ValueError(
                f"server sequence mismatch: expected {self.receive_sequence}, "
                f"received {envelope.get('sequenceNumber')}"
            )
        self.receive_sequence += 1
        return envelope["message"]["plain"]["_0"]

    def send_tlv(self, fields: list[tuple[int, bytes]], *, new_session: bool) -> None:
        encoded = base64.b64encode(tlv_encode(fields)).decode("ascii")
        self.send_value(
            {
                "event": {
                    "_0": {
                        "pairingData": {
                            "_0": {
                                "data": encoded,
                                "kind": "setupManualPairing",
                                "startNewSession": new_session,
                            }
                        }
                    }
                }
            }
        )

    def receive_tlv(self, expected_state: int) -> dict[int, bytes]:
        message = self.receive_value()
        try:
            encoded = message["event"]["_0"]["pairingData"]["_0"]["data"]
        except (KeyError, TypeError) as error:
            raise ValueError("server did not return a Pair-Setup event") from error
        fields = tlv_decode(base64.b64decode(encoded, validate=True))
        if fields.get(0x06) != bytes((expected_state,)):
            if 0x07 in fields:
                raise ValueError(
                    f"pairing rejected with TLV error {fields[0x07].hex()}"
                )
            raise ValueError(f"expected Pair-Setup state M{expected_state}")
        return fields

    def handshake(self) -> None:
        self.send_value(
            {
                "request": {
                    "_0": {
                        "handshake": {
                            "_0": {
                                "wireProtocolVersion": 26,
                                "hostOptions": {"attemptPairVerify": False},
                            }
                        }
                    }
                }
            }
        )
        response = self.receive_value()
        handshake = response["response"]["_1"]["handshake"]["_0"]
        if handshake.get("wireProtocolVersion") != 26:
            raise ValueError("KagiStore did not negotiate RemotePairing wire v26")
        if handshake.get("deviceOptions", {}).get("allowsPairSetup") is not True:
            raise ValueError("KagiStore did not offer manual Pair-Setup")

    def pair(self, code: str, device_udid: str, device_name: str, device_model: str) -> dict[str, Any]:
        self.handshake()
        self.send_tlv([(0x00, b"\x00"), (0x06, b"\x01")], new_session=True)
        m2 = self.receive_tlv(0x02)
        salt = m2[0x02]
        server_public_bytes = m2[0x03]
        if len(salt) != 16 or len(server_public_bytes) != WIDTH:
            raise ValueError("M2 salt or SRP public value has an invalid width")

        # Independent SRP-6a client implementation for Pair-Setup.
        password_hash = sha512(PAIR_SETUP_USER + b":" + code.encode("ascii"))
        x = int.from_bytes(sha512(salt, password_hash), "big")
        multiplier = int.from_bytes(sha512(minimal(N), padded(GENERATOR)), "big")
        while True:
            private_a = secrets.randbits(256)
            client_public = pow(GENERATOR, private_a, N)
            client_public_bytes = minimal(client_public)
            if len(client_public_bytes) == WIDTH:
                break

        server_public = int.from_bytes(server_public_bytes, "big")
        if server_public % N == 0:
            raise ValueError("M2 contains an invalid SRP public value")
        scrambling = int.from_bytes(
            sha512(padded(client_public), padded(server_public)), "big"
        )
        client_base = (
            server_public - multiplier * pow(GENERATOR, x, N)
        ) % N
        shared_secret = pow(client_base, private_a + scrambling * x, N)
        session_key = sha512(minimal(shared_secret))
        h_n = sha512(minimal(N))
        h_g = sha512(minimal(GENERATOR))
        xor_hash = bytes(left ^ right for left, right in zip(h_n, h_g))
        client_proof = sha512(
            xor_hash,
            sha512(PAIR_SETUP_USER),
            salt,
            client_public_bytes,
            server_public_bytes,
            session_key,
        )
        expected_server_proof = sha512(client_public_bytes, client_proof, session_key)

        self.send_tlv(
            [
                (0x06, b"\x03"),
                (0x03, client_public_bytes),
                (0x04, client_proof),
            ],
            new_session=False,
        )
        m4 = self.receive_tlv(0x04)
        if not hmac.compare_digest(m4.get(0x04, b""), expected_server_proof):
            raise ValueError("M4 SRP server proof did not verify")

        encryption_key = hkdf_sha512(
            session_key, b"Pair-Setup-Encrypt-Salt", b"Pair-Setup-Encrypt-Info"
        )
        controller_sign_key = hkdf_sha512(
            session_key,
            b"Pair-Setup-Controller-Sign-Salt",
            b"Pair-Setup-Controller-Sign-Info",
        )
        device_identifier = str(__import__("uuid").uuid4()).upper()
        device_signing_key = Ed25519PrivateKey.generate()
        device_public_key = device_signing_key.public_key().public_bytes(
            Encoding.Raw, PublicFormat.Raw
        )
        device_signature = device_signing_key.sign(
            controller_sign_key + device_identifier.encode("utf-8") + device_public_key
        )
        device_info = opack_encode(
            {
                "altIRK": bytes(range(16)),
                "name": device_name,
                "model": device_model,
                "accountID": device_identifier,
                "remotepairing_udid": device_udid,
            }
        )
        m5_plaintext = tlv_encode(
            [
                (0x01, device_identifier.encode("utf-8")),
                (0x03, device_public_key),
                (0x0A, device_signature),
                (0x11, device_info),
            ]
        )
        nonce_m5 = b"\x00" * 4 + b"PS-Msg05"
        m5_ciphertext = ChaCha20Poly1305(encryption_key).encrypt(
            nonce_m5, m5_plaintext, None
        )
        self.send_tlv([(0x06, b"\x05"), (0x05, m5_ciphertext)], new_session=False)

        m6 = self.receive_tlv(0x06)
        m6_plaintext = ChaCha20Poly1305(encryption_key).decrypt(
            b"\x00" * 4 + b"PS-Msg06", m6[0x05], None
        )
        accessory = tlv_decode(m6_plaintext)
        host_identifier = accessory[0x01].decode("utf-8")
        host_public_key = accessory[0x03]
        host_signature = accessory[0x0A]
        accessory_sign_key = hkdf_sha512(
            session_key,
            b"Pair-Setup-Accessory-Sign-Salt",
            b"Pair-Setup-Accessory-Sign-Info",
        )
        Ed25519PublicKey.from_public_bytes(host_public_key).verify(
            host_signature,
            accessory_sign_key + accessory[0x01] + host_public_key,
        )
        host_info = opack_decode(accessory[0x11])
        if not isinstance(host_info, dict):
            raise ValueError("M6 accessory identity info is not an OPACK dictionary")
        if host_info.get("accountID") != host_identifier:
            raise ValueError("M6 accountID does not match the signed identifier")
        if not isinstance(host_info.get("altIRK"), bytes) or len(host_info["altIRK"]) != 16:
            raise ValueError("M6 altIRK is missing or malformed")
        if not isinstance(host_info.get("mac"), bytes) or len(host_info["mac"]) != 6:
            raise ValueError("M6 host address metadata is missing or malformed")
        if not isinstance(host_info.get("btAddr"), str) or not isinstance(
            host_info.get("remotepairing_serial_number"), str
        ):
            raise ValueError("M6 Bluetooth/serial metadata is missing")
        return {
            "device_identifier": device_identifier,
            "device_udid": device_udid,
            "host_identifier": host_identifier,
            "host_public_key_sha256": hashlib.sha256(host_public_key).hexdigest().upper(),
            "host_info": host_info,
            "m6_signature_verified": True,
            "m4_srp_proof_verified": True,
        }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", required=True, help="IP address from the resolved Bonjour endpoint")
    parser.add_argument("--port", required=True, type=int, help="port from the resolved Bonjour endpoint")
    parser.add_argument("--code", required=True, help="six-digit code shown by KagiStore")
    parser.add_argument("--udid", required=True, help="device UDID to include in the simulated M5 identity")
    parser.add_argument("--name", default="Independent Test iPhone")
    parser.add_argument("--model", default="iPhone17,1")
    parser.add_argument("--timeout", type=float, default=20.0)
    args = parser.parse_args()
    if len(args.code) != 6 or not args.code.isascii() or not args.code.isdigit():
        parser.error("--code must contain exactly six ASCII digits")
    if not 1 <= args.port <= 65535 or not 1 <= args.timeout <= 120:
        parser.error("--port or --timeout is outside its allowed range")

    peer = PairingPeer(args.host, args.port, args.timeout)
    try:
        result = peer.pair(args.code, args.udid, args.name, args.model)
    finally:
        peer.close()
    print(json.dumps(result, indent=2, sort_keys=True, default=lambda value: value.hex()))
    print("\nPair-Setup M1–M6 completed; M4 and M6 signatures verified.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
