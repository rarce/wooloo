#!/bin/bash
# Checks of the wooloo-crew tool, for CI: `links APP` looks at the one inside a built app, `coverage` builds
# the tool alone as a coverage build would and runs it.
set -euo pipefail

fail() { echo "::error::$1"; exit 1; }

# Built with coverage, it would write default.profraw into the directory a role runs it from. The
# profile runtime may still be linked; the coverage mapping is what instrumented code leaves.
# Read whole before searching: `grep -q` on a pipe could end otool early and hide a match.
refuse_coverage() {
    local commands
    commands=$(otool -l "$1")
    if grep __llvm_covmap <<<"$commands"; then fail "wooloo-crew is built with code coverage"; fi
}

case "${1:-}" in
    links)
        # The tool is copied out of the bundle to run, so nothing it loads may be found relative to
        # where it sits, such as a back-deployed Swift runtime library.
        tool="${2:?Pass the built app}/Contents/Helpers/wooloo-crew"
        refuse_coverage "$tool"
        libraries=$(otool -L "$tool")
        if grep -E '@(rpath|executable_path|loader_path)' <<<"$libraries"; then
            fail "wooloo-crew depends on libraries it cannot find once copied"
        fi
        ;;
    coverage)
        # The tool is run from each role's checkout. A build that gathers coverage overrides CLANG_COVERAGE_MAPPING for
        # every target, which instruments the ones that do not opt out with ENABLE_CODE_COVERAGE = NO, and an
        # instrumented tool leaves default.profraw in the directory it runs from. The suite does not gather
        # coverage, so this builds the tool alone with that override and checks what it leaves.
        xcodebuild build \
            -project wooloo.xcodeproj -target wooloo-crew -configuration Debug \
            -clonedSourcePackagesDirPath build/DerivedData/SourcePackages \
            -disableAutomaticPackageResolution -skipPackageUpdates \
            SYMROOT="$PWD/build/CrewCoverage/Products" OBJROOT="$PWD/build/CrewCoverage/Intermediates" \
            CLANG_COVERAGE_MAPPING=YES \
            CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=
        tool=$(find "$PWD/build/CrewCoverage" -name wooloo-crew -type f -perm -u+x | sed -n 1p)
        [ -n "$tool" ] || fail "wooloo-crew was not built"
        refuse_coverage "$tool"
        directory=$(mktemp -d)
        (cd "$directory" && env -u LLVM_PROFILE_FILE "$tool" --version)
        if [ -n "$(ls -A "$directory")" ]; then
            ls -la "$directory"
            fail "wooloo-crew left files in the directory it ran from"
        fi
        ;;
    *)
        echo "Usage: $0 links APP | coverage" >&2
        exit 2
        ;;
esac
