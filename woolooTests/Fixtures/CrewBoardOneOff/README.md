# Board goldens captured once from the pinned herdr-crew sources

`scripts/crew-fixtures.py` records what the helper does through `wooloo-v1`. Two things of the
board code are not reachable that way, so they were captured once from the same sources
(herdr-crew `ea241982b9bc5c5d28b1a5c37f908d543208bfd0`, with the locked `serde_json 1.0.154` and `jiff 0.2.38`) by a throwaway
Rust test placed in `src/board/schema.rs` of the patched checkout. `--check` does not regenerate
them. wooloo no longer builds the helper (#339), so these are a frozen record of the revision
the Swift port follows; a test in `scripts/tests/test_crew_fixtures.py` checks that the revision
named here is the one `scripts/third-party-notices.py` credits.

- `<name>.toml`, `<name>.schema.json`, `<name>.seed.json`: `schema::generate(&config)` and
  `schema::seed(&config, "{TIME}")` for each manifest. `wooloo-v1 start` refuses tree and
  worktree crews, so only `base` and `inline` also have a `start` golden
  (`Crew/start/files-end`, `Crew/start-inline/files-end`), which these files must equal.
- `fuzz.json`: `[kind, base64 input, "ok:<output>" | "err:<message>"]`. For `json`, the input is
  parsed by `serde_json::from_slice::<Value>` and printed with `Value`'s `Display` (or the error's);
  for `ts`, `str::parse::<jiff::Timestamp>` and its `Display` (an empty message is a rejection).
  The inputs are seeded mutations of valid documents, numbers and timestamps.
- `memory-dirs.json`: `[canonical project root, "/base/<slug>-<hash>"]`, the directory name
  `memory::resolve` gives a wiki crew's operational memory.
