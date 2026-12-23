from __future__ import annotations

import importlib.util
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "check_license_headers.py"
spec = importlib.util.spec_from_file_location("check_license_headers", SCRIPT)
check_license_headers = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check_license_headers)


class ProtectedHeaderTests(unittest.TestCase):
    def test_spdx_header_is_preserved_as_a_block(self) -> None:
        content = "// SPDX-License-Identifier: MIT\n// Copyright (c) 2024 Example\n//\nimport Foundation\n"
        header = check_license_headers.protected_header(content)
        self.assertEqual(header, "// SPDX-License-Identifier: MIT\n// Copyright (c) 2024 Example\n//\n")

    def test_first_party_xcode_header_is_not_treated_as_protected(self) -> None:
        content = "//\n//  Example.swift\n//  App\n//\n//  Copyright © 2026 KagiStore. All rights reserved.\n//\nimport Foundation\n"
        self.assertIsNone(check_license_headers.protected_header(content))


if __name__ == "__main__":
    unittest.main()
