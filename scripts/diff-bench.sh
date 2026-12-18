#!/bin/zsh
# Measure the diff engine on 10,000 wrapped rows in Release: model, first paint, worst scroll frame, resize.
# Budgets (epic #385): model <= 30 ms, first paint <= 100 ms, no scroll frame > 16 ms, resize <= 50 ms.
# A final check on a Mac, not a gate. WOOLOO_BENCH_REPEAT sets repetitions (5). No private files are read.
set -euo pipefail
root=${0:A:h:h}
derived=${WOOLOO_DERIVED_DATA:-$root/build/DerivedData-diffbench}
baseline=$root/docs/perf/diff-baseline.jsonl
save_baseline=0
while (( $# )); do
    case $1 in
        --save-baseline) save_baseline=1; shift ;;
        --baseline) baseline=$2; shift 2 ;;
        --no-baseline) baseline=; shift ;;
        *) echo "Usage: $0 [--save-baseline] [--baseline FILE] [--no-baseline]" >&2; exit 2 ;;
    esac
done
if [[ $save_baseline == 1 && -z $baseline ]]; then
    echo "Choose either --save-baseline or --no-baseline." >&2
    exit 2
fi
mkdir -p $root/build/perf
stamp=$(date +%Y%m%d-%H%M%S)
results=$root/build/perf/diff-$stamp.jsonl
log=$root/build/perf/diff-$stamp.log
: > $results
export TEST_RUNNER_WOOLOO_BENCH_DIFF=1 TEST_RUNNER_WOOLOO_BENCH_OUT=$results
export TEST_RUNNER_WOOLOO_BENCH_REPEAT=${WOOLOO_BENCH_REPEAT:-5}
echo "Diff engine benchmarks (Release) — log: $log"
if ! xcodebuild test -disableAutomaticPackageResolution -skipPackageUpdates -project $root/wooloo.xcodeproj -scheme wooloo -configuration Release \
        -destination 'platform=macOS' -derivedDataPath $derived ONLY_ACTIVE_ARCH=YES \
        WOOLOO_APP_BUNDLE_IDENTIFIER=dev.wooloo.diffbench \
        -only-testing:woolooTests/DiffEngineBenchmarks/testDiffEnginePerformance \
        CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= ENABLE_TESTABILITY=YES > $log 2>&1; then
    grep -E 'error:|failed' $log | head -20
    echo "Diff benchmarks failed; see $log" >&2
    exit 1
fi
python3 - "$results" <<'PY'
import json, sys
budgets = {"model": 30, "first-paint": 100, "scroll-worst-frame": 16, "resize": 50,
           "split-unwrapped-first-paint": 100, "split-unwrapped-hscroll-worst-frame": 16}
for line in open(sys.argv[1]):
    record = json.loads(line)
    name = record.get("name")
    if name:
        median = record["median_ms"]
        limit = budgets.get(name)
        verdict = "" if limit is None else ("  ok" if median <= limit else f"  OVER the {limit} ms budget")
        print(f"{name:20s} median {median:8.2f} ms  min {record['min_ms']:8.2f}  max {record['max_ms']:8.2f}{verdict}")
PY
if [[ $save_baseline == 1 ]]; then
    cp $results $baseline
    echo "Saved baseline: $baseline"
fi
echo "Results: $results"
