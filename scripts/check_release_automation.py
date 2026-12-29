#!/usr/bin/env python3
"""Preflight and dry-run for the release-to-website automation.

Two jobs, one file, because they answer the same question from two sides.

**Preflight** (`--check`, the default) reads the workflow files and the release
metadata and refuses a wiring that cannot work: a trigger that never fires, a
workflow without the token permissions it needs, a publisher invocation missing
its arguments, a site build that is never run, a deploy that is not reached, a
rollback path that does not exist. `--remote` additionally asks the GitHub API
whether the workflows exist on the default branch, because a workflow that exists
only on a feature branch cannot be triggered by a release event at all.

**Dry run** (`--dry-run --ipa PATH`) does what the workflow would do with a
package, without doing it: measures the archive, prints the exact metadata entry
it would write, copies the website to a temporary directory, publishes there,
rebuilds and re-checks the copy, and leaves the repository untouched. It is the
rehearsal for the first real release.

Exit codes: 0 clean, 1 a problem was found. Nothing here publishes.
"""

from __future__ import annotations

import argparse
import importlib.util
import json
import shutil
import subprocess
import sys
import tempfile
from datetime import date
from pathlib import Path
from typing import Any

REPO_ROOT = Path(__file__).resolve().parent.parent
WORKFLOWS = REPO_ROOT / ".github" / "workflows"
SITE_ROOT = REPO_ROOT / "docs" / "website"
RELEASES_PATH = SITE_ROOT / "data" / "releases.json"


def _module(name: str, relative: str) -> Any:
    spec = importlib.util.spec_from_file_location(name, REPO_ROOT / relative)
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    assert spec.loader is not None
    spec.loader.exec_module(module)
    return module


publish = _module("publish_release", "scripts/publish_release.py")
release_metadata = _module("check_release_metadata", "scripts/check_release_metadata.py")

REQUIRED_WORKFLOWS = ("release.yml", "publish-release.yml", "pages.yml", "enterprise-ota.yml")
REQUIRED_PERMISSIONS = ("contents: write", "pages: write", "id-token: write")


def read(name: str) -> str:
    path = WORKFLOWS / name
    return path.read_text(encoding="utf-8") if path.exists() else ""


def check_files(problems: list[str]) -> None:
    for name in REQUIRED_WORKFLOWS:
        if not (WORKFLOWS / name).is_file():
            problems.append(f"missing workflow: .github/workflows/{name}")


def check_ota_pipeline(problems: list[str]) -> None:
    """The signing workflow is the only thing that makes an install link real."""
    ota = read("enterprise-ota.yml")
    if not ota:
        return
    for needle, message in (
        ("workflow_run:", "enterprise-ota.yml does not run after the unsigned package"),
        ('workflows: ["Unsigned IPA"]',
         "enterprise-ota.yml does not name the workflow whose artifact it signs"),
        ("release:", "enterprise-ota.yml does not run on a release"),
        ("schedule:", "enterprise-ota.yml never refreshes the certificate record"),
        ('cron: "0 */12 * * *"', "enterprise-ota.yml does not refresh every twelve hours"),
        ("workflow_dispatch:", "enterprise-ota.yml cannot be run by hand"),
        ("ENTERPRISE_CERTS_JSON", "enterprise-ota.yml does not read the certificate list"),
        ("ENTERPRISE_P12_BASE64", "enterprise-ota.yml does not read a single certificate"),
        ("scripts/sign_enterprise_ota.py", "enterprise-ota.yml never calls the signer"),
        ("ota/certificates.json", "enterprise-ota.yml never publishes the record"),
    ):
        if needle not in ota:
            problems.append(f"enterprise-ota.yml: {message}")
    if "certificates.json" in ota and "git add docs/website/ota/packages" in ota:
        problems.append(
            "enterprise-ota.yml commits signed packages; the record and the manifest belong in "
            "the repository, the binary belongs in a release")
    for path in ("scripts/sign_enterprise_ota.py", "scripts/sync_website_data.py"):
        if not (WORKFLOWS.parent.parent / path).is_file():
            problems.append(f"missing script: {path}")


