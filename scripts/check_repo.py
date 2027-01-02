#!/usr/bin/env python3
"""Repository hygiene checks for KagiStore.

Verifies the rules that keep the tree unified and self-contained:

1. The static site lives at the repository root; a former content directory is prohibited.
2. No retired external identifiers appear in scanned source content.
3. No leftover legacy bundle identifiers or URL schemes from the previous
   implementation.
4. Required layout pieces exist (package, app target, website, workflows).
5. No ``Infrastructure`` naming anywhere — the subsystem is called
   ``SystemServices``.
6. Swift imports stay within approved platform, package, and test modules.
7. No secret (password, token, key, passphrase) ever reaches a log or
   print call.
8. Subsystem boundaries: KagiStoreKit top-level folders come from the
   approved subsystem list, app folders from the approved layout, signing
   signers never reference installation machinery, and installation never
   touches signing primitives directly.
9. Core sources cannot import UI frameworks or app modules; the app cannot
   bypass KagiStoreKit to import low-level C targets.
10. Production app services have one construction boundary in AppEnvironment.

Exit code 0 means the repository passes; any violation prints a report and
exits 1. Run it directly or through ``make hygiene``.
"""

from __future__ import annotations

import hashlib
import os
import re
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
FORMER_CONTENT_PATH = Path("do" + "cs") / "content"
LOCAL_HOOK_DIR = ".git" + "hooks"
INSTRUCTION_FILE_NAME = "A" + "GENTS.md"

#: Digests of retired external identifiers, stored without the names themselves.
FORBIDDEN_TOKEN_HASHES = {
    (9, "fa5f808b57447ccbf4e0e0d367b57cbf7e22b54f3517dd586e7cac4b6f1d0a6e"),
    (7, "6f92af7c9b9ebf017c716a3957b2e36a20d54a8dda8455fddb963373b324b48d"),
    (13, "5c32c654add371cc8d905b22ef60df5eefaa59d1d14f5e759568313a04caf9b2"),
    (8, "10bd54a878cf310fe2c2c8b60ba4eef31180b3be71b84482e2b68ae38ca2a28a"),
    (7, "127a5f76a148e384c6c4d79c8faf2152b64d882c51f94e68a5f28765f2b54ccc"),
    (10, "2fc791c9f3f3f3c9a48d5d670564f5321581403060c558226433fd3fb21c8ed9"),
    (8, "228d1d583c32471b89bd2274401b15d5d3fb75067fa6c6550cd4edf21a63de13"),
    (7, "8e745ee5ab254391973b46bf8455967971b2cce377487a512e7b192f28554993"),
    (10, "9ec833c0d52c89169c0966cedc6a023f964abf5b818b01307dada35559cd1cbe"),
    (14, "33c703c7b55decd23061d6401b1a509bf511d6a0f387fcf267d21708068efec4"),
}


#: File extensions that are scanned for token violations.
SCAN_SUFFIXES = {
    ".md", ".py", ".sh", ".swift", ".yml", ".yaml", ".json", ".html",
    ".css", ".js", ".plist", ".entitlements", ".xcconfig", ".rb", ".txt",
    ".pem", ".key",
}

#: Directories that are skipped entirely (generated or third-party).
SKIP_DIRS = {
    ".git", "node_modules", "build", "DerivedData", "dist", ".build",
    "__pycache__", ".venv", "vendor",
    # Local scratch data is never part of the product tree.
    ".research",
}

#: The legacy name for what is now the SystemServices subsystem.
INFRASTRUCTURE_PATTERN = re.compile(r"\bInfrastructure\b")

#: Modules a Swift source may import: platform frameworks, this package,
#: and the test runner. Anything else is a third-party dependency.
IMPORT_ALLOWLIST = {
    "AVFoundation", "AVFAudio", "AVKit", "AppIntents", "AppKit", "BackgroundTasks", "CFNetwork",
    "Darwin", "Dispatch",
    "Combine", "CommonCrypto", "Compression", "CCompression", "CPKCS12Fallback", "CSRP", "Contacts", "CoreBluetooth", "CoreData", "CoreFoundation",
    "CoreGraphics", "CoreImage", "CoreLocation", "CoreMedia", "CoreMotion", "CoreNFC", "CoreSpotlight",
    "CoreText", "CoreVideo", "CryptoKit", "EventKit", "ExternalAccessory", "FileProvider",
    "Foundation", "FoundationNetworking", "GameController", "Glibc", "ImageIO",
    "Intents", "IntentsUI", "JavaScriptCore", "KagiStore", "KagiStoreKit",
    "LinkPresentation",
    "LocalAuthentication", "MapKit", "MessageUI", "Metal", "MultipeerConnectivity",
    "NaturalLanguage", "Network", "NetworkExtension", "Observation", "OSLog", "PackageDescription",
    "PencilKit", "PhotosUI", "QuickLook", "QuartzCore", "ReplayKit", "SceneKit", "Security",
    "SafariServices", "Social", "SpriteKit", "StoreKit", "SwiftUI",
    "SystemConfiguration", "UIKit", "UniformTypeIdentifiers", "UserNotifications", "WatchKit",
    "Vision", "WebKit", "WidgetKit", "XCTest",
}
IMPORT_PATTERN = re.compile(
    r"^\s*(?:@testable\s+)?import\s+([A-Za-z_][A-Za-z0-9_]*)")
