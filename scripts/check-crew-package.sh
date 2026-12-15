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

# wooloo's own Crew tool is copied out of the bundle and run from Application Support, so it must be
# universal and load nothing that is found relative to where it sits.
tool="$app/Contents/Helpers/wooloo-crew"
for arch in arm64 x86_64; do lipo "$tool" -verify_arch "$arch"; done
codesign --verify --strict --all-architectures "$tool"
# Built with coverage, the tool writes default.profraw into whatever directory a role runs it from. Xcode links
# the profile runtime whenever a build gathers coverage, even into a target that opted out, so look for the
# coverage mapping that only instrumented code leaves.
if otool -arch all -l "$tool" | grep -q __llvm_covmap; then
    echo "error: wooloo-crew is built with code coverage and would leave profile files in the current directory" >&2
    exit 1
fi
if otool -arch all -L "$tool" | grep -E '@(rpath|executable_path|loader_path)'; then
    echo "error: wooloo-crew depends on libraries it cannot find once copied" >&2
    exit 1
fi
cp "$tool" "$fixture/wooloo-crew"
reply=$(env -i HC_SESSION=package-check HC_TERMINAL_ID=t1 "$fixture/wooloo-crew" --root "$fixture" peer nobody \
    2>/dev/null) && { echo "error: wooloo-crew accepted an unbound sender" >&2; exit 1; }
if [ "$reply" != '{"detail":"Unbound sender; start a role with this version of Wooloo","status":"rejected","target":"nobody","version":1}' ]; then
    echo "error: unexpected reply from a copied wooloo-crew: $reply" >&2
    exit 1
fi
