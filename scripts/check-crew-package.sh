#!/bin/bash
# Validate the installed Crew payload: no herdr-crew helper, and a wooloo-crew that runs from a copy.
set -euo pipefail
app=$(cd "${1:?usage: check-crew-package.sh APP}" && pwd)
# The herdr-crew helper is no longer bundled (#339): Crew is wooloo's own, and its license is kept in
# the notices as a port. Copies an earlier version installed in Application Support are not touched.
if compgen -G "$app/Contents/Helpers/herdr-crew*" > /dev/null; then
    echo "error: the app still bundles the herdr-crew helper: $(ls "$app"/Contents/Helpers/herdr-crew*)" >&2
    exit 1
fi
if [ -e "$app/Contents/Resources/Licenses/herdr-crew" ]; then
    echo "error: the app still carries the helper's license folder" >&2
    exit 1
fi
notices="$app/Contents/Resources/THIRD_PARTY_NOTICES.txt"
# The herdr-crew entry, up to the next rule, keeps its MIT license and copyright.
entry=$(awk '/^herdr-crew Crew engine \(ported to Swift\)$/ { found = 1 } found && /^={78}$/ && ++rules == 2 { exit } found' "$notices")
grep -qx 'MIT License' <<<"$entry"
grep -qx 'Copyright (c) 2026 Roberto Arce' <<<"$entry"
codesign --verify --deep --strict --all-architectures "$app"
fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT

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
