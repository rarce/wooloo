#!/bin/bash
# Validate the installed Crew payload with an empty home and no development tools on PATH.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
app=$(cd "${1:?usage: check-crew-package.sh APP}" && pwd)
helper="$app/Contents/Helpers/herdr-crew"
for arch in arm64 x86_64; do
    lipo "$helper" -verify_arch "$arch"
    lipo "$app/Contents/Helpers/herdr-crew-up" -verify_arch "$arch"
done
codesign --verify --strict --all-architectures "$helper"
codesign --verify --strict --all-architectures "$app/Contents/Helpers/herdr-crew-up"
codesign --verify --deep --strict --all-architectures "$app"
cmp "$root/Vendor/herdr-crew/LICENSE" "$app/Contents/Resources/Licenses/herdr-crew/LICENSE"
fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT
mkdir "$fixture/home" "$fixture/project with spaces"
cd "$fixture/project with spaces"
git init -q
python3 - "$helper" "$fixture/home" "$root/Vendor/herdr-crew/skills/wooloo-crew/SKILL.md" <<'PY'
import json
import os
import pathlib
import subprocess
import sys

helper, home, template = sys.argv[1:]
request = dict(version=1, operation="installskill", root=os.getcwd(),
               space="package-check", terminals=[], revision="missing")
reply = subprocess.run([helper, "wooloo-v1"], input=json.dumps(request),
                       text=True, capture_output=True, env={"HOME": home, "PATH": "/usr/bin:/bin"})
if reply.returncode:
    sys.exit(reply.stderr)
installed = pathlib.Path(".claude/skills/wooloo-crew/SKILL.md")
if installed.read_bytes() != pathlib.Path(template).read_bytes():
    sys.exit("Packaged Crew skill differs from the pinned project template")
PY
