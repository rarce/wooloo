#!/bin/bash
# Build the pinned Crew engine into the supplied output directory.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
out=${1:?usage: build-crew.sh OUTPUT_DIRECTORY}
revision=ea241982b9bc5c5d28b1a5c37f908d543208bfd0
mkdir -p "$out"
out=$(cd "$out" && pwd)
src=$(mktemp -d)
src=$(cd "$src" && pwd -P)
trap 'rm -rf "$src"' EXIT
git -C "$src" init -q
git -C "$src" fetch --quiet --depth=1 "${CREW_SOURCE_REPOSITORY:-https://github.com/rarce/herdr-crew.git}" "$revision"
git -C "$src" checkout -q --detach FETCH_HEAD
cmp "$root/Vendor/herdr-crew/LICENSE" "$src/LICENSE"
git -C "$src" apply "$root/Vendor/herdr-crew/wooloo-v1.patch"
cp "$root/Vendor/herdr-crew/"wooloo{,_edit,_messaging,_skill}.rs "$src/src/"
cp "$root/Vendor/herdr-crew/skills/wooloo-crew/SKILL.md" "$src/src/wooloo-crew-SKILL.md"
if [[ ${2:-} == --test ]]; then
    cargo test --locked --manifest-path "$src/Cargo.toml"
fi
build_helper() {
    if [[ -n ${ARCHS:-} ]]; then
        slices=()
        for arch in $ARCHS; do
            case "$arch" in
                arm64) target=aarch64-apple-darwin ;;
                x86_64) target=x86_64-apple-darwin ;;
                *) echo "Unsupported macOS architecture: $arch" >&2; exit 1 ;;
            esac
            cargo build --manifest-path "$src/Cargo.toml" --release --locked --bin herdr-crew --target "$target" --target-dir "$src/target"
            slices+=("$src/target/$target/release/herdr-crew")
        done
        lipo -create "${slices[@]}" -output "$src/herdr-crew"
        codesign --force --sign - "$src/herdr-crew"
        install -m 755 "$src/herdr-crew" "$1"
        return 0
    fi
    cargo build --manifest-path "$src/Cargo.toml" --release --locked --bin herdr-crew --target-dir "$src/target"
    install -m 755 "$src/target/release/herdr-crew" "$1"
}
build_helper "$out/herdr-crew"

# The interactive wizard and recovery prompts come from the unmodified release.
up_revision=fb140e1e8314dd96f0d67a2826d90078ff5461e2
git -C "$src" fetch --quiet --depth=1 "${CREW_SOURCE_REPOSITORY:-https://github.com/rarce/herdr-crew.git}" "$up_revision"
git -C "$src" checkout -q -f --detach FETCH_HEAD
cmp "$root/Vendor/herdr-crew/LICENSE" "$src/LICENSE"
build_helper "$out/herdr-crew-up"
