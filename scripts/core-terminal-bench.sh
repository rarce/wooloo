#!/bin/zsh
# Runs the Core terminal pipeline benchmarks (woolooTests/CoreTerminalBenchmarks) in an
# optimized build, saves their results under build/perf and compares them with
# docs/perf/core-bench-baseline.jsonl when it exists.
#
#   scripts/core-terminal-bench.sh                 # run and compare with the baseline
#   scripts/core-terminal-bench.sh --save-baseline # run and make these results the baseline
#
# WOOLOO_BENCH_COLS, _ROWS, _FRAMES and _REPEAT change the workload size (200×60, 240, 3).
set -euo pipefail

root=${0:A:h:h}
derived=${WOOLOO_DERIVED_DATA:-$root/build/DerivedData}
out_dir=$root/build/perf
baseline=$root/docs/perf/core-bench-baseline.jsonl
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

mkdir -p $out_dir
stamp=$(date +%Y%m%d-%H%M%S)
log=$out_dir/core-bench-$stamp.log
results=$out_dir/core-bench-$stamp.jsonl

# The load average marks runs that shared the machine with builds or other heavy work.
python3 $root/scripts/perf_support.py $root woolooTests/SurfaceFixtures.swift woolooTests/CoreTerminalBenchmarks.swift woolooTests/TerminalRenderHarness.swift > $results
export TEST_RUNNER_WOOLOO_BENCH=1 TEST_RUNNER_WOOLOO_BENCH_OUT=$results
for name in COLS ROWS FRAMES REPEAT; do
    value=${(P)${:-WOOLOO_BENCH_$name}:-}
    [[ -n $value ]] && export TEST_RUNNER_WOOLOO_BENCH_$name=$value
done

echo "Building and running Core benchmarks (Release) — log: $log"
if ! xcodebuild test -disableAutomaticPackageResolution -skipPackageUpdates -project $root/wooloo.xcodeproj -scheme wooloo -configuration Release \
        -destination 'platform=macOS,arch=arm64' -derivedDataPath $derived ONLY_ACTIVE_ARCH=YES \
        -only-testing:woolooTests/CoreTerminalBenchmarks \
        CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= ENABLE_TESTABILITY=YES \
        > $log 2>&1; then
    grep -E "error:|failed" $log | head -20
    echo "Benchmarks failed; see $log" >&2
    exit 1
fi

echo "{\"load_after\":\"$(sysctl -n vm.loadavg | tr -d '{}' | awk '{print $1}')\"}" >> $results

python3 $root/scripts/perf_support.py $root woolooTests/SurfaceFixtures.swift woolooTests/CoreTerminalBenchmarks.swift woolooTests/TerminalRenderHarness.swift --verify $results

if [[ $save_baseline == 1 ]]; then
    mkdir -p ${baseline:h}
    python3 $root/scripts/terminal-perf.py core-bench $results
    cp $results $baseline
    echo "Saved baseline: $baseline"
elif [[ -f $baseline ]]; then
    python3 $root/scripts/terminal-perf.py core-bench $results --baseline $baseline
else
    python3 $root/scripts/terminal-perf.py core-bench $results
fi
echo "Results: $results"
