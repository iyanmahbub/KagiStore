# Third-party notices

The standard signing engine under `KagiStoreCore/Sources/Standard/Native/` is adapted
from MIT-licensed Zsign source, branch `package`, commit
`2f6dc7aec937bb993c1c07384c25d391dc344c80`. The original MIT license and copyright notice
are preserved in [`StandardSigner-MIT.txt`](StandardSigner-MIT.txt).

The local OpenSSL SwiftPM binary package is under `KagiStoreCore/Dependencies/OpenSSL/`.
It retains the iOS, iOS Simulator, and macOS XCFramework slices from OpenSSL package
`3.3.3001`, commit `623c84da314e85363236507ca38a4bde65df21c3`; its Apache License 2.0 is
included alongside the package.

The ElleKit Debian artifact used by tweak injection is vendored under
`KagiStoreCore/Dependencies/ElleKit/`. Its pinned source commit is
`52e9eae411e1a391fa6507776086488ee0fa864c`, and `scripts/setup-deps.sh` verifies its
SHA-256 before unpacking it.

KagiStore copyright headers identify local maintenance and modifications; they do not
replace upstream licenses or claim authorship of original third-party implementations.

## Reference projects

The following projects were consulted as feature and protocol references. No source files or
enterprise certificates are included from these repositories. Their respective licenses apply
to any separately identified adapted material; the listing itself does not assert that KagiStore
contains copied source code.

- Odysseus — GPL-3.0 — https://github.com/mirazbakis/Odysseus
- Quill — GPL-3.0 — https://github.com/NuzProjects/Quill
- KorSign — GPL-3.0 — https://github.com/korboybeats/KorSign
- BariStore — MIT — https://github.com/barismd/BariStore
