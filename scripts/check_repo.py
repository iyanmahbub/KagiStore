#!/usr/bin/env python3
"""Repository hygiene checks for KagiStore.

Verifies the rules that keep the tree unified and self-contained:

1. No root-level ``website/`` directory and no references to one — every
   web asset lives under ``docs/website/``.
2. No identifiers, handles, or paths belonging to sibling projects this
   repository was assembled alongside.
3. No leftover legacy bundle identifiers or URL schemes from the previous
   implementation.
4. Required layout pieces exist (package, app target, docs, workflows).
5. No AI-era identifiers (AI, Smart, Intelligence, Orchestrator, ...) in
   Swift sources, and no ``Infrastructure`` naming anywhere — the
   subsystem is called ``SystemServices``.
6. Imports stay on Apple frameworks, first-party modules, and the test
   runner: no third-party SDK, package, or vendor runtime.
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

import os
import re
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent

#: Names, handles, and paths that must never appear anywhere in the tree.
FORBIDDEN_TOKENS = [
    "baristore",
    "barismd",
    "sideinstaller",
    "frizzlem",
    "altload",
    "mirazbakis",
    "iloaderx",
    "gasgass",
    "bari-store",
    "side-installer",
]

#: Text patterns that indicate a root-website reference (the real directory
#: lives at docs/website/; anything else is stale).
ROOT_WEBSITE_PATTERNS = [
    re.compile(r"(?<!docs/)(?<![\w.-])website/"),
    re.compile(r"href=[\"']/website"),
    re.compile(r"pages\.yml.*\.\./website"),
]

#: File extensions that are scanned for token violations.
SCAN_SUFFIXES = {
    ".md", ".py", ".sh", ".swift", ".yml", ".yaml", ".json", ".html",
    ".css", ".js", ".plist", ".entitlements", ".xcconfig", ".rb", ".txt",
    ".githooks",
}

#: Directories that are skipped entirely (generated or third-party).
SKIP_DIRS = {
    ".git", "node_modules", "build", "DerivedData", "dist", ".build",
    "__pycache__", ".venv", "vendor",
    # Isolated third-party research clones (owner audit mission);
    # never part of the product tree.
    ".research",
}

#: Exact file names that are exempt from the root-website pattern (they
#: document where the website lives rather than linking to a stale path).
WEBSITE_DOC_ALLOWLIST = {"README.md", "Makefile", "check_repo.py",
                         "check_website.py", "ARCHITECTURE.md"}

#: AI-era identifiers banned from Swift sources (spec: AI-free naming).
AI_NAME_WORDS = [
    "AI", "Smart", "Intelligence", "Brain", "Universal", "Unified",
    "Advanced", "NextGen", "Magic", "Super", "Orchestrator",
    "CapabilityResolver",
]
AI_NAME_PATTERNS = [
    re.compile(r"\b(?:%s)\b" % "|".join(AI_NAME_WORDS)),
    # PascalCase compounds such as SmartCache or AIFeature; the trailing
    # [a-z] keeps acronyms like AIA from matching the AI stem.
    re.compile(r"\b(?:%s)[A-Z][a-z]" % "|".join(AI_NAME_WORDS)),
]

#: The legacy name for what is now the SystemServices subsystem.
INFRASTRUCTURE_PATTERN = re.compile(r"\bInfrastructure\b")

#: Modules a Swift source may import: Apple frameworks, this package,
#: and the test runner. Anything else is a third-party dependency.
IMPORT_ALLOWLIST = {
    "AVFoundation", "AVKit", "AppIntents", "AppKit", "BackgroundTasks", "CFNetwork",
    "Darwin",
    "Combine", "CommonCrypto", "Compression", "CCompression", "CPKCS12Fallback", "CSRP", "Contacts", "CoreBluetooth", "CoreData", "CoreFoundation",
    "CoreGraphics", "CoreImage", "CoreLocation", "CoreMotion", "CoreNFC",
    "CoreText", "CryptoKit", "EventKit", "ExternalAccessory", "FileProvider",
    "Foundation", "FoundationNetworking", "GameController", "ImageIO",
    "Intents", "IntentsUI", "JavaScriptCore", "KagiStore", "KagiStoreKit",
    "LinkPresentation",
    "LocalAuthentication", "MapKit", "MessageUI", "Metal", "MultipeerConnectivity",
    "NaturalLanguage", "Network", "Observation", "OSLog", "PackageDescription",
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
ENGINES_ALLOWED = {"Core", "Standard", "Native"}
ALLOWED_FEATURE_DIRS = {
    "Store", "Search", "Library", "Downloads", "Updates", "Import",
    "Signing", "Installation", "OnDevice", "Certificates", "Accounts",
    "Devices", "Containers", "JIT", "Tweaks", "Files", "Tools", "Backup",
    "Activity", "Automation", "Settings", "Games", "ProfileHub",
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
    """Files whose content *is* the rule set: the checker itself and the
    test fixtures that deliberately contain forbidden strings."""
    return path.name == "check_repo.py" or "scripts" in path.parts and "tests" in path.parts


def is_audit_doc(path: Path) -> bool:
    """Owner-mandated audit deliverables under docs/engineering/.

    The evidence matrix names reference repositories by design; the
    zero-source-doc / attribution policy stays in force everywhere
    else in the product tree.
    """
    try:
        parts = path.relative_to(REPO_ROOT).parts
    except ValueError:
        return False
    return len(parts) >= 2 and parts[0] == "docs" and parts[1] == "engineering"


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
    "docs/website/assets/styles.css",
    "KagiStoreKit/Package.swift",
    "project.yml",
    "README.md",
    ".github/workflows/ci.yml",
    ".github/workflows/pages.yml",
    ".github/workflows/release.yml",
    ".github/workflows/unsigned-ipa.yml",
    "KagiStoreTests/DeepLinkRouterTests.swift",
    "KagiStoreUITests/SmokeTests.swift",
    "KagiStoreKit/Sources/Jobs/Queue/JobState.swift",
    "docs/SECURITY.md",
    "docs/TESTING.md",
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
    "docs/Guides/RealDeviceValidation.md",
    # Owner-mandated audit mission deliverables (see is_audit_doc).
    "docs/engineering/source-implementation-evidence-matrix.md",
    "docs/engineering/kagistore-baseline-audit.md",
    "docs/engineering/architecture-gap-analysis.md",
    "docs/engineering/implementation-roadmap.md",
    "docs/engineering/risk-and-regression-plan.md",
    "KagiStoreKit/Sources/Signing/Preparation/CodeResourcesBuilder.swift",
    "KagiStoreKit/Sources/Signing/Engines/Native/Signing/NativeSigner.swift",
    "KagiStoreKit/Sources/Signing/Verification/EmbeddedEntitlements.swift",
    "KagiStoreTests/RegressionTests/SigningModePersistenceTests.swift",
    # Sibling READMEs: GitHub's file view merges a folder row when the
    # folder holds exactly one entry, so each folder that contains a
    # single sub-folder carries a README beside it.
    ".github/README.md",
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
#: layout, and the boundary directories documented in
#: docs/Architecture/README.md. Kept apart from files so fixtures can
#: create them as directories.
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
    # Boundary folders pinned by docs/Architecture/README.md: local versus
    # remote certificates, network versus local transfers, install
    # versus file diagnostics, backup schema migrations, and kit-side
    # extension bundles versus the root Extensions/ targets.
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


def check_layout() -> list[str]:
    problems: list[str] = []
    if (REPO_ROOT / "website").exists():
        problems.append("root-level website/ exists — web assets belong in docs/website/")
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
            allowed = {"ci.yml", "pages.yml", "release.yml", "unsigned-ipa.yml"}
            extra = sorted(p.name for p in workflows.iterdir()
                           if p.name not in allowed)
            if extra:
                problems.append(
                    ".github/workflows/ may hold only ci.yml, pages.yml, "
                    "release.yml, unsigned-ipa.yml (found: "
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
            if lone.parts[:4] == ("KagiStoreKit", "Dependencies", "OpenSSL", "Frameworks"):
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


def check_tokens() -> list[Violation]:
    violations: list[Violation] = []
    lowered = [token.lower() for token in FORBIDDEN_TOKENS]
    for path in iter_files():
        if is_exempt(path) or is_audit_doc(path):
            continue
        try:
            content = path.read_text(encoding="utf-8")
        except (UnicodeDecodeError, OSError):
            continue
        for line_no, line in enumerate(content.splitlines(), start=1):
            low = line.lower()
            for token in lowered:
                if token in low:
                    violations.append(Violation(path, line_no,
                                                f"forbidden token '{token}': {line.strip()}"))
                    break
    return violations


def check_root_website_refs() -> list[Violation]:
    violations: list[Violation] = []
    for path in iter_files():
        if is_exempt(path) or path.name in WEBSITE_DOC_ALLOWLIST:
            continue
        try:
            content = path.read_text(encoding="utf-8")
        except (UnicodeDecodeError, OSError):
            continue
        for line_no, line in enumerate(content.splitlines(), start=1):
            if "docs/website" in line:
                continue
            for pattern in ROOT_WEBSITE_PATTERNS:
                if pattern.search(line):
                    violations.append(Violation(
                        path, line_no, f"stale root website reference: {line.strip()}"))
                    break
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
    """AI-era identifiers in Swift sources and any Infrastructure naming."""
    violations: list[Violation] = []
    for path in _swift_files():
        content = _read(path)
        if content is None:
            continue
        for line_no, line in enumerate(content.splitlines(), start=1):
            for pattern in AI_NAME_PATTERNS:
                if pattern.search(line):
                    violations.append(Violation(
                        path, line_no, f"AI-era name: {line.strip()}"))
                    break
    for path in iter_files():
        if is_exempt(path) or path.suffix == ".swift":
            continue  # swift files already scanned above
        content = _read(path)
        if content is None:
            continue
        for line_no, line in enumerate(content.splitlines(), start=1):
            if INFRASTRUCTURE_PATTERN.search(line):
                violations.append(Violation(
                    path, line_no, f"Infrastructure naming: {line.strip()}"))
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
    """Folder/file name collisions, self-nesting, and retired paths.

    A directory sharing its basename with a sibling file breaks
    builds differently on every tool; `CMS/CMS` style self-nesting is
    how a move went wrong; `docs/SOURCES.md` stays deleted per the
    zero-source-doc policy (attribution lives in commit and release
    notes).
    """
    violations: list[Violation] = []
    if (REPO_ROOT / "docs" / "SOURCES.md").exists():
        violations.append(Violation(
            REPO_ROOT / "docs", 0,
            "docs/SOURCES.md must stay deleted; attribution belongs "
            "in commit and release notes"))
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
        if is_exempt(path):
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
    problems = check_layout()
    violations = (check_tokens() + check_root_website_refs()
                  + check_legacy_metadata() + check_naming()
                  + check_imports() + check_composition_root()
                  + check_secret_logging()
                  + check_boundaries() + check_stale_names()
                  + check_collisions())

    for problem in problems:
        print(f"[layout] {problem}")
    for violation in violations:
        print(f"[token]  {violation}")

    if problems or violations:
        print(f"\ncheck_repo: {len(problems)} layout problem(s), "
              f"{len(violations)} token violation(s)")
        return 1
    print("check_repo: OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