def check_triggers(problems: list[str]) -> None:
    publish_release = read("publish-release.yml")
    if not publish_release:
        return
    if "types: [published]" not in publish_release:
        problems.append("publish-release.yml does not run on a published release")
    if "repository_dispatch:" not in publish_release or "release-published" not in publish_release:
        problems.append(
            "publish-release.yml has no repository_dispatch entry: the Release workflow cannot "
            "start it, because a run created by GITHUB_TOKEN never triggers `release`")
    if "workflow_dispatch:" not in publish_release:
        problems.append("publish-release.yml has no workflow_dispatch, so nothing can be rehearsed")
    if "dry_run:" not in publish_release:
        problems.append(
            "publish-release.yml has no dry_run input, so a release cannot be rehearsed without "
            "publishing it")
    if "asset_path:" not in publish_release:
        problems.append(
            "publish-release.yml has no asset_path input, so a controlled test package cannot be "
            "supplied")


def check_permissions(problems: list[str]) -> None:
    publish_release = read("publish-release.yml")
    if not publish_release:
        return
    for permission in REQUIRED_PERMISSIONS:
        if permission not in publish_release:
            problems.append(f"publish-release.yml lacks `{permission}`")
    release = read("release.yml")
    if release and "contents: write" not in release:
        problems.append("release.yml cannot upload an asset: it lacks `contents: write`")


def check_asset_discovery(problems: list[str]) -> None:
    text = read("publish-release.yml")
    if not text:
        return
    if "gh release download" not in text:
        problems.append("publish-release.yml does not download the release asset")
    if ".ipa" not in text:
        problems.append("publish-release.yml never looks for an .ipa asset")
    if "more than one .ipa" not in text:
        problems.append(
            "publish-release.yml does not refuse a release carrying several .ipa assets, so the "
            "download URL would be ambiguous")


def check_publisher_arguments(problems: list[str]) -> None:
    for name in ("publish-release.yml", "release.yml"):
        text = read(name)
        if not text:
            continue
        if "scripts/publish_release.py" not in text:
            problems.append(f"{name} does not call scripts/publish_release.py")
            continue
        for argument in ("--from-archive", "--tag", "--channel", "--url"):
            if argument not in text:
                problems.append(f"{name} calls the publisher without {argument}")
    # The publisher must still support the modes the workflow relies on.
    help_text = subprocess.run(
        [sys.executable, str(REPO_ROOT / "scripts" / "publish_release.py"), "--help"],
        capture_output=True, text=True, check=True).stdout
    for flag in ("--from-archive", "--tag", "--remove-url", "--dry-run"):
        if flag not in help_text:
            problems.append(f"scripts/publish_release.py no longer offers {flag}")



def check_package_verification(problems: list[str]) -> None:
    text = read("publish-release.yml")
    if not text:
        return
    if "runs-on: macos-26" not in text:
        problems.append("publish-release.yml must use macOS to verify Apple code signatures")
    if "scripts/verify_adhoc_ipa.sh" not in text:
        problems.append("publish-release.yml never runs the Apple signature/profile verifier")
    if 'cp -- "$SOURCE" "build/$NAME"' not in text:
        problems.append("the controlled test asset is not staged into build/ before verification")
    if "is_relative_to(root)" not in text:
        problems.append("the controlled test asset path is not confined to the checkout")
    verifier = REPO_ROOT / "scripts" / "verify_adhoc_ipa.sh"
    if not verifier.is_file():
        problems.append("scripts/verify_adhoc_ipa.sh is missing")
    else:
        body = verifier.read_text(encoding="utf-8")
        for needle, message in (
            ("codesign --verify --deep --strict", "the IPA verifier does not validate the Apple code signature"),
            ("security cms -D -i", "the IPA verifier does not decode the embedded profile"),
            ("DeveloperCertificates", "the IPA verifier does not match the signing certificate to the profile"),
            ("ProvisionedDevices", "the IPA verifier does not require a device-scoped Ad Hoc profile"),
            ("get-task-allow", "the IPA verifier does not reject development profiles"),
        ):
            if needle not in body:
                problems.append(message)
    release = read("release.yml")
    if release and "releases/latest/download/manifest.plist" in release:
        problems.append("release.yml points a tag-specific IPA at the moving latest manifest")
    if release and "releases/download/${GITHUB_REF_NAME}/manifest.plist" not in release:
        problems.append("release.yml does not pin the OTA manifest to the package's release tag")
    if release and "scripts/verify_adhoc_ipa.sh" not in release:
        problems.append("release.yml publishes without running the Apple signature/profile verifier")


def check_site_integration(problems: list[str]) -> None:
    text = read("publish-release.yml")
    if not text:
        return
    for command in ("docs/website/build.py", "check_website.py", "check_site_data.py"):
        if command not in text:
            problems.append(f"publish-release.yml does not run {command} after publishing")


