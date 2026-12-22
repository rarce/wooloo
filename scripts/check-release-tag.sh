#!/bin/bash
# Succeeds only if TAG on the remote is still COMMIT. A tag can move after its run started: re-running that
# old run would otherwise publish the old commit under a tag that now names another one.
#   scripts/check-release-tag.sh TAG COMMIT [REMOTE]
set -euo pipefail

tag="refs/tags/$1"
commit="$2"
# An annotated tag has two lines: its own object, and with ^{} the commit it resolves to, which is the one that counts.
refs=$(git ls-remote "${3:-origin}" "$tag" "$tag^{}")
current=$(awk -v tag="$tag" '$2 == tag { own = $1 } $2 == tag "^{}" { peeled = $1 } END { print peeled ? peeled : own }' <<<"$refs")
if [ -z "$commit" ] || [ "$current" != "$commit" ]; then
    echo "::error::$1 is now ${current:-missing}, not $commit, which this run verified and built. Nothing is published."
    exit 1
fi
