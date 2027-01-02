# Unit 5 — Direct Installation Implementation & Source Evidence

**Roadmap unit:** 5 of 12 — Direct Installation  
**Branch:** `arena/a12cfe26-kagistore`  
**Implementation basis:** Unit 4 authenticated RemotePairing / Packet Tunnel / RSD session  
**Code policy:** clean-room implementation; no third-party source code, UI, or protected implementation was copied or ported.  
**Validation policy:** Xcode build, XCTest, CI, Python suites, and physical-device tests are intentionally deferred until all 12 roadmap units are implemented.

## 1. Completion summary

Unit 5 connects a signed IPA to an authenticated device installation operation. It must not confuse package delivery, an InstallationProxy completion response, or an OTA handoff with independent proof that the requested app is installed.

| Requirement | Implementation | Status |
|---|---|---|
| Local and HTTPS package input | `InstallRequest.Source`, `InstallPipeline` | [x] |
| Reject credential-bearing/non-HTTPS remote URLs | `InstallPipeline.run` | [x] |
| Download, checksum, archive inspection and hostile-path preflight | `InstallPipeline`, `ArtifactDigest`, `PreflightCheck` | [x] |
| Bundle ID/version assertion before signing | `InstallPipeline` | [x] |
| Signing material admission before transfer/signing | `InstallPipeline`, `DownloadAdmission` | [x] |
| Delivery preflight before signing | `InstallPipeline.DeliveryPreflight` | [x] |
| Authenticated device/UDID binding | `EnvironmentDelivery`, `RemotePairingPacketTunnelController` | [x] |
| Refuse classic Lockdown records on the computer-free RemotePairing route | `PacketTunnelDeviceLink.connect` | [x] |
| Signed IPA staging into the App Group transfer area | `RemotePairingPacketTunnelController.installPackage` | [x] |
| Regular-file, symlink, size, SHA-256 and staged-byte checks | `RemotePairingPacketTunnelController.installPackage` | [x] |
| AFC transfer to device staging | `RemoteServiceDiscoveryAFCUploadClient` | [x] |
| InstallationProxy install command and progress | `RemoteServiceDiscoveryInstallationProxyClient` | [x] |
| Durable operation journal and interrupted-state recovery | `RemotePairingInstallRecoveryJournal`, `ProviderInstallOperation` | [x] |
| Cancellation without unsafe deletion of a possibly active remote IPA | `ProviderInstallOperation`, controller cancellation path | [x] |
| Do not retry an operation with unknown device-side outcome | Provider operation journal and recovery gate | [x] |
| Post-install independent app listing | `RemoteServiceDiscoveryDeviceSession.installedApps` | [x] |
| Verify exact device, complete listing, bundle ID and version before success receipt | `DeviceInstallVerification`, `EnvironmentDelivery` | [x] |
| Export handoff with atomic publication and digest verification | `EnvironmentDelivery.exportAtomically` | [x] |
| OTA manifest handoff with local HTTPS trust check | `LocalInstallDelivery`, `InstallServer`, `OTAManifest` | [x] |
| OTA failure fallback to verified Files export | `EnvironmentDelivery.deliver` | [x] |
| App listing, uninstall and profile operations over RSD | `RemoteServiceDiscoveryDeviceSession`, InstallationProxy, Misagent | [x] |
| Source-level regression cases for post-install evidence | `DeviceInstallVerificationTests` | [x] authored; not run |
| Xcode/XCTest/CI/physical-device validation | Deferred by roadmap instruction | [ ] |

## 2. New implementation in this Unit 5 pass

### Independent post-install verification

Before this change, the tunnel delivery adapter trusted the provider's successful install-operation state and immediately returned a `deviceInstalled` receipt. The signed artifact digest was checked, but the app's presence was not independently confirmed through a fresh device listing.

The delivery path now:

1. Inspects the signed IPA and obtains its actual bundle identifier and version.
2. Rejects a bundle identifier that disagrees with any source/manifest assertion.
3. Sends the signed IPA through the already authenticated, UDID-bound Packet Tunnel provider.
4. Requests the installed-app listing from that same authenticated device after InstallationProxy completes.
5. Requires a complete listing for the expected UDID.
6. Requires the exact bundle identifier and expected version to appear.
7. Rechecks the signed IPA digest.
8. Only then returns the `deviceInstalled` receipt to `InstallPipeline`.

