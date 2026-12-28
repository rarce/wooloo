#!/bin/bash
# Builds and tests wooloo for CI, writing build/test.log and build/wooloo.xcresult.
#   plain   the quick check's plain build, whole-module, with every quick test its strict job does not run
#   strict  the quick check's strict build, whole-module too, with the classes scripts/ci-quick-tests.txt gives it
#   full    the strict build, per file, with every test
set -euo pipefail

job="${1:-}"
# Compiling each module whole, still unoptimized, takes about half the time on a clean runner, with the same
# diagnostics, strict ones included. That is the time most of the tests fit in.
quick=(COMPILER_INDEX_STORE_ENABLE=NO SWIFT_COMPILATION_MODE=wholemodule SWIFT_OPTIMIZATION_LEVEL=-Onone)
case "$job" in
    plain) settings=("${quick[@]}") ;;
    # The audit reads the files that were compiled from the one record of a whole-module compile.
    strict) settings=("${quick[@]}" SWIFT_STRICT_CONCURRENCY=complete) ;;
    # What a release rests on: built as people build it, with no shortcut. So it also shows the audit a record for
    # each file, and catches what only a per-file build would reject.
    full) settings=(SWIFT_STRICT_CONCURRENCY=complete) ;;
    *) echo "Usage: $0 plain|strict|full" >&2; exit 2 ;;
esac
# Assigned first: a failure inside a process substitution would go unnoticed and run every test.
selection=$(python3 scripts/ci_tests.py arguments "$job")
tests=()
while IFS= read -r argument; do tests+=("$argument"); done <<<"$selection"

# Two workers on the runner's three cores: with three, a test that waits for a busy app ran out of its time.
mkdir -p build
status=0
xcodebuild test \
    -project wooloo.xcodeproj -scheme wooloo -configuration Debug \
    -destination 'platform=macOS' -derivedDataPath build/DerivedData \
    -disableAutomaticPackageResolution -skipPackageUpdates -showBuildTimingSummary \
    "${tests[@]}" \
    -test-timeouts-enabled YES -default-test-execution-time-allowance 120 \
    -parallel-testing-enabled YES -parallel-testing-worker-count 2 \
    -resultBundlePath build/wooloo.xcresult \
    "${settings[@]}" \
    CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= \
    2>&1 | tee build/test.log || status=$?

# With parallel testing the log only names the failed tests: say where and why, which is in the result bundle.
if [ "$status" -ne 0 ] && [ -d build/wooloo.xcresult ]; then
    xcrun xcresulttool get test-results tests --path build/wooloo.xcresult | python3 scripts/ci_tests.py failures || true
fi
# A selection that matches nothing is a success for xcodebuild.
if [ "$status" -eq 0 ] && ! grep -q "^Test [Cc]ase '.*' passed" build/test.log; then
    echo "::error::xcodebuild succeeded, but no test passed" >&2
    exit 1
fi
exit "$status"
