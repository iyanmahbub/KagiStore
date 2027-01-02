#!/usr/bin/env python3
"""Tests for local Anisette Ed25519 key provisioning."""
from __future__ import annotations

import base64
import importlib.util
import tempfile
import unittest
from pathlib import Path

from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey

SCRIPT = Path(__file__).resolve().parents[1] / "provision_anisette_signing_key.py"
SPEC = importlib.util.spec_from_file_location("provision_anisette_signing_key", SCRIPT)
provisioner = importlib.util.module_from_spec(SPEC)
assert SPEC.loader is not None
SPEC.loader.exec_module(provisioner)


class ProvisionAnisetteSigningKeyTests(unittest.TestCase):
    def test_generates_matching_private_and_public_key_files(self):
        with tempfile.TemporaryDirectory() as temporary:
            private_path, public_path, public_b64, fingerprint = provisioner.generate_keypair(
                Path(temporary) / "keys"
            )
            private_seed = base64.b64decode(private_path.read_text().strip(), validate=True)
            public_key = base64.b64decode(public_path.read_text().strip(), validate=True)
            self.assertEqual(len(private_seed), 32)
            self.assertEqual(len(public_key), 32)
            self.assertEqual(public_b64, public_path.read_text().strip())
            Ed25519PublicKey.from_public_bytes(public_key)
            self.assertEqual(len(fingerprint), 64)
            if hasattr(private_path.stat(), "st_mode"):
                self.assertEqual(private_path.stat().st_mode & 0o777, 0o600)

    def test_refuses_to_overwrite_an_existing_keypair(self):
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary) / "keys"
            provisioner.generate_keypair(directory)
            with self.assertRaises(FileExistsError):
                provisioner.generate_keypair(directory)


if __name__ == "__main__":
    unittest.main()
