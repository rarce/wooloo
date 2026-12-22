#!/bin/bash
# Throwaway: repeats two tests that failed once, in one compile mode, idle and under load.
settings=(COMPILER_INDEX_STORE_ENABLE=NO)
[ "$1" = whole ] && settings+=(SWIFT_COMPILATION_MODE=wholemodule SWIFT_OPTIMIZATION_LEVEL=-Onone)
common=(-project wooloo.xcodeproj -scheme wooloo -configuration Debug -destination platform=macOS
    -derivedDataPath build/DerivedData -disableAutomaticPackageResolution -skipPackageUpdates)
xcodebuild build-for-testing "${common[@]}" "${settings[@]}" \
    CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= > build.log 2>&1 || { tail -50 build.log; exit 1; }
kitty=CoreKittyImageTests/testADeeperAttachKeepsTheImageAndTheKeysGoToTheStreamThatIsShown
overflow=HerdrStoreCoreTests/testHistoryOverflowOpensReplacementBeforeClosingAtLargeSize
repeat() {
    local name=$1 test=$2 count=$3
    xcodebuild test-without-building "${common[@]}" -parallel-testing-enabled NO -test-iterations "$count" \
        "-only-testing:woolooTests/$test" > "run-$name.log" 2>&1
    echo "REPEAT $name passed $(grep -c "' passed (" "run-$name.log") failed $(grep -c "' failed (" "run-$name.log")"
    grep -E "error: .*(XCTAssert|failed)" "run-$name.log" | sed 's/^.*woolooTests\///' | sort | uniq -c | head -5
}
repeat kitty-idle "$kitty" 200
repeat overflow-idle "$overflow" 80
load=()
for _ in 1 2 3; do yes > /dev/null & load+=($!); done
repeat kitty-load "$kitty" 200
repeat overflow-load "$overflow" 80
kill "${load[@]}"
exit 0
