#!/usr/bin/env python3
"""Writes Vendor/herdr-crew/NOTICES.txt: the licenses of the crates built into the Crew helper.

    scripts/crew-notices.py <herdr-crew checkout>

The checkout must be at the revision scripts/build-crew.sh pins. Uses the crate
selection and license matching of scripts/herdr-notices.py (normal and build
dependencies for both Apple targets, from Cargo.lock). Run
scripts/third-party-notices.py afterwards.
"""

import importlib.util
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OUTPUT = ROOT / "Vendor/herdr-crew/NOTICES.txt"

spec = importlib.util.spec_from_file_location("herdr_notices", ROOT / "scripts/herdr-notices.py")
notices = importlib.util.module_from_spec(spec)
spec.loader.exec_module(notices)


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    checkout = Path(sys.argv[1]).resolve()
    subprocess.run(["cargo", "fetch", "--locked", "--quiet"], cwd=checkout, check=True)
    groups, missing = {}, []
    for package in notices.crates(checkout):
        label = f"{package['name']} {package['version']} ({package['license']})"
        texts = notices.crate_texts(package)
        if texts is None:
            missing.append(label)
        else:
            groups.setdefault("\n\n".join(texts), []).append(label)
    if missing:
        sys.exit("No license file for the chosen license of:\n  " + "\n  ".join(missing))
    out = ["The Crew helper is built from herdr-crew's source with the Rust crates below,\n",
           "under their own licenses.\n"]
    for text, labels in sorted(groups.items(), key=lambda g: g[1][0].lower()):
        out += [notices.rule("Rust crates: " + ", ".join(labels).replace(", ", "\n             "), "-"), text + "\n"]
    OUTPUT.write_text("".join(out))
    print(f"Wrote {OUTPUT.relative_to(ROOT)}: {sum(map(len, groups.values()))} crates, {len(groups)} license texts")


if __name__ == "__main__":
    main()
