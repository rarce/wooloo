#!/usr/bin/env bash
# all.sh <version>: checks 1-6, one fresh pair of hosts per group. Transcripts go to $OUT/<version>/ (default
# ${TMPDIR:-/tmp}/wooloo-crew-remote-checks), never into the repository.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
V=${1:?version 0.1.22 or 0.1.23}
OUT=${OUT:-${TMPDIR:-/tmp}/wooloo-crew-remote-checks}
mkdir -p "$OUT/$V"
trap '"$HERE/run.sh" down' EXIT   # the hosts go away when it ends, also on an error or an interrupt
fresh() { "$HERE/run.sh" up "$V" > "$OUT/$V/setup-$1.txt" 2>&1 || { echo "setting up the hosts failed (see $OUT/$V/setup-$1.txt)" >&2; exit 1; }; }
fresh a;  { "$HERE/checks/check1.sh"; "$HERE/checks/check2.sh"; "$HERE/checks/check4.sh"; } > "$OUT/$V/checks-1-2-4.txt" 2>&1
fresh b;  "$HERE/checks/check3.sh"  > "$OUT/$V/check3.txt" 2>&1
fresh c;  "$HERE/checks/check5.sh"  > "$OUT/$V/check5a.txt" 2>&1
fresh d;  "$HERE/checks/check5d.sh" > "$OUT/$V/check5d.txt" 2>&1
fresh e;  "$HERE/checks/check5e.sh" > "$OUT/$V/check5e.txt" 2>&1
fresh f;  "$HERE/checks/check6.sh"  > "$OUT/$V/check6.txt" 2>&1
echo "transcripts in $OUT/$V"