CORE_UI_IMPORTS = {"SwiftUI", "UIKit", "AppKit", "WatchKit"}
APP_FORBIDDEN_MODULES = {"CCompression", "CPKCS12Fallback", "CSRP"}
COMPOSITION_TYPES = {
    "DownloadManager", "InstallQueue", "InstallServer", "IPAInspector",
    "SourceClient", "FileConfigurationStore", "KeychainVault",
}
COMPOSITION_CONSTRUCTION = re.compile(
    r"\b(?:%s)\s*\(" % "|".join(sorted(COMPOSITION_TYPES)))

#: A logging/print call on the same line as a secret-shaped word.
SECRET_LOG_CALL = re.compile(
    r"\blog\.(?:info|notice|error|debug|warning)\s*\(|\bprint\s*\(")
SECRET_WORD = re.compile(
    r"password|passphrase|private\s*key|privateKey|api[\-_]?key|"
    r"\btoken\b|\bsecret\b", re.IGNORECASE)
EMBEDDED_SECRET_PATTERNS = (
    re.compile(r"-----BEGIN (?:RSA |EC |OPENSSH |DSA )?PRIVATE KEY-----"),
    re.compile(r"\bAKIA[0-9A-Z]{16}\b"),
    re.compile(r"\b(?:gh[pousr]_[A-Za-z0-9_]{20,}|github_pat_[A-Za-z0-9_]{20,})\b"),
    re.compile(
        r"(?i)\b(?:password|passwd|secret|api[_-]?key|access[_-]?token)"
        r"\s*[:=]\s*['\"][^'\"\r\n]{12,}['\"]"
    ),
)
DISALLOWED_COMMIT_MARKERS = re.compile(
    r"(?im)^(?:co-authored-by|signed-off-by|reviewed-by|tested-by|acked-by|"
    r"co-committed-by|generated-by):\s*.+$"
)

#: Approved KagiStoreKit top-level subsystems (target architecture).
ALLOWED_KIT_DIRS = {
    "Accounts", "Certificates", "Provisioning", "Signing", "IPA", "OnDevice",
    "Installation", "Devices", "Sources", "Apps", "Downloads", "Updates",
    "Tweaks", "Containers", "JIT", "Files", "Automation", "Backup", "Jobs",
    "SystemServices", "Shared", "CCompression", "CPKCS12Fallback", "CSRP",
}

#: Approved app-target top-level folders and Features modules. ``Discover``
#: remains until the Store tab lands; every other name is target or
#: current layout.
ALLOWED_APP_DIRS = {"App", "Features", "DesignSystem", "Resources",
                    "PreviewContent"}

#: Approved `Signing/` subfolders — the engine layout, with injection
#: and hooking kept outside the engines themselves.
SIGNING_ALLOWED = {
    "Contracts", "Orchestration", "Engines", "Injection", "Hooking",
    "Preparation", "AppModification", "Presets", "Verification",
    "Diagnostics",
}
#: Approved `Signing/Engines/` implementations.
#: `Auto` is a router over the three engines: it holds no signing code of its own.
ENGINES_ALLOWED = {"Auto", "Core", "Standard", "Native"}
ALLOWED_FEATURE_DIRS = {
    "Store", "Search", "Library", "Downloads", "Updates", "Import",
    "Signing", "Installation", "OnDevice", "Certificates", "Accounts",
    "Devices", "Containers", "JIT", "Tweaks", "Files", "Tools", "Backup",
    "Activity", "Automation", "Settings", "Games", "ProfileHub",
    "AppManagement",
}

#: Signing signers may not reference installation machinery.
ENGINES_BANNED = re.compile(
    r"\bInstall(?:Pipeline|Queue|Request|Server|Types)\b|InstallFailureExplainer")
#: Installation may not contain signing primitives (wiring through the
#: CodeSigner contract is allowed).
INSTALLATION_BANNED = re.compile(
    r"\b(?:CodeSignatureBuilder|CMSSigner|MachOImage|EntitlementsPolicy)\b")


