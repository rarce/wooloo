#!/bin/zsh
# Compare the affected release with the working tree. Columns: iteration, live blocks, live bytes.
set -euo pipefail
root=${0:A:h:h}
fixture=$root/scripts/rpc-memory
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
base=${1:-v0.3.32}
for name in CoreConnection CoreProtocol; do
    git -C "$root" show "${base}:wooloo/$name.swift" > "$scratch/$name.swift"
done
for variant in control candidate; do
    source_dir=$root/wooloo
    if [[ $variant == control ]]; then source_dir=$scratch; fi
    swiftc -O -module-cache-path "$scratch/cache" "$fixture/main.swift" \
        "$source_dir/CoreConnection.swift" "$source_dir/CoreProtocol.swift" -o "$scratch/$variant"
done
for run in 1 2 3; do
    for variant in control candidate; do
        echo "$variant $run"
        "$scratch/$variant" "$fixture/server.py" "$variant"
    done
done
