"""Deterministic, independent reference vector for Apple Pair-Setup SRP-6a.

This checks the published Pair-Setup transcript conventions against fixed inputs.
It is intentionally a reference-model test, not a claim that it executes the
production OpenSSL bridge; the iOS/Xcode test suite remains the integration gate.
"""
from __future__ import annotations

import hashlib
import pathlib
import unittest


ROOT = pathlib.Path(__file__).resolve().parents[2]
CSRP_SOURCE = ROOT / "KagiStoreKit/Sources/CSRP/CSRP.c"

N = int(
    "".join(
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
        )
    ),
    16,
)
WIDTH = 384
SALT = bytes(range(16))
PASSWORD = b"123456"
A_PRIVATE = int.from_bytes(bytes(range(1, 33)), "big")


def digest(*parts: bytes) -> bytes:
    return hashlib.sha512(b"".join(parts)).digest()


def minimal(value: int) -> bytes:
    return value.to_bytes(max(1, (value.bit_length() + 7) // 8), "big")


def padded(value: int) -> bytes:
    return value.to_bytes(WIDTH, "big")


def reference_exchange() -> tuple[bytes, bytes, bytes]:
    x = int.from_bytes(digest(SALT, digest(b"Pair-Setup:", PASSWORD)), "big")
    verifier = pow(5, x, N)
    multiplier = int.from_bytes(digest(minimal(N), padded(5)), "big")
    # A fixed deterministic exponent is selected independently of production
    # randomness; this fixture's resulting B is exactly 384 bytes.
    b_seed = hashlib.sha256(b"KagiStore PairSetup vector b" + (1).to_bytes(4, "big")).digest()
    b_private = int.from_bytes(b_seed, "big")
    server_public = (multiplier * verifier + pow(5, b_private, N)) % N
    client_public = pow(5, A_PRIVATE, N)
    assert len(minimal(server_public)) == WIDTH
    assert len(minimal(client_public)) == WIDTH

    scrambling = int.from_bytes(digest(padded(client_public), padded(server_public)), "big")
    server_secret = pow(
        client_public * pow(verifier, scrambling, N) % N,
        b_private,
        N,
    )
    client_base = (
        server_public - multiplier * pow(5, x, N)
    ) % N
    client_secret = pow(client_base, A_PRIVATE + scrambling * x, N)
    server_key = digest(minimal(server_secret))
    client_key = digest(minimal(client_secret))

    h_n = digest(minimal(N))
    h_g = digest(b"\x05")
    xor_hash = bytes(left ^ right for left, right in zip(h_n, h_g))
    proof = digest(
        xor_hash,
        digest(b"Pair-Setup"),
        SALT,
        minimal(client_public),
        minimal(server_public),
        server_key,
    )
    server_proof = digest(minimal(client_public), proof, server_key)
    assert server_secret == client_secret
    assert server_key == client_key
    return server_key, proof, server_proof


class RemotePairingSRPKnownAnswerTests(unittest.TestCase):
    def test_deterministic_pair_setup_vector(self) -> None:
        key, client_proof, server_proof = reference_exchange()
        self.assertEqual(
            key.hex(),
            "98733e8306c3346a6d1389123040d3f31bdbfef35d965edfd400515595c9f3c5"
            "02d87ad54a3ed71122b934202a29733442a32bef7260c400158b974edeaf7e60",
        )
        self.assertEqual(
            client_proof.hex(),
            "e2216f11753bacaa04023d9c7190d8f7f47818518d442f0e0f332b6fddde2b49"
            "543492597389674cfe1edf4605760c2987c1aa83d44fe00e3ee352d11890a96e",
        )
        self.assertEqual(
            server_proof.hex(),
            "b737da7cd578c58cbb86a3341efe50ebc1ae13844876b5a1a522e9eade8564fe"
            "bbf9735e6f52da3b7dfd96e8caa8879d6922e6a574ab90c3350886e12554073d",
        )

    def test_native_bridge_keeps_pair_setup_transcript_boundaries(self) -> None:
        source = CSRP_SOURCE.read_text(encoding="utf-8")
        required = (
            '"Pair-Setup:"',
            'BN_set_word(generator, 5)',
            'BN_bn2binpad(state->modulus, n_bytes',
            'CRYPTO_memcmp(expected_proof, client_proof, 64)',
            'digest_parts_sha512(padded_A, sizeof(padded_A), padded_B',
            'digest_sha512(minimal_S, minimal_S_length, key)',
        )
        for fragment in required:
            with self.subTest(fragment=fragment):
                self.assertIn(fragment, source)


if __name__ == "__main__":
    unittest.main()
