## Why

Phase 12 of the native Crew epic (#326, issue #339). The built-in engine became the default after the live check (#334, #378); the herdr-crew helper, its Cargo build and the engine setting only add build time, packaging and a second code path.

## What Changes

- Stop building and bundling `herdr-crew` and `herdr-crew-up`: remove `scripts/build-crew.sh`, the Xcode "Build Crew" phase and the sources in `Vendor/herdr-crew`, keeping its MIT `LICENSE`.
- Remove the Crew engine setting and every helper path: the JSON protocol call, Bring Up in Terminal…, the helper's setup assistant in a terminal.
- A crew wooloo can't edit (other agents, trees, wiki memory) stays read only and points to the herdr-crew command-line tool, installed separately; wooloo no longer starts it.
- Update signing, the release workflow and the package check; the notices list herdr-crew as "ported to Swift".
- Keep the helper copies earlier versions installed in Application Support.

## Capabilities

### Modified Capabilities

- `crew-panels`

## Impact

The app no longer needs Cargo to build. People who chose the helper engine get the built-in one. Crews of other agents need the separately installed herdr-crew.
