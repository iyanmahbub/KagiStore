# Engineering documentation

This directory is the authoritative record of what KagiStore is, what it can do, and how
each claim about it was established. It replaces the previous collection of audits,
inventories and stage reports: those described states that no longer exist, and two of
them contradicted each other about the same features.

The rule for everything here: **a status word means what the validation section says it
means.** Code that exists but was never compiled is not "working"; tests that were never
executed are not "passing"; a scripted transport is not a device.

## Where to look

| Question | Document |
| --- | --- |
| How is the app put together? | `architecture/system-architecture.md` |
| Which part owns which feature? | `architecture/department-boundaries.md` |
| What may import what? | `architecture/dependency-rules.md` |
| What happens when one part fails? | `architecture/failure-isolation.md` |
| Which repositories were studied, at which commit? | `sources/source-register.md` |
| Who forked whom? | `sources/source-lineage.md` |
| What may be reused, and what was? | `sources/source-license-matrix.md` |
| Which features came from where? | `sources/source-feature-comparison.md` |
| What exactly was copied or observed? | `sources/source-provenance.md` |
| How does signing decide it may sign? | `implementation/signing-and-provisioning.md` |
| How does the first install work without a computer? | `implementation/first-installation.md` |
| How does a release reach the website? | `implementation/release-automation.md` |
| What is implemented right now? | `implementation/implementation-status.md` |
| What platforms and devices? | `implementation/compatibility-matrix.md` |
| What does not work, and why? | `implementation/known-limitations.md` |
| What protects the user's data and keys? | `security/security-boundaries.md` |
| What do we actually know about the protocols? | `security/protocol-evidence.md` |
| How is anything tested? | `validation/test-strategy.md` |
| What has actually been run? | `validation/validation-status.md` |

## Not documentation

Licences, notices and dependency licence texts live outside this directory and are not
covered by its rewrite: `LICENSE`, `NOTICE`, `KagiStoreKit/Dependencies/`. Device
evidence, when it exists, is kept in `device-evidence/` and is the only place a
device-verified claim may draw from.
