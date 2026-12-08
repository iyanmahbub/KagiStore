#!/usr/bin/env python3
"""Compare configured repository heads/releases and open private tracking issues."""

from __future__ import annotations

import json
import os
import re
import sys
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path
from typing import Any

API_ROOT = "https://api.github.com"
REPOSITORY_PATTERN = re.compile(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+\Z")


def api_json(token: str, method: str, path: str, payload: dict[str, Any] | None = None) -> Any:
    body = None if payload is None else json.dumps(payload).encode("utf-8")
    request = urllib.request.Request(
        API_ROOT + path,
        data=body,
        method=method,
        headers={
            "Accept": "application/vnd.github+json",
            "Authorization": f"Bearer {token}",
            "User-Agent": "KagiStore-Upstream-Watcher",
            "X-GitHub-Api-Version": "2022-11-28",
        },
    )
    try:
        with urllib.request.urlopen(request, timeout=30) as response:
            return json.loads(response.read().decode("utf-8"))
    except urllib.error.HTTPError as error:
        raise RuntimeError(f"GitHub API request failed with HTTP {error.code}.") from None
    except (urllib.error.URLError, TimeoutError) as error:
        raise RuntimeError(f"GitHub API request failed: {error.reason if hasattr(error, 'reason') else error}.") from None


def configured_repositories() -> list[str]:
    raw_value = os.environ.get("UPSTREAM_WATCH_REPOS", "")
    repositories = list(dict.fromkeys(part.strip() for part in raw_value.split(",") if part.strip()))
    if not repositories:
        raise RuntimeError("Set the Actions variable UPSTREAM_WATCH_REPOS to a comma-separated owner/repo list.")
    if len(repositories) > 100 or any(not REPOSITORY_PATTERN.fullmatch(item) for item in repositories):
        raise RuntimeError("UPSTREAM_WATCH_REPOS must contain at most 100 comma-separated owner/repo values.")
    return repositories


def snapshot(token: str, repository: str) -> dict[str, Any]:
    encoded_repository = urllib.parse.quote(repository, safe="/")
    releases = api_json(token, "GET", f"/repos/{encoded_repository}/releases?per_page=1")
    commits = api_json(token, "GET", f"/repos/{encoded_repository}/commits?per_page=1")
    if not isinstance(releases, list) or not isinstance(commits, list) or not commits:
        raise RuntimeError("A configured repository returned an invalid release or commit response.")

    release = releases[0] if releases else None
    commit = commits[0]
    if not isinstance(commit, dict) or not commit.get("sha"):
        raise RuntimeError("A configured repository did not return a default-branch commit.")
    commit_details = commit.get("commit")
    commit_message = commit_details.get("message", "") if isinstance(commit_details, dict) else ""
    first_line = str(commit_message).splitlines()
    return {
        "release_id": release.get("id") if isinstance(release, dict) else None,
        "release_tag": release.get("tag_name") if isinstance(release, dict) else None,
        "commit_sha": str(commit["sha"]),
        "commit_message": (first_line[0] if first_line else "New commit")[:180],
    }


def changes_since(previous: dict[str, Any] | None, current: dict[str, Any], repository: str) -> list[dict[str, str]]:
    if previous is None:
        return []

    encoded_repository = urllib.parse.quote(repository, safe="/")
    events: list[dict[str, str]] = []
    current_tag = current.get("release_tag")
    previous_tag = previous.get("release_tag")
    release_changed = current_tag and (
        current_tag != previous_tag or current.get("release_id") != previous.get("release_id")
    )
    if release_changed:
        safe_tag = urllib.parse.quote(str(current_tag), safe="")
        safe_label = str(current_tag).replace("`", "'").replace("[", "\\[").replace("]", "\\]")[:120]
        events.append({
            "kind": "Release",
            "label": safe_label,
            "url": f"https://github.com/{encoded_repository}/releases/tag/{safe_tag}",
        })

    current_sha = str(current["commit_sha"])
    if current_sha != previous.get("commit_sha"):
        safe_message = str(current.get("commit_message", "New commit"))
        safe_message = safe_message.replace("`", "'").replace("[", "\\[").replace("]", "\\]")[:180]
        events.append({
            "kind": "Commit",
            "label": f"{current_sha[:12]} — {safe_message}",
            "url": f"https://github.com/{encoded_repository}/commit/{current_sha}",
        })
    return events


def create_issue(token: str, current_repository: str, upstream: str, events: list[dict[str, str]]) -> None:
    event_types = {event["kind"] for event in events}
    summary = "release and commit" if len(event_types) > 1 else next(iter(event_types)).lower()
    title = f"Upstream {summary}: {upstream}"
    details = "\n".join(f"- **{event['kind']}:** [{event['label']}]({event['url']})" for event in events)
    body = (
        "Automated tracking notice: a configured upstream has changed since the previous weekly scan.\n\n"
        f"**Repository:** `{upstream}`\n\n"
        f"{details}\n\n"
        "This issue inherits the visibility of the tracking repository."
    )
    encoded_repository = urllib.parse.quote(current_repository, safe="/")
    api_json(token, "POST", f"/repos/{encoded_repository}/issues", {"title": title, "body": body})


def read_state(state_path: Path) -> dict[str, Any]:
    if not state_path.exists():
        return {}
    try:
        decoded = json.loads(state_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as error:
        raise RuntimeError("Cached watcher state is unreadable; refusing to discard the comparison baseline.") from error
    if not isinstance(decoded, dict) or not isinstance(decoded.get("repositories", {}), dict):
        raise RuntimeError("Cached watcher state has an unexpected format.")
    return decoded


def write_state(state_path: Path, snapshots: dict[str, dict[str, Any]]) -> None:
    state_path.parent.mkdir(parents=True, exist_ok=True)
    temporary_path = state_path.with_suffix(state_path.suffix + ".tmp")
    temporary_path.write_text(
        json.dumps({"version": 1, "repositories": snapshots}, indent=2, sort_keys=True) + "\n",
        encoding="utf-8",
    )
    temporary_path.replace(state_path)


def main() -> int:
    token = os.environ.get("GH_TOKEN", "")
    current_repository = os.environ.get("GITHUB_REPOSITORY", "")
    state_value = os.environ.get("UPSTREAM_WATCH_STATE", "")
    if not token or not REPOSITORY_PATTERN.fullmatch(current_repository) or not state_value:
        raise RuntimeError("The watcher requires its GitHub token, repository context, and state path.")

    targets = configured_repositories()
    state_path = Path(state_value)
    prior_state = read_state(state_path).get("repositories", {})
    repository_metadata = api_json(
        token,
        "GET",
        f"/repos/{urllib.parse.quote(current_repository, safe='/')}",
    )
    is_private = bool(repository_metadata.get("private"))

    current_snapshots: dict[str, dict[str, Any]] = {}
    detected_changes = 0
    for repository in targets:
        current = snapshot(token, repository)
        current_snapshots[repository] = current
        events = changes_since(prior_state.get(repository), current, repository)
        if not events:
            continue
        detected_changes += len(events)
        if is_private:
            create_issue(token, current_repository, repository, events)

    write_state(state_path, current_snapshots)
    if detected_changes and not is_private:
        print(
            "::warning::Upstream changes were detected, but this repository is public; "
            "GitHub cannot create a private issue in a public repository. No issue was opened."
        )
    elif detected_changes:
        print("Upstream changes were detected and private tracking issues were opened.")
    else:
        print("The configured repositories match the previous scan; no tracking issue was needed.")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except RuntimeError as error:
        print(f"::error::{error}", file=sys.stderr)
        raise SystemExit(1) from None