class Violation:
    def __init__(self, path: Path, line_no: int, text: str) -> None:
        self.path = path
        self.line_no = line_no
        self.text = text.strip()

    def __str__(self) -> str:
        return f"{self.path.relative_to(REPO_ROOT)}:{self.line_no}: {self.text}"



def is_exempt(path: Path) -> bool:
    """The checker, rule-specific fixtures and source audit are not product content."""
    return (
        path.name == "check_repo.py"
        or path.parts[-3:] == ("docs", "engineering", "source-audit.md")
        or ("scripts" in path.parts and "tests" in path.parts)
    )


def is_legal_notice(path: Path) -> bool:
    """Required copyright and licence notices may identify upstream works."""
    return path.name == "NOTICE" or path.name.startswith("LICENSE")


def iter_files() -> list[Path]:
    files: list[Path] = []
    for path in REPO_ROOT.rglob("*"):
        if not path.is_file():
            continue
        if any(part in SKIP_DIRS for part in path.parts):
            continue
        if path.suffix.lower() in SCAN_SUFFIXES or path.name in {
            "Makefile", "LICENSE", "NOTICE", "SECURITY.md",
        }:
            files.append(path)
    return sorted(files)


#: Files the repository must always contain.
REQUIRED_LAYOUT = [
    "docs/website/index.html",
    "docs/website/install.html",
    "docs/website/source.json",
    "docs/website/assets/site.css",
    "KagiStoreKit/Package.swift",
    "project.yml",
    "README.md",
    ".github/workflows/ci.yml",
    ".github/workflows/pages.yml",
    ".github/workflows/release.yml",
    ".github/workflows/publish-release.yml",
    ".github/workflows/unsigned-ipa.yml",
    "KagiStoreTests/DeepLinkRouterTests.swift",
    "KagiStoreUITests/SmokeTests.swift",
    "KagiStoreKit/Sources/Jobs/Queue/JobState.swift",
    "KagiStore/Resources/Localizations/en.lproj/Localizable.strings",
    "KagiStore/Resources/Localizations/bn.lproj/Localizable.strings",
    "Extensions/Share/Import/ShareViewController.swift",
    "Extensions/Widgets/Library/KagiStoreWidgets.swift",
    "Extensions/AppIntents/Refresh/RefreshSourcesIntent.swift",
    "Extensions/AppIntents/Downloads/DownloadAppIntent.swift",
    "Extensions/AppIntents/Installation/InstallQueueStatusIntent.swift",
    "KagiStoreKit/Sources/OnDevice/Bootstrap/BootstrapState.swift",
    "KagiStoreKit/Sources/SystemServices/Database/Migrations/SchemaMigration.swift",
    "KagiStoreTests/SigningTests/CoreSigningTests.swift",
    "KagiStoreTests/JobTests.swift",
    "KagiStoreTests/IPATests.swift",
    "KagiStoreUITests/StoreTests.swift",
    "KagiStore/App/Lifecycle/AppLifecycleCoordinator.swift",
    "KagiStore/App/Configuration/AppBuildConfiguration.swift",
    "Extensions/AppIntents/Signing/SignIPAIntent.swift",
    "Extensions/Widgets/Downloads/DownloadsWidget.swift",
    "Extensions/Widgets/Refresh/RefreshWidget.swift",
    "Extensions/Share/Processing/ShareProcessingCoordinator.swift",
    "KagiStoreKit/Sources/Backup/Encryption/BackupEnvelope.swift",
    "KagiStoreKit/Sources/Automation/Rules/AutomationRule.swift",
    "KagiStoreKit/Sources/Containers/GuestApps/GuestAppManifest.swift",
    "KagiStoreKit/Sources/Jobs/Queue/JobQueueStore.swift",
    "KagiStoreKit/Sources/Signing/Preparation/CodeResourcesBuilder.swift",
    "KagiStoreKit/Sources/Signing/Engines/Native/Signing/NativeSigner.swift",
    "KagiStoreKit/Sources/Signing/Verification/EmbeddedEntitlements.swift",
    "KagiStoreTests/RegressionTests/SigningModePersistenceTests.swift",
    # Sibling marker files: GitHub's file view merges a folder row when
    # the folder holds exactly one entry, so folders with a single
    # sub-folder carry a sibling file to keep the hierarchy visible.
    ".github/WORKFLOWS.md",
    "KagiStoreKit/Sources/Apps/README.md",
    "KagiStoreKit/Sources/Automation/README.md",
    "KagiStoreKit/Sources/Containers/README.md",
    "KagiStoreKit/Sources/JIT/README.md",
    "KagiStoreKit/Sources/Updates/README.md",
    "KagiStoreKit/Sources/OnDevice/Anisette/README.md",
    "KagiStoreKit/Sources/OnDevice/DeviceRegistration/README.md",
    "KagiStoreKit/Sources/OnDevice/Installation/README.md",
    "KagiStoreKit/Sources/OnDevice/LocalServer/README.md",
    "KagiStoreKit/Sources/OnDevice/PairingFiles/README.md",
    "KagiStoreKit/Sources/OnDevice/SelfPairing/README.md",
    "KagiStoreKit/Sources/OnDevice/Signing/README.md",
    "KagiStoreKit/Sources/Signing/Engines/Core/README.md",
    "KagiStoreKit/Sources/Signing/Engines/Standard/README.md",
    "KagiStoreKit/Sources/Signing/Hooking/README.md",
    "KagiStoreKit/Sources/Signing/Injection/README.md",
    "KagiStoreKit/Sources/SystemServices/Cache/README.md",
    "KagiStoreKit/Sources/SystemServices/Database/README.md",
    "KagiStoreKit/Sources/SystemServices/FileSystem/README.md",
    "KagiStoreKit/Sources/Accounts/DeveloperPortal/ProfileProvisioner.swift",
]

