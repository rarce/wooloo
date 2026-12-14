# Board goldens captured once from the pinned herdr-crew sources

`scripts/crew-fixtures.py` records what the helper does through `wooloo-v1`. Two things of the
board code are not reachable that way, so they were captured once from the same sources
(herdr-crew `ea241982`, with the locked `serde_json 1.0.154` and `jiff 0.2.38`) by a throwaway
Rust test placed in `src/board/schema.rs` of the patched checkout. `--check` does not regenerate
them; regenerate them by the same means when the pinned revision changes.

- `<name>.toml`, `<name>.schema.json`, `<name>.seed.json`: `schema::generate(&config)` and
  `schema::seed(&config, "{TIME}")` for each manifest. `wooloo-v1 start` refuses tree and
  worktree crews, so only `base` and `inline` also have a `start` golden
  (`Crew/start/files-end`, `Crew/start-inline/files-end`), which these files must equal.
- `fuzz.json`: `[kind, base64 input, "ok:<output>" | "err:<message>"]`. For `json`, the input is
  parsed by `serde_json::from_slice::<Value>` and printed with `Value`'s `Display` (or the error's);
  for `ts`, `str::parse::<jiff::Timestamp>` and its `Display` (an empty message is a rejection).
  The inputs are seeded mutations of valid documents, numbers and timestamps.
