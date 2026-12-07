#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
python3 - <<'PY'
import hashlib, subprocess
from pathlib import Path
banner=Path('docs/website/assets/release-banner.png')
notes=Path('build/RELEASE_NOTES.md')
notes.parent.mkdir(parents=True, exist_ok=True)
try:
    previous=subprocess.check_output(['git','describe','--tags','--abbrev=0'],stderr=subprocess.DEVNULL,text=True).strip()
    commits=subprocess.check_output(['git','log',f'{previous}..HEAD','--pretty=format:%h%x09%s'],text=True).splitlines()
except (subprocess.CalledProcessError, FileNotFoundError):
    commits=subprocess.check_output(['git','log','-20','--pretty=format:%h%x09%s'],text=True).splitlines()
groups={'New Features':[],'Improvements':[],'Bug Fixes':[]}
for line in commits:
    short, _, subject=line.partition('\t')
    low=subject.lower()
    category='Bug Fixes' if low.startswith(('fix:', 'bugfix:', 'fix(')) else 'New Features' if low.startswith(('feat:', 'feature:', 'feat(')) else 'Improvements'
    groups[category].append(f'- {subject} (`{short}`)')
try: meta=subprocess.check_output(['find','build','-name','*.ipa','-type','f','-print0'],stderr=subprocess.DEVNULL)
except subprocess.CalledProcessError: meta=b''
paths=[Path(x.decode()) for x in meta.split(b'\0') if x]
content=['![KagiStore release](docs/website/assets/release-banner.png)','','# KagiStore Release Notes','','## Visual Highlights','','![Release highlights](docs/website/assets/release-highlights.gif)','','Video preview: add a release walkthrough to this section when available.','']
for heading,items in groups.items():
    content += [f'## {heading}', *(items or ['- No changes in this category.']), '']
content += ['## SHA-256 Metadata','','| Artifact | SHA-256 |','|---|---|']
for artifact in paths:
    digest=hashlib.sha256(artifact.read_bytes()).hexdigest()
    content.append(f'| `{artifact.name}` | `{digest}` |')
if not paths: content.append('| No packaged artifact found | — |')
notes.write_text('\n'.join(content)+'\n')
PY
