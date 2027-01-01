from __future__ import annotations

import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
WORKFLOW = (ROOT / ".github/workflows/unsigned-ipa.yml").read_text(encoding="utf-8")
PREFLIGHT = (ROOT / "scripts/preflight.sh").read_text(encoding="utf-8")


class UnsignedIPAWorkflowTests(unittest.TestCase):
    def test_build_uses_the_revision_selected_by_preflight(self) -> None:
        self.assertIn("build_sha: ${{ steps.revision.outputs.sha }}", WORKFLOW)
        self.assertIn("ref: ${{ needs.preflight.outputs.build_sha }}", WORKFLOW)
        self.assertIn('if: needs.preflight.outputs.stale != \'true\'', WORKFLOW)
        self.assertNotIn("gh workflow run unsigned-ipa.yml", WORKFLOW)
        self.assertNotIn("needs.preflight.outputs.refreshed", WORKFLOW)

    def test_latest_revision_gate_receives_and_uses_the_event_build_sha(self) -> None:
        self.assertIn('BUILD_SHA: ${{ github.sha }}', WORKFLOW)
        self.assertIn('--base "$BUILD_SHA" --latest "$LATEST_SHA"', WORKFLOW)

    def test_unsigned_workflow_does_not_regenerate_website_outputs(self) -> None:
        self.assertNotIn("docs/website/build.py", WORKFLOW)
        self.assertNotIn("scripts/audit_pages.py", WORKFLOW)
        self.assertNotIn("scripts/capability_catalogue.py", WORKFLOW)
        self.assertNotIn("scripts/generate_feed.py", WORKFLOW)

    def test_fast_preflight_is_app_only_and_full_mode_keeps_site_checks(self) -> None:
        full_block = PREFLIGHT.split('if [[ "$MODE" == "full" ]]; then', 1)[1].split("\nfi", 1)[0]
        self.assertIn("docs/website/build.py --check", full_block)
        self.assertIn("scripts/check_website.py", full_block)
        self.assertIn("preflight: app-only fast mode", PREFLIGHT)
        self.assertIn("scripts/check_signer_handoff.py", PREFLIGHT)
        self.assertIn("scripts/check_bringup.py", PREFLIGHT)


if __name__ == "__main__":
    unittest.main()