#: Directories that must exist: subsystem roots, the signing engine
#: layout, and the boundary directories that define module ownership.
#: Kept apart from files so fixtures can create them as directories.
REQUIRED_DIRS = [
    "KagiStoreKit/Sources/Apps",
    "KagiStoreKit/Sources/Containers",
    "KagiStoreKit/Sources/Automation",
    "KagiStoreKit/Sources/Jobs",
    "KagiStoreKit/Sources/Signing/Engines",
    "KagiStoreKit/Sources/Signing/Orchestration",
    "KagiStoreKit/Sources/Signing/Preparation",
    "KagiStoreKit/Sources/Signing/Verification",
    "KagiStoreKit/Sources/Signing/Engines/Native/Verification",
    # Boundary folders separate local and remote certificates, network
    # and local transfers, install and file diagnostics, backup schema
    # migrations, and package extensions from app extension targets.
    "KagiStoreKit/Sources/Accounts/DeveloperPortal/Certificates",
    "KagiStoreKit/Sources/Downloads/Transfer",
    "KagiStoreKit/Sources/Files/Transfer",
    "KagiStoreKit/Sources/Installation/Diagnostics",
    "KagiStoreKit/Sources/Files/Diagnostics",
    "KagiStoreKit/Sources/Backup/Migration",
    "KagiStoreKit/Sources/Apps/Extensions",
    "KagiStore/Features/Store",
    "KagiStore/Features/Store/Sources",
    "KagiStore/PreviewContent",
    "KagiStore/App/Lifecycle",
    "KagiStore/App/Configuration",
    "Extensions/AppIntents",
    # Second children that keep fixture trees (and the repository) free
    # of folders holding exactly one sub-folder.
    "KagiStoreKit/Sources/Jobs/Recovery",
    "KagiStoreKit/Sources/Accounts/Sessions",
    "KagiStoreKit/Sources/Downloads/Queue",
    "KagiStoreKit/Sources/Installation/InstallationService",
    "KagiStore/Resources/Configuration",
]


XCODE_PRODUCT_IDENTITY = {
    "KagiStore": {
        "PRODUCT_NAME": "$(APP_PRODUCT_NAME)",
        "PRODUCT_MODULE_NAME": "KagiStore",
        "EXECUTABLE_NAME": "$(PRODUCT_NAME)",
        "WRAPPER_NAME": "$(PRODUCT_NAME).app",
        "PRODUCT_BUNDLE_IDENTIFIER": "$(APP_BUNDLE_ID)",
    },
    "KagiStoreShare": {
        "PRODUCT_NAME": "KagiStoreShare",
        "PRODUCT_MODULE_NAME": "KagiStoreShare",
        "EXECUTABLE_NAME": "$(PRODUCT_NAME)",
        "WRAPPER_NAME": "$(PRODUCT_NAME).appex",
        "PRODUCT_BUNDLE_IDENTIFIER": "$(APP_BUNDLE_ID).share",
    },
    "KagiStoreWidgets": {
        "PRODUCT_NAME": "KagiStoreWidgets",
        "PRODUCT_MODULE_NAME": "KagiStoreWidgets",
        "EXECUTABLE_NAME": "$(PRODUCT_NAME)",
        "WRAPPER_NAME": "$(PRODUCT_NAME).appex",
        "PRODUCT_BUNDLE_IDENTIFIER": "$(APP_BUNDLE_ID).widgets",
    },
}


