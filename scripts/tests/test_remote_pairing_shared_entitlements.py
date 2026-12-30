from pathlib import Path
import plistlib
import unittest


ROOT = Path(__file__).resolve().parents[2]


def read_plist(relative_path: str) -> dict:
    with (ROOT / relative_path).open("rb") as handle:
        return plistlib.load(handle)


class RemotePairingSharedEntitlementsTests(unittest.TestCase):
    def test_host_and_provider_publish_the_same_shared_keychain_group(self):
        host_info = read_plist("KagiStore/Resources/Info.plist")
        provider_info = read_plist("Extensions/PacketTunnel/Info.plist")
        host_entitlements = read_plist("KagiStore/Resources/KagiStore.entitlements")
        provider_entitlements = read_plist(
            "Extensions/PacketTunnel/KagiStorePacketTunnel.entitlements"
        )

        expected_group = "$(AppIdentifierPrefix)$(APP_BUNDLE_ID).shared"
        self.assertEqual(host_info.get("KagiSharedKeychainAccessGroup"), expected_group)
        self.assertEqual(provider_info.get("KagiSharedKeychainAccessGroup"), expected_group)
        self.assertIn(
            expected_group,
            host_entitlements.get("keychain-access-groups", []),
        )
        self.assertIn(
            expected_group,
            provider_entitlements.get("keychain-access-groups", []),
        )

    def test_host_and_provider_share_the_same_app_group(self):
        host_info = read_plist("KagiStore/Resources/Info.plist")
        provider_info = read_plist("Extensions/PacketTunnel/Info.plist")
        host_entitlements = read_plist("KagiStore/Resources/KagiStore.entitlements")
        provider_entitlements = read_plist(
            "Extensions/PacketTunnel/KagiStorePacketTunnel.entitlements"
        )

        expected_group = "$(APP_GROUP_ID)"
        self.assertEqual(host_info.get("KagiApplicationGroupIdentifier"), expected_group)
        self.assertEqual(provider_info.get("KagiApplicationGroupIdentifier"), expected_group)
        self.assertIn(expected_group, host_entitlements.get(
            "com.apple.security.application-groups", []
        ))
        self.assertIn(expected_group, provider_entitlements.get(
            "com.apple.security.application-groups", []
        ))

    def test_packet_tunnel_target_is_embedded_by_the_host_app(self):
        project = (ROOT / "project.yml").read_text(encoding="utf-8")
        self.assertIn("  KagiStorePacketTunnel:", project)
        self.assertIn("      - target: KagiStorePacketTunnel\n        embed: true", project)
        provider_entitlements = read_plist(
            "Extensions/PacketTunnel/KagiStorePacketTunnel.entitlements"
        )
        self.assertIn(
            "packet-tunnel-provider",
            provider_entitlements.get("com.apple.developer.networking.networkextension", []),
        )


if __name__ == "__main__":
    unittest.main()
