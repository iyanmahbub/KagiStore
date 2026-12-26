# iLoaderX — technical audit

- Repository: `https://github.com/iamgasgass/iLoaderX`
- Commit: `51e0aa8337bc26f3119b8a021b49a824a249a6f4` (tarball SHA-256 re-verified)
- Licence: the file is **"SideInstaller License", © 2026 FrizzleM** — the *same text*
  as SideInstaller's, including the original author's copyright line [OBS: `head -6
  LICENSE.md` on both trees]. iLoaderX did not re-license the code it derives from.
- Size: 122 Swift files (SideInstaller: 110), 4 Python, 226 Rust [OBS]

**This is a derivative.** That is the first and most important finding, and it
changes how the other findings should be read: iLoaderX is SideInstaller with
modifications, carrying the original licence and therefore the original
restrictions. Nothing from it may be reused, and its *additions* inherit the
restrictions of the base.

## 1. What is inherited

The file inventory overlaps almost completely, with the same roles and a consistent
growth in size [OBS, line counts side by side]:

| File | SideInstaller | iLoaderX |
|---|---|---|
| `ios-app/Engine.swift` | 6358 | 6644 |
| `ios-app/DeviceConnection.swift` | 2949 | 3072 |
| `ios-app/SideBySideView.swift` | 3318 | 3324 |
| `ios-app/SideStoreDownloader.swift` | 2814 | 2820 |
| `ios-app/LocationView.swift` | 2659 | 2752 |
| `ios-app/ContentView.swift` | 1985 | 1867 |
| language string files (10+) | ~1900 each | ~2200 each |

The same `rust-core/` module set is present in both trees (226 Rust files each), and
the same `ios-live-activity/`, `scripts/` and `SideInstallerDNS.mobileconfig`
pattern [OBS]. A reader who treats iLoaderX's capabilities as independently
implemented would be double-counting SideInstaller.

## 2. What differs (file level, which is as far as this audit can go)

Files present in **iLoaderX but not SideInstaller** [OBS, `comm`]:

`AppIDsView.swift`, `AppIconPicker.swift`, `Appearance.swift`, `ConnectionNote.swift`,
`DeviceTargets.swift`, `DevicesView.swift`, `DirectLink.swift`, `IconStyle.swift`,
`InstalledAppsLedger.swift`, `JITShortcuts.swift`, `ProfileRows.swift`,
`ProfilesView.swift`, `QuickRefresh.swift`, `UnicastMDNS.swift`.

Files present in **SideInstaller but not iLoaderX** [OBS]:

`DirectLockdownTransport.swift`, `ProfileRefresh.swift`.

Feature markers, counted as files containing the word [OBS]:

| Marker | SideInstaller | iLoaderX |
|---|---|---|
| `RemotePairing` | 10 | 16 |
| `lockdown` | 25 | 24 |
| `installation_proxy` | 6 | 7 |
| `misagent` | 4 | 6 |
| `AFC` | 6 | 6 |
| `RSD` | 7 | 10 |
| `LiveContainer` | 38 | 39 |
| `JIT` | 26 | 30 |
| `anisette` | 23 | 23 |
| `WireGuard` | 20 | 20 |

Read carefully, that is a modest, uneven set of additions: more files touch
RemotePairing, RSD, misagent and JIT; the lockdown marker loses one file while the
transport file it was named after disappears. `DirectLink.swift` appears where
`DirectLockdownTransport.swift` was, and `UnicastMDNS.swift` is new, so the
pairing/connection layer was rearranged with an mDNS change and a rename.

**What this audit cannot say:** whether iLoaderX's connection layer is more capable
than SideInstaller's, or merely re-shuffled. Deciding that would mean tracing two
multi-thousand-line classes and running both against a device. [UNK — would need a
behavioural comparison on hardware, which is exactly what neither project's tests
can substitute for.]

## 3. Tests

`ios-tests/` carries the SideInstaller set plus `AppIDsTests`, `DeviceTargetsTests`,
`DirectLinkTests`, `InstallConfirmTests` [OBS]. Four additional test files against
fourteen additional source files is a plausible ratio for UI-level additions; it is
not evidence that the connection layer was exercised. Not run. [UNK: pass status]

## 4. The parts that are genuinely different concerns

Setting aside the derived code, the additions point at problems SideInstaller did
not solve:

- **Multiple devices** (`DeviceTargets`, `DevicesView`, `InstalledAppsLedger`) — the
  app tracks more than one device target, and keeps a ledger of what it installed
  where. This is the same gap KagiStore has: a single-device assumption.
- **Identity surfaces** (`AppIDsView`, `ProfilesView`, `ProfileRows`) — the user is
  shown application identifiers and profiles as first-class objects.
- **Unicast mDNS** (`UnicastMDNS`) — discovery without multicast, which is what a
  device on a network that drops multicast needs.

Those three ideas are worth having. None of them requires this repository's code:
they are ordinary data-modelling and networking decisions, and KagiStore can reach
them from its own architecture.

## 5. KagiStore comparison

| Capability | iLoaderX | KagiStore today |
|---|---|---|
| Multi-device records | yes (`DeviceTargets`) | **no** — single-device assumption, recorded as debt |
| App ID / profile as first-class objects | yes | partial (`Certificates`, `Provisioning` modules) |
| Unicast mDNS discovery | yes | **no** (no discovery transport) |
| Authenticated transport, RSD, install services | inherited | **no** |
| Evidence that any of it works on a device | none in this audit | none claimed |

## 6. Independent implementation requirements

1. **Multi-device data model**: a record per device with identity kind, format,
   trust state, transport type, last successful connection and capability set —
   derived from KagiStore's own `PairingRecord` types rather than from these files.
2. **Install ledger**: which package went to which device, from which source, under
   which signing identity. Useful even with no transport, because a user with two
   phones and one working channel needs to know what is where.
3. **Discovery**: if a discovery layer is ever built, unicast is the degenerate case
   of multicast rather than a separate subsystem — a design note, not a port.

## 7. Evidence limits

- No build, no execution, no test run.
- The comparison above is a file-and-marker inventory. It is enough to establish
  derivation and to stop double-counting, not enough to establish relative quality.
- Legal note: because the licence is FrizzleM's and the code is derived, the
  restrictions apply to the whole tree. KagiStore takes nothing from it — not even
  the file names, which is why §6 describes capabilities rather than implementations.