def check_xcode_product_identity() -> list[str]:
    """Keep app and extension output identities independent."""
    manifest = REPO_ROOT / "project.yml"
    try:
        content = manifest.read_text(encoding="utf-8")
    except OSError:
        return ["project manifest cannot be read"]

    problems: list[str] = []
    names: list[str] = []
    for target, expected in XCODE_PRODUCT_IDENTITY.items():
        match = re.search(
            rf"(?ms)^  {re.escape(target)}:\n(.*?)(?=^  [A-Za-z][A-Za-z0-9]+:\n|^schemes:)",
            content,
        )
        if match is None:
            problems.append(f"missing Xcode target: {target}")
            continue
        section = match.group(1)
        for key, value in expected.items():
            setting = re.search(rf"(?m)^        {key}: (.+)$", section)
            if setting is None or setting.group(1).strip() != value:
                problems.append(f"{target} must set {key} to {value}")
        product = re.search(r"(?m)^        PRODUCT_NAME: (.+)$", section)
        if product is not None:
            names.append(product.group(1).strip())
    if len(names) != len(set(names)):
        problems.append("app and extension product names must be distinct")
    return problems


def check_layout() -> list[str]:
    problems: list[str] = []
    if (REPO_ROOT / FORMER_CONTENT_PATH).exists():
        problems.append("a retired nested content directory is prohibited")
    for path in REPO_ROOT.rglob(LOCAL_HOOK_DIR):
        if ".git" not in path.parts and path != REPO_ROOT / LOCAL_HOOK_DIR:
            problems.append(f"local hook directory is prohibited: {path.relative_to(REPO_ROOT)}")
    for path in REPO_ROOT.rglob(INSTRUCTION_FILE_NAME):
        if ".git" not in path.parts:
            problems.append(f"instruction file is prohibited: {path.relative_to(REPO_ROOT)}")
    if (REPO_ROOT / "docs" / "website").is_dir() is False:
        problems.append("docs/website/ must exist")
    # The package layout is flat: subsystems under Sources/, suites
    # under Tests/. A re-created target-name wrapper is the overlap
    # this layout exists to prevent.
    for wrapper in ("KagiStoreKit/Sources/KagiStoreKit",
                    "KagiStoreKit/Tests/KagiStoreKitTests"):
        if (REPO_ROOT / wrapper).exists():
            problems.append(
                f"nested wrapper folder must not exist: {wrapper} — "
                "subsystems live directly under Sources/ and Tests/")
    # Hierarchy: pipeline yml files live inside .github/workflows/,
    # never loose under .github/; Sources/ and Tests/ hold folders
    # only — folder, then sub-folder, then files.
    github = REPO_ROOT / ".github"
    if github.is_dir():
        loose = sorted(p.name for p in github.iterdir()
                       if p.is_file() and p.suffix in {".yml", ".yaml"})
        if loose:
            problems.append(
                "yml files directly under .github/ — they belong in "
                ".github/workflows/ (" + ", ".join(loose) + ")")
        workflows = github / "workflows"
        if workflows.is_dir():
            allowed = {
                "ci.yml",
                "pages.yml",
                "release.yml",
                "publish-release.yml",
                "unsigned-ipa.yml",
                # Signs the release package with the configured enterprise
                # certificates and refreshes the published OCSP record.
                "enterprise-ota.yml",
                # Maintains the signed Anisette catalog and its public metadata.
                "sign-anisette-catalog.yml",
            }
            extra = sorted(p.name for p in workflows.iterdir()
                           if p.name not in allowed)
            if extra:
                problems.append(
                    ".github/workflows/ may hold only ci.yml, pages.yml, "
                    "publish-release.yml, unsigned-ipa.yml, enterprise-ota.yml, "
                    "sign-anisette-catalog.yml (found: "
                    + ", ".join(extra) + ")")
    for flat in ("KagiStoreKit/Sources", "KagiStoreKit/Tests"):
        root = REPO_ROOT / flat
        if root.is_dir():
            loose = sorted(p.name for p in root.iterdir() if p.is_file())
            if loose:
                problems.append(
                    f"{flat}/ may hold only subsystem folders "
                    f"(loose files: {', '.join(loose)})")
    # GitHub's file view merges a folder row when the folder holds
    # exactly one entry, hiding the level break the layout promises.
    # Every folder must therefore hold either a single file or two or
    # more entries — never exactly one sub-folder.
    for dirpath, dirnames, filenames in os.walk(REPO_ROOT):
        if any(part in SKIP_DIRS for part in Path(dirpath).parts):
            dirnames[:] = []
            continue
        dirnames[:] = sorted(d for d in dirnames
                             if d != ".git" and d not in SKIP_DIRS)
        if len(dirnames) == 1 and not filenames:
            lone = Path(dirpath).relative_to(REPO_ROOT)
            # Opaque XCFramework bundle/slice layouts are specified by
            # Apple and should not be modified with repository README files.
            if (
                len(lone.parts) >= 4
                and lone.parts[:2] == ("KagiStoreKit", "Dependencies")
                and "Frameworks" in lone.parts
            ):
                continue
            problems.append(
                f"{lone}/ holds exactly one sub-folder ({dirnames[0]}) — "
                "GitHub's file view merges such a row; add a README or a "
                "second entry beside it")
    for relative in REQUIRED_LAYOUT:
        if not (REPO_ROOT / relative).exists():
            problems.append(f"missing required file: {relative}")
    for relative in REQUIRED_DIRS:
        if not (REPO_ROOT / relative).is_dir():
            problems.append(f"missing required directory: {relative}")
    return problems