A timeout, incomplete listing, different device, missing bundle ID, unreadable version, or version mismatch does **not** become an installation-success receipt. The error tells the user to check the device before retrying, because the app may have been installed even though independent verification failed.

New source:
- `KagiStoreKit/Sources/Installation/InstallationService/DeviceInstallVerification.swift`

New regression tests:
- `KagiStoreKit/Tests/Installation/DeviceInstallVerificationTests.swift`

Updated integration:
- `KagiStore/App/Environment/InstallDelivery.swift`

## 3. Direct-install transaction

```text
User selects app / imports IPA
        |
        v
HTTPS or local package materialization
        |
        v
SHA-256 + archive/path/Info.plist inspection
        |
        v
Signing identity + provisioning-profile admission
        |
        v
Native signing + signature verification
        |
        v
Authenticated Packet Tunnel / exact device UDID check
        |
        v
App Group staging + immutable digest check
        |
        v
RSD route authorization
        |
        v
AFC upload to device staging
        |
        v
InstallationProxy Install + progress
        |
        v
Durable operation terminal state
        |
        v
InstallationProxy Browse on the same authenticated device
        |
        v
Complete listing + exact bundle ID + exact version
        |
        v
Recheck signed IPA digest
        |
        v
Device-installed receipt + queue/Library reconciliation
```

### Failure and recovery rules

- A preflight refusal occurs before signing material lookup or transfer.
- A device mismatch prevents the install request from being sent.
- A malformed or unsafe IPA is refused before signing.
- A cancelled or interrupted transfer retains remote staging information when the device may still be consuming the package.
- A lost response after the Install command is sent is an **unknown outcome**, not an automatic failure and never a success.
- A journal entry in an interrupted state blocks another install until the device/user resolves it.
- Cleanup only removes a known KagiStore-generated staging path after a terminal or explicitly resolved state.
- An unavailable or incomplete post-install listing does not become an empty listing or a successful installation receipt.
- OTA handoff and Files export are explicitly labelled as handoff/export, not direct device installation.

## 4. Fifteen-source review and Unit 5 relevance

The source repositories are evidence for architecture, workflow behaviour, interoperability requirements, and failure cases. They are not code dependencies. All implementation remains native to KagiStore and follows the repository's clean-room rule.

