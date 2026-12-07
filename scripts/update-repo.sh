#!/bin/bash
set -euo pipefail
: "${GITHUB_REPOSITORY:?GITHUB_REPOSITORY must be set}"
: "${GITHUB_REPOSITORY_OWNER:?GITHUB_REPOSITORY_OWNER must be set}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
python3 - "$ROOT" "$GITHUB_REPOSITORY" "$GITHUB_REPOSITORY_OWNER" "${GITHUB_REF_NAME:-}" "${RELEASE_ASSET:-}" <<'PY'
import datetime, json, subprocess, sys
from pathlib import Path
root, repository, owner, ref, asset = sys.argv[1:]
version=ref.lstrip('v') or None
if not version:
    try: version=subprocess.check_output(['git','describe','--tags','--abbrev=0'],cwd=root,text=True,stderr=subprocess.DEVNULL).strip().lstrip('v')
    except subprocess.CalledProcessError: version='1.0.0'
base=f'https://github.com/{repository}/releases/download/{ref or "latest"}'
data={'repository':repository,'owner':owner,'version':version,'updatedAt':datetime.datetime.now(datetime.timezone.utc).date().isoformat(),'downloadURL':f'{base}/{asset or f"KagiStore-{ref}.ipa"}' if ref else f'https://github.com/{repository}/releases/latest'}
Path(root,'docs/website/app-repo.json').write_text(json.dumps(data,indent=2)+'\n')
PY