def is_retired_identifier(token: str) -> bool:
    normalized = token.lower()
    digest = hashlib.sha256(normalized.encode("utf-8")).hexdigest()
    return (len(normalized), digest) in FORBIDDEN_TOKEN_HASHES


CMS_OID_LITERAL = "1.2.840." + "113549.1.7.2"
CMS_OID_OWNER = Path("KagiStoreKit/Sources/Shared/Utilities/DER.swift")


def check_cms_object_identifiers() -> list[Violation]:
    """The CMS SignedData identifier is spelled once, in one constant.

    Profile parsing, profile verification and CMS signing all decide whether a blob is
    signed data by comparing against `CMSObjectIdentifier.signedData`. A literal
    repeated in any of them is how the three drift apart, and a drifted comparison
    either rejects a valid profile or accepts an invalid one.
    """
    violations: list[Violation] = []
    for path in sorted((REPO_ROOT / "KagiStoreKit" / "Sources").rglob("*.swift")):
        relative = path.relative_to(REPO_ROOT)
        if relative == CMS_OID_OWNER:
            continue
        for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
            if CMS_OID_LITERAL in line:
                violations.append(Violation(
                    str(relative), number,
                    "spells the CMS SignedData identifier instead of using "
                    "CMSObjectIdentifier.signedData"))
    return violations


PROVENANCE_DOCUMENTS = {
    Path("docs/engineering/phase-2-reference-evidence.md"),
    Path("docs/engineering/source-feature-comparison.md"),
    Path("docs/installation/phase-4-reference-evidence.md"),
    Path("docs/research/apple-account-anisette-lifecycle.md"),
    Path("docs/signing/phase-3-reference-evidence.md"),
    Path("docs/engineering/implementation/reference-parity.md"),
}


def is_provenance_document(path: Path) -> bool:
    """Allow pinned upstream identifiers only in explicit provenance records."""
    try:
        return path.relative_to(REPO_ROOT) in PROVENANCE_DOCUMENTS
    except ValueError:
        return False


def check_tokens() -> list[Violation]:
    violations: list[Violation] = []
    for path in iter_files():
        if is_exempt(path) or is_legal_notice(path) or is_provenance_document(path):
            continue
        try:
            content = path.read_text(encoding="utf-8")
        except (UnicodeDecodeError, OSError):
            continue
        for line_no, line in enumerate(content.splitlines(), start=1):
            words = re.findall(r"[a-z0-9-]+", line.lower())
            if any(is_retired_identifier(word) for word in words):
                violations.append(Violation(path, line_no, "retired external identifier found"))
    return violations


def check_legacy_metadata() -> list[Violation]:
    violations: list[Violation] = []
    legacy_patterns = [
        re.compile(r"com\.kagistore\.app\b"),
        re.compile(r"ani\.iloader\.app"),
        re.compile(r"certs\.example\.invalid"),
        re.compile(r"SSL_CERT_BASE_URL"),
    ]
    for path in iter_files():
        if is_exempt(path):
            continue
        try:
            content = path.read_text(encoding="utf-8")
        except (UnicodeDecodeError, OSError):
            continue
        for line_no, line in enumerate(content.splitlines(), start=1):
            for pattern in legacy_patterns:
                if pattern.search(line):
                    violations.append(Violation(
                        path, line_no, f"legacy metadata: {line.strip()}"))
                    break
    return violations


def _swift_files() -> list[Path]:
    return [path for path in iter_files() if path.suffix == ".swift"
            and not is_exempt(path)]


def _read(path: Path) -> str | None:
    try:
        return path.read_text(encoding="utf-8")
    except (UnicodeDecodeError, OSError):
        return None


def check_naming() -> list[Violation]:
    """Ensure the retired subsystem label does not return."""
    violations: list[Violation] = []
    for path in iter_files():
        if is_exempt(path):
            continue
        content = _read(path)
        if content is None:
            continue
        for line_no, line in enumerate(content.splitlines(), start=1):
            if INFRASTRUCTURE_PATTERN.search(line):
                violations.append(Violation(
                    path, line_no, f"retired subsystem label: {line.strip()}"))
    return violations


