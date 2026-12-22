#!/bin/bash
# Throwaway: times clean builds with different settings on one runner.
build() {
    local name=$1; shift
    echo "BUILD begin $name $(date +%s)"
    xcodebuild build-for-testing \
        -project wooloo.xcodeproj -scheme wooloo -configuration Debug \
        -destination 'platform=macOS' -derivedDataPath "build/Derived-$name" \
        -clonedSourcePackagesDirPath build/DerivedData/SourcePackages \
        -disableAutomaticPackageResolution -skipPackageUpdates -showBuildTimingSummary \
        COMPILER_INDEX_STORE_ENABLE=NO "$@" \
        CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= 2>&1
    echo "BUILD end $name $(date +%s) status $?"
    df -h . | tail -1
}
wmo=(SWIFT_COMPILATION_MODE=wholemodule SWIFT_OPTIMIZATION_LEVEL=-Onone)
if [ "$1" = one ]; then
    build base
    build nodebug GCC_GENERATE_DEBUGGING_SYMBOLS=NO
    build wmo "${wmo[@]}"
else
    build wmo-nodebug "${wmo[@]}" GCC_GENERATE_DEBUGGING_SYMBOLS=NO
    build base
    build timing 'OTHER_SWIFT_FLAGS=$(inherited) -Xfrontend -warn-long-function-bodies=1500 -Xfrontend -warn-long-expression-type-checking=1500'
fi
exit 0
