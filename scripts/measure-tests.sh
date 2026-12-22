#!/bin/bash
# Throwaway: times several ways to launch the same built tests.
mode=$1
run() {
    local name=$1; shift
    echo "MEASURE begin $name $(date +%s)"
    xcodebuild test-without-building \
        -project wooloo.xcodeproj -scheme wooloo -configuration Debug \
        -destination 'platform=macOS' -derivedDataPath build/DerivedData \
        -disableAutomaticPackageResolution -skipPackageUpdates \
        -test-timeouts-enabled YES -default-test-execution-time-allowance 120 "$@" 2>&1
    echo "MEASURE end $name $(date +%s) status $?"
}
args() { a=(); while IFS= read -r l; do a+=("$l"); done < <(python3 scripts/ci_tests.py arguments "$1"); }
par() { p=(-parallel-testing-enabled YES -parallel-testing-worker-count "$1"); }
tiny=(-only-testing:woolooTests/WorkspaceTreeTests)
args "$mode"
if [ "$mode" = plain ]; then
    par 2; run share-2-first "${p[@]}" "${a[@]}"
    run tiny-2 "${p[@]}" "${tiny[@]}"
    run tiny-serial -parallel-testing-enabled NO "${tiny[@]}"
    par 3; run share-3 "${p[@]}" "${a[@]}"
    run share-3-again "${p[@]}" "${a[@]}"
else
    run tiny-serial-first -parallel-testing-enabled NO "${tiny[@]}"
    par 3; run share-3 "${p[@]}" "${a[@]}"
    par 2; run share-2 "${p[@]}" "${a[@]}"
    run share-serial -parallel-testing-enabled NO "${a[@]}"
    par 3; run share-3-again "${p[@]}" "${a[@]}"
fi
exit 0