#: Identifiers retired by earlier signing renames. A hit means a
#: stale reference survived somewhere it should not. `Signing/Engines`
#: and `Signing/Orchestration` are the current paths and never appear
#: here.
STALE_ENGINE_TOKENS = (
    "SigningEngine", "EngineSelection", "AutomaticSelection",
    "EngineCompatibility", "makeEngine", "noCompatibleEngine",
    "Signing/Backends", "Signing/Selection",
)


def check_collisions() -> list[Violation]:
    """Folder/file name collisions and self-nesting directories."""
    violations: list[Violation] = []
    for path in REPO_ROOT.rglob("*"):
        if any(part in SKIP_DIRS for part in path.parts):
            continue
        if path.is_file() and path.name != ".gitkeep":
            sibling = path.with_suffix("")
            if sibling.is_dir():
                violations.append(Violation(
                    path, 0,
                    f"file/directory collision: {path.name} and "
                    f"{sibling.name}/"))
        if (path.is_dir() and (path / path.name).exists()
                and not _is_package_target_root(path)):
            violations.append(Violation(
                path, 0, f"directory nests inside itself: {path.name}/"))
    return violations


def _is_package_target_root(path: Path) -> bool:
    """A package's target root may host a same-named subsystem.

    The flat layout puts subsystems directly under the target path, so
    `KagiStoreKit/Sources/Sources` (the feed subsystem) is intentional;
    anywhere else `X/X` is still a botched move.
    """
    return (path.name in {"Sources", "Tests"}
            and (path.parent / "Package.swift").exists())


def check_stale_names() -> list[Violation]:
    """Retired engine-era identifiers must not survive the rename."""
    violations: list[Violation] = []
    targets = list(_swift_files()) + [
        p for p in iter_files() if p.suffix == ".md"]
    for path in targets:
        if is_exempt(path) or is_legal_notice(path):
            continue
        content = _read(path)
        if content is None:
            continue
        for line_no, line in enumerate(content.splitlines(), start=1):
            for token in STALE_ENGINE_TOKENS:
                if token in line:
                    violations.append(Violation(
                        path, line_no,
                        f"stale name '{token}': {line.strip()}"))
    return violations


def check_imports() -> list[Violation]:
    """Every import must be an Apple framework, first-party module, or XCTest."""
    violations: list[Violation] = []
    for path in _swift_files():
        content = _read(path)
        if content is None:
            continue
        for line_no, line in enumerate(content.splitlines(), start=1):
            match = IMPORT_PATTERN.match(line)
            if not match:
                continue
            module = match.group(1)
            if module not in IMPORT_ALLOWLIST:
                violations.append(Violation(
                    path, line_no, f"third-party import: {line.strip()}"))
                continue
            relative = path.relative_to(REPO_ROOT).parts
            is_core_source = relative[:2] == ("KagiStoreKit", "Sources")
            is_app_source = relative and relative[0] in {
                "KagiStore", "Extensions"}
            if is_core_source and module in CORE_UI_IMPORTS:
                violations.append(Violation(
                    path, line_no,
                    f"KagiStoreKit source must not import UI framework {module}"))
            if is_core_source and module in {"KagiStoreKit", "KagiStore"}:
                violations.append(Violation(
                    path, line_no, f"KagiStoreKit source must not import {module}"))
            if relative and relative[0] == "KagiStore" and module == "KagiStore":
                violations.append(Violation(
                    path, line_no, "KagiStore source must not import itself"))
            if is_app_source and module in APP_FORBIDDEN_MODULES:
                violations.append(Violation(
                    path, line_no,
                    f"app source must depend on KagiStoreKit, not low-level C module {module}"))
    return violations


def check_composition_root() -> list[Violation]:
    """Keep production service construction in the app composition root."""
    violations: list[Violation] = []
    app_roots = {REPO_ROOT / "KagiStore", REPO_ROOT / "Extensions"}
    composition_root = REPO_ROOT / "KagiStore" / "App" / "Environment" / "AppEnvironment.swift"
    for path in _swift_files():
        if not any(path.is_relative_to(root) for root in app_roots):
            continue
        if path == composition_root:
            continue
        content = _read(path)
        if content is None:
            continue
        for line_no, line in enumerate(content.splitlines(), start=1):
            match = COMPOSITION_CONSTRUCTION.search(line)
            if match:
                violations.append(Violation(
                    path, line_no,
                    f"service {match.group(0).split('(')[0].strip()} must be constructed in AppEnvironment"))
    return violations


