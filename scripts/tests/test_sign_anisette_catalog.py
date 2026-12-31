import base64, importlib.util, unittest
from datetime import datetime, timezone
from pathlib import Path
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey, Ed25519PrivateKey

SCRIPT = Path(__file__).resolve().parents[1] / "sign_anisette_catalog.py"
SPEC = importlib.util.spec_from_file_location("sign_anisette_catalog", SCRIPT)
signer = importlib.util.module_from_spec(SPEC)
assert SPEC.loader is not None
SPEC.loader.exec_module(signer)

class SignAnisetteCatalogTests(unittest.TestCase):
    def setUp(self):
        self.now = datetime(2026, 12, 30, 12, 0, tzinfo=timezone.utc)
        self.payload = {"schema_version": 1, "key_id": signer.KEY_ID, "servers": []}

    def test_canonical_payload_is_sorted_and_compact(self):
        self.assertEqual(signer.canonical_payload_bytes({"z": 1, "a": "https://example.test"}),
                         b'{"a":"https://example.test","z":1}')

    def test_signed_envelope_verifies_and_has_bounded_lifetime(self):
        private = Ed25519PrivateKey.generate()
        envelope = signer.create_signed_catalog(self.payload, private, self.now)
        body = envelope["payload"]
        signature = base64.b64decode(envelope["signature_base64"], validate=True)
        Ed25519PublicKey.from_public_bytes(private.public_key().public_bytes_raw()).verify(
            signature, signer.canonical_payload_bytes(body))
        self.assertEqual(body["generated_at_utc"], "2026-12-30T12:00:00Z")
        self.assertEqual(body["expires_at_utc"], "2027-01-01T00:00:00Z")

    def test_rejects_missing_owner_pinned_public_key(self):
        other = Ed25519PrivateKey.generate()
        encoded = base64.b64encode(other.private_bytes_raw()).decode("ascii")
        previous = signer.PINNED_PUBLIC_KEY_BASE64
        try:
            signer.PINNED_PUBLIC_KEY_BASE64 = ""
            with self.assertRaisesRegex(ValueError, "No production public key"):
                signer.load_pinned_private_key(encoded)
        finally:
            signer.PINNED_PUBLIC_KEY_BASE64 = previous

    def test_rejects_private_key_that_does_not_match_owner_pinned_public_key(self):
        pinned = Ed25519PrivateKey.generate()
        other = Ed25519PrivateKey.generate()
        encoded = base64.b64encode(other.private_bytes_raw()).decode("ascii")
        previous = signer.PINNED_PUBLIC_KEY_BASE64
        try:
            signer.PINNED_PUBLIC_KEY_BASE64 = base64.b64encode(
                pinned.public_key().public_bytes_raw()
            ).decode("ascii")
            with self.assertRaisesRegex(ValueError, "does not match"):
                signer.load_pinned_private_key(encoded)
        finally:
            signer.PINNED_PUBLIC_KEY_BASE64 = previous

    def test_rejects_insecure_or_incomplete_server_entries(self):
        invalid = {
            "id": "bad",
            "url": "http://anisette.example.test",
            "protocol_version": "v3",
            "adi_implementation": "mac-adi",
            "capabilities": ["client_info_v3", "provision_v3", "headers_v3"],
        }
        with self.assertRaisesRegex(ValueError, "HTTPS"):
            signer.validate_payload({**self.payload, "servers": [invalid]})
        incomplete = {**invalid, "url": "https://anisette.example.test",
                      "capabilities": ["client_info_v3"]}
        with self.assertRaisesRegex(ValueError, "complete supported"):
            signer.validate_payload({**self.payload, "servers": [incomplete]})

    def test_rejects_wrong_key_id_and_oversized_catalog(self):
        with self.assertRaisesRegex(ValueError, "key_id"):
            signer.validate_payload({**self.payload, "key_id": "attacker-key"})
        with self.assertRaisesRegex(ValueError, "at most"):
            signer.validate_payload({**self.payload, "servers": [{}] * 33})

if __name__ == "__main__":
    unittest.main()