def check_metadata(problems: list[str]) -> None:
    try:
        document = json.loads(RELEASES_PATH.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as error:
        problems.append(f"releases.json cannot be read: {error}")
        return
    problems.extend(release_metadata.check_metadata(document))


def check_deployment(problems: list[str]) -> None:
    text = read("publish-release.yml")
    if not text:
        return
    if "upload-pages-artifact" not in text or "deploy-pages" not in text:
        problems.append(
            "publish-release.yml does not deploy Pages itself: a push made with GITHUB_TOKEN "
            "does not trigger pages.yml, so the site would stay on the old release")
    commit = text.find("git commit")
    deploy = text.find("deploy-pages")
    if commit == -1 or deploy == -1 or deploy < commit:
        problems.append("publish-release.yml deploys before committing, so it ships stale pages")
    # The deployment lives in its own job: it needs the publish job to have finished, and
    # it carries the github-pages environment. Measurement must not, because a rehearsal
    # behind environment protection rules would never run.
    if "  deploy:" not in text:
        problems.append("publish-release.yml has no separate deploy job")
        return
    deploy_job = text[text.index("  deploy:") :]
    publish_job = text[text.index("  publish:") : text.index("  deploy:")]
    if "needs: publish" not in deploy_job:
        problems.append("the deploy job does not depend on the publish job, so it can deploy nothing")
    if "environment:" not in deploy_job:
        problems.append("the deploy job has no github-pages environment")
    if "!inputs.dry_run" not in deploy_job:
        problems.append("the deploy job would run during a rehearsal")
    if "environment:" in publish_job:
        problems.append(
            "the publish job carries an environment, so a rehearsal would wait for its "
            "protection rules instead of measuring")


def check_rollback(problems: list[str]) -> None:
    text = read("publish-release.yml")
    if not text:
        return
    if "workflow_dispatch:" not in text:
        problems.append("no way to republish or withdraw a release without a new release event")
    if "--remove-url" not in (REPO_ROOT / "scripts" / "publish_release.py").read_text(encoding="utf-8"):
        problems.append("scripts/publish_release.py has no --remove-url, so nothing can withdraw one")


def check_remote(problems: list[str], notes: list[str]) -> None:
    """Asks GitHub what it actually has on the default branch and what this token may do."""
    def api(path: str) -> tuple[bool, Any]:
        result = subprocess.run(
            ["gh", "api", path], capture_output=True, text=True)
        if result.returncode != 0:
            return False, result.stderr.strip()
        try:
            return True, json.loads(result.stdout)
        except json.JSONDecodeError:
            return False, "unreadable response"

    ok, repository = api("repos/{owner}/{repo}".replace("{owner}/{repo}", repository_slug()))
    if not ok:
        problems.append(f"GitHub API unavailable: {repository}")
        return
    default_branch = repository.get("default_branch")
    notes.append(f"default branch: {default_branch}")

    ok, contents = api(
        f"repos/{repository_slug()}/contents/.github/workflows?ref={default_branch}")
    if not ok:
        problems.append(f"cannot list workflows on {default_branch}: {contents}")
        return
    present = {item["name"] for item in contents}
    for name in REQUIRED_WORKFLOWS:
        if name not in present:
            problems.append(
                f"{name} is not on the default branch ({default_branch}). A `release` event only "
                "runs workflows from that branch, so the automation cannot fire until this lands "
                "there")
    ok, _ = api(f"repos/{repository_slug()}/actions/permissions")
    if not ok:
        problems.append(
            "this token cannot read repository Actions permissions, so workflow runs cannot be "
            "verified from here")

    ok, pages = api(f"repos/{repository_slug()}/pages")
    if not ok:
        problems.append(f"Pages configuration unreadable: {pages}")
    else:
        notes.append(f"pages build type: {pages.get('build_type')}")


def repository_slug() -> str:
    data = json.loads(RELEASES_PATH.read_text(encoding="utf-8"))
    repository = data.get("repository", "https://github.com/iyanmahbub/KagiStore")
    return repository.rstrip("/").split("github.com/")[-1]


def run_checks(remote: bool) -> int:
    problems: list[str] = []
    notes: list[str] = []
    check_files(problems)
    check_triggers(problems)
    check_ota_pipeline(problems)
    check_permissions(problems)
    check_asset_discovery(problems)
    check_package_verification(problems)
    check_publisher_arguments(problems)
    check_site_integration(problems)
    check_metadata(problems)
    check_deployment(problems)
    check_rollback(problems)
    if remote:
        check_remote(problems, notes)
    for note in notes:
        print(f"note: {note}")
    for problem in problems:
        print(f"problem: {problem}", file=sys.stderr)
    if problems:
        print(f"check_release_automation: {len(problems)} problem(s)", file=sys.stderr)
        return 1
    print("check_release_automation: OK")
    return 0


# MARK: - Dry run


def dry_run(ipa: Path, tag: str | None, channel: str, url: str | None) -> int:
    document = json.loads(RELEASES_PATH.read_text(encoding="utf-8"))
    bundle = document.get("bundleIdentifier", "")
    compatibility = json.loads(
        (SITE_ROOT / "data" / "compatibility.json").read_text(encoding="utf-8"))
    minimum_ios = str(compatibility.get("ios", {}).get("minimum", "17.0"))

    identity, identity_problems = publish.read_identity(ipa, bundle)
    if identity is None:
        for problem in identity_problems:
            print(f"dry run: {problem}", file=sys.stderr)
        return 1
    if tag:
        tag_version = tag[1:] if tag.startswith("v") else tag
        if tag_version != identity["version"]:
            print(
                f"dry run: tag {tag} names {tag_version}, the package is {identity['version']}",
                file=sys.stderr)
            return 1

    measurement, problems = publish.measure(
        ipa, bundle, identity["version"], identity["build"], minimum_ios)
    if measurement is None:
        for problem in problems:
            print(f"dry run: {problem}", file=sys.stderr)
        return 1

    artifact_url = url or (
        f"https://github.com/{repository_slug()}/releases/download/"
        f"{tag or 'v' + measurement.version}/{measurement.name}")
    url_problem = release_metadata.check_url(artifact_url)
    if url_problem:
        print(f"dry run: {url_problem}", file=sys.stderr)
        return 1

    proposed = publish.apply_release(
        document, measurement, artifact_url, channel, [], date.today().isoformat())
    problems = release_metadata.check_metadata(proposed)
    if problems:
        for problem in problems:
            print(f"dry run: {problem}", file=sys.stderr)
        return 1

    print(f"package: {ipa}")
    print(f"bundle: {measurement.bundle_identifier}  version: {measurement.version}  "
          f"build: {measurement.build}")
    print(f"sha256: {measurement.sha256}")
    print(f"bytes: {measurement.size_bytes}")
    print(f"url: {artifact_url}")
    print("proposed entry:")
    entry = next(
        item for item in proposed["releases"]
        if item.get("version") == measurement.version
        and str(item.get("build")) == measurement.build)
    print(json.dumps(entry, indent=2))

    # The site half, in a copy: build it, then prove the built pages are current.
    with tempfile.TemporaryDirectory() as temporary:
        site = Path(temporary) / "website"
        shutil.copytree(SITE_ROOT, site)
        (site / "data" / "releases.json").write_text(
            json.dumps(proposed, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
        build = subprocess.run(
            [sys.executable, str(site / "build.py")], capture_output=True, text=True)
        if build.returncode != 0:
            print(f"dry run: the site build failed in a copy: {build.stderr.strip()}",
                  file=sys.stderr)
            return 1
        recheck = subprocess.run(
            [sys.executable, str(site / "build.py"), "--check"],
            capture_output=True, text=True)
        if recheck.returncode != 0:
            print(f"dry run: the rebuilt copy is not current: {recheck.stdout.strip()}",
                  file=sys.stderr)
            return 1
        rendered = (site / "data" / "releases.json").read_text(encoding="utf-8")
        for expected in (measurement.sha256, artifact_url, measurement.version):
            if expected not in rendered:
                print(f"dry run: the published copy is missing {expected}", file=sys.stderr)
                return 1
    print("site copy: rebuilt, validated, unchanged in the repository")
    print("dry run complete: nothing was committed, published or modified")
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="preflight (the default)")
    parser.add_argument("--remote", action="store_true", help="also ask the GitHub API")
    parser.add_argument("--dry-run", action="store_true", help="rehearse a package")
    parser.add_argument("--ipa", type=Path, help="the package to rehearse")
    parser.add_argument("--tag", help="the release tag it would be published under")
    parser.add_argument("--channel", default="adhoc")
    parser.add_argument("--url", help="the asset URL it would be recorded with")
    arguments = parser.parse_args(argv)

    if arguments.dry_run:
        if arguments.ipa is None:
            print("check_release_automation: --dry-run needs --ipa", file=sys.stderr)
            return 1
        return dry_run(arguments.ipa, arguments.tag, arguments.channel, arguments.url)
    return run_checks(arguments.remote)


if __name__ == "__main__":
    raise SystemExit(main())