def check_secret_logging() -> list[Violation]:
    """Secrets must never reach log or print calls."""
    violations: list[Violation] = []
    for path in _swift_files():
        content = _read(path)
        if content is None:
            continue
        for line_no, line in enumerate(content.splitlines(), start=1):
            if SECRET_LOG_CALL.search(line) and SECRET_WORD.search(line):
                violations.append(Violation(
                    path, line_no, f"secret in log output: {line.strip()}"))
    return violations



def check_embedded_secrets() -> list[Violation]:
    """Reject credential-shaped values in repository text files."""
    violations: list[Violation] = []
    for path in iter_files():
        if is_exempt(path):
            continue
        content = _read(path)
        if content is None:
            continue
        relative_parts = path.relative_to(REPO_ROOT).parts
        is_test_fixture = (
            relative_parts[:2] == ("KagiStoreKit", "Tests")
            or relative_parts[0] in {"KagiStoreTests", "KagiStoreUITests"}
        )
        patterns = EMBEDDED_SECRET_PATTERNS[:3] if is_test_fixture else EMBEDDED_SECRET_PATTERNS
        for line_no, line in enumerate(content.splitlines(), start=1):
            if any(pattern.search(line) for pattern in patterns):
                violations.append(Violation(path, line_no, "possible embedded credential"))
    return violations


def check_commit_message(message: str) -> list[str]:
    """Reject co-author, signing, review, and generated-by trailers."""
    return [
        match.group(0).strip()
        for match in DISALLOWED_COMMIT_MARKERS.finditer(message)
    ]


def check_current_commit() -> list[str]:
    """Validate the current commit message when running inside a checkout."""
    try:
        import subprocess
        message = subprocess.run(
            ["git", "-C", str(REPO_ROOT), "show", "-s", "--format=%B", "HEAD"],
            check=True, capture_output=True, text=True,
        ).stdout
    except (OSError, subprocess.CalledProcessError):
        return []
    return check_commit_message(message)

def _dir_names(root: Path) -> set[str]:
    if not root.is_dir():
        return set()
    return {entry.name for entry in root.iterdir() if entry.is_dir()}


def check_boundaries() -> list[Violation]:
    """Subsystem layout and one-way dependency rules."""
    violations: list[Violation] = []

    kit_root = REPO_ROOT / "KagiStoreKit" / "Sources"
    for name in sorted(_dir_names(kit_root) - ALLOWED_KIT_DIRS):
        violations.append(Violation(
            kit_root, 0, f"unknown KagiStoreKit subsystem folder: {name}"))

    app_root = REPO_ROOT / "KagiStore"
    for name in sorted(_dir_names(app_root) - ALLOWED_APP_DIRS):
        violations.append(Violation(
            app_root, 0, f"unknown app folder: {name}"))
    for name in sorted(_dir_names(app_root / "Features") - ALLOWED_FEATURE_DIRS):
        violations.append(Violation(
            app_root / "Features", 0, f"unknown feature module: {name}"))

    signing_root = kit_root / "Signing"
    for name in sorted(_dir_names(signing_root) - SIGNING_ALLOWED):
        violations.append(Violation(
            signing_root, 0, f"unknown Signing folder: {name}"))
    engines_root = signing_root / "Engines"
    for name in sorted(_dir_names(engines_root) - ENGINES_ALLOWED):
        violations.append(Violation(
            engines_root, 0, f"unknown Signing/Engines folder: {name}"))
    installation_root = kit_root / "Installation"
    for root, pattern, message in (
        (engines_root, ENGINES_BANNED,
         "signing signer references installation machinery"),
        (installation_root, INSTALLATION_BANNED,
         "installation contains signing primitives"),
    ):
        if not root.is_dir():
            continue
        for path in sorted(root.rglob("*.swift")):
            content = _read(path)
            if content is None:
                continue
            for line_no, line in enumerate(content.splitlines(), start=1):
                if pattern.search(line):
                    violations.append(Violation(path, line_no,
                                                f"{message}: {line.strip()}"))
    return violations


def main() -> int:
    problems = check_layout() + check_xcode_product_identity()
    violations = (check_tokens() + check_legacy_metadata() + check_naming()
                  + check_imports() + check_composition_root()
                  + check_secret_logging() + check_embedded_secrets()
                  + check_boundaries() + check_stale_names()
                  + check_collisions() + check_cms_object_identifiers())

    commit_problems = check_current_commit()
    for problem in problems:
        print(f"[layout] {problem}")
    for problem in commit_problems:
        print(f"[commit] {problem}")
    for violation in violations:
        print(f"[token]  {violation}")

    if problems or violations or commit_problems:
        print(f"\ncheck_repo: {len(problems)} layout problem(s), "
              f"{len(violations)} content violation(s), "
              f"{len(commit_problems)} commit violation(s)")
        return 1
    print("check_repo: OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
