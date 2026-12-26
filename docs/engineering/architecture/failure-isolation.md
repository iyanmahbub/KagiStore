# Failure isolation

What isolation exists in code, what proves it, and what cannot be isolated because the
resource is shared.

## Implemented

| Failure | Isolation | Evidence |
| --- | --- | --- |
| A device service call fails | Only that device's entry records an attempt time; capabilities and history are untouched; other devices are untouched | `DeviceServiceChannelTests.testAFailedAttemptCannotGrantOrEraseACapability`, `testAnAttemptForOneDeviceLeavesAnotherUntouched` |
| A pairing record is unusable | Record is kept and flagged; the device stays listed; other records and their audits are unaffected | `PairingStoreDeviceTests.testARecordWithADuplicatedKeyIsKeptButFlagged` |
| A credential is deleted | Device stays known and is marked credential-missing; its audit entry is dropped; library, downloads and Apple Account state are not touched | `PairingStoreDeviceTests.testDeletingTheLastCredentialKeepsTheDeviceAndSaysWhy`, `testDeletingARecordForgetsWhatTheAuditSaid` |
| A source refresh fails | Library and download stores are separate from source state; refresh errors are reported on the source, not persisted over library data | `SourceStore`/`LibraryStore` separation; see `implementation/known-limitations.md` for the parts not yet covered by a test |
| Signing fails | The imported IPA is never deleted or rewritten in place; failure carries a diagnostic | Signing pipeline staging; `InstallQueue.Job.failureDiagnostic` |
| A control-channel frame is malformed, replayed or from the wrong side | Rejected with a typed error before any state changes | `RemotePairingFrameTests` (22 tests) |
| A call exceeds its deadline or is cancelled | Losing branch is cancelled, not abandoned; typed `.timedOut`/`.cancelled` | `DeviceServiceChannelTests.testADeviceThatNeverAnswersHitsTheDeadline`, `testCancellingTheTaskEndsTheCall` |

## Deliberately not claimed

- **Two devices on one transport process.** Nothing here can isolate a kernel-level USB or
  network resource; if a future transport multiplexes, isolation must be re-established at
  that layer.
- **Keychain availability.** A locked or corrupted Keychain affects every credential
  consumer at once. The stores report it rather than pretending otherwise.
- **Disk exhaustion during an install.** Staging and library writes share a volume; the
  pipeline reports the failure but cannot protect other writes made at the same moment.

## Rule for new work

A new feature that can fail must state, in the unit that adds it, which state it owns,
what happens to that state on failure, and which other department can be observed to be
unaffected — with a test that observes it.