| Source | Relevant Unit 5 evidence / design input | KagiStore treatment |
|---|---|---|
| [reference repository D](https://github.com/barismd/reference repository D) | On-device pairing and authenticated service-session setup | Used as protocol/lifecycle reference for the Unit 4 prerequisite; no install code copied |
| [reference repository B](https://github.com/FrizzleM/reference repository B) | Pairing manager, device lifecycle and install workflow separation | Independent state and recovery boundaries |
| [reference repository C](https://github.com/mirazbakis/reference repository C) | Bonjour resolution, retry/concurrency and prerequisite diagnostics | Authenticated discovery, explicit transport preflight and bounded retry policy |
| [iLoader](https://github.com/nab138/iloader) | Desktop usbmuxd/Lockdown, AFC and InstallationProxy operation sequence | Protocol/service sequencing only; desktop transport is not represented as native iOS transport |
| [reference repository E](https://github.com/iamgasgass/reference repository E) | Pairing identity/authTag and device identity binding | Clean-room authTag validation; never treat display name or opaque TXT identifier as trust |
| [RyukSign](https://github.com/faroukbmiled/RyukSign) | Signing-to-install workflow boundaries | Signing remains upstream in KagiStore's own pipeline |
| [Ksign](https://github.com/Nyasami/Ksign) | On-device signing/install handoff and device-management expectations | Independent native handoff and status model |
| [Feather](https://github.com/claration/feather) | IPA import, signing and install workflow organization | Native package pipeline and explicit delivery receipts |
| [KorSign](https://github.com/korboybeats/KorSign) | Signing and install workflow expectations | No implementation/UI port |
| [Odysseus](https://github.com/mirazbakis/Odysseus) | Requested source URL was not available during the recorded source audit | No code-derived feature is claimed from this repository; re-check URL/access before attributing further findings |
| [SignOs](https://github.com/ihateios/SignOs) | Device pairing/tunnel and install settings boundaries | Used only as a high-level workflow reference |
| [Quill](https://github.com/NuzProjects/Quill) | On-device pairing lifecycle and app handoff constraints | Lifecycle requirements; no background execution guarantee assumed |
| [NexStore](https://github.com/NexSideloading/NexStore) | Source publication to app-detail to install handoff | Preserve source provenance and exact selected release into install request |
| [DefianceSign](https://github.com/Ventspew/DefianceSign) | Signing/install workflow and user-facing operation status | Native status/error model |
| [SayoSign](https://github.com/Asuka4scape-team/SayoSign) | Signing backend separation from device delivery | Signing backend remains independent of transport and installation receipt |

### License and provenance handling

- MIT-licensed sources were reviewed as architectural evidence; no code or UI was ported.
- Apache-2.0 and AGPL-3.0 sources were not copied or adapted into KagiStore.
- Custom non-commercial and no-license sources were treated as behavioural/protocol evidence only.
- The source set includes projects whose desktop-only components cannot be used as an iOS transport. Their usbmuxd/Lockdown requirements are not falsely advertised as computer-free.
- The previously excluded repositories SofuTest, IyanZign, VexSign and KlyxSign were not used.

## 5. Initial setup and supported route boundaries

The user's starting conditions are **Computer: none** and **Apple Developer Program: Free**.

Unit 5 direct installation is an in-app operation after KagiStore itself has already been installed and the device has an authenticated RemotePairing session. It does not magically bootstrap the first copy of KagiStore onto a blank device.

- Direct installation requires a usable signing identity and a provisioning profile that covers the target app/device.
- A free Apple Account does not remove Apple's profile/device/app limits or expiry restrictions.
- Unit 5 does not fabricate certificates, bypass Apple authorization, or promise that every IPA can be installed with a free account.
- The computer-free direct route requires the device's RemotePairing/RSD service support and the app's Packet Tunnel entitlement/configuration to be valid.
- OTA and Files export remain separate handoff routes; neither is reported as a direct installation confirmation.
- Classic desktop Lockdown remains a distinct computer-assisted transport and is not silently substituted for the RemotePairing route.

## 6. Existing implementation files reviewed

- `KagiStoreKit/Sources/Installation/InstallationService/InstallPipeline.swift`
- `KagiStoreKit/Sources/Installation/InstallationService/UnifiedInstallEngine.swift`
- `KagiStoreKit/Sources/Installation/InstallationService/LiveInstallProviderSet.swift`
- `KagiStoreKit/Sources/Installation/InstallationService/InstallTypes.swift`
- `KagiStoreKit/Sources/Installation/InstallationService/InstallRecovery.swift`
- `KagiStoreKit/Sources/Devices/Communication/RemotePairingDeviceSessionBootstrap.swift`
- `KagiStoreKit/Sources/Devices/Communication/RemotePairingInstallRecoveryJournal.swift`
- `KagiStoreKit/Sources/Devices/Communication/RemoteServiceDiscoveryDeviceSession.swift`
- `KagiStoreKit/Sources/Devices/Installation/RemoteServiceDiscoveryInstallationProxyClient.swift`
- `KagiStoreKit/Sources/Devices/Installation/RemoteServiceDiscoveryMisagentClient.swift`
- `KagiStore/Features/Devices/PacketTunnelDeviceLink.swift`
- `KagiStore/Features/Devices/RemotePairingPacketTunnelController.swift`
- `Extensions/PacketTunnel/ProviderInstallOperation.swift`
- `KagiStore/App/Environment/InstallDelivery.swift`

## 7. Cross-check status

### Source-level implementation

- [x] Pipeline and signing admission inspected.
- [x] Authenticated device binding inspected.
- [x] AFC + InstallationProxy transaction inspected.
- [x] Durable recovery journal and cancellation semantics inspected.
- [x] Device listing completeness and device-identity semantics inspected.
- [x] Independent post-install bundle/version verification implemented.
- [x] Success receipt now requires independent device-side evidence.
- [x] Regression tests authored for positive and negative verification cases.
- [x] OTA/export paths remain distinct from direct install.
- [x] Fifteen-source applicability/provenance matrix recorded.
- [x] PR branch remains unmerged.

### Not run / external gates

- [ ] Xcode build — deferred.
- [ ] XCTest — deferred; newly added tests are authored, not passing evidence.
- [ ] Python suite/preflight — deferred.
- [ ] GitHub Actions / CI — deferred.
- [ ] Real iPhone installation and RSD interoperability — not performed.
- [ ] Apple entitlement/profile provisioning verification — not performed.
- [ ] First-install bootstrap on a blank device — separate prerequisite, not claimed complete by Unit 5.

**Status:** Unit 5 source implementation is prepared on the branch, but the runtime/platform gates above remain open. Do not label the feature device-verified until those gates are completed.
