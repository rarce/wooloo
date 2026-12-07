# Tasks

## 1. Dedicated Herdr connection
- [x] 1.1 Give the remote API and client bridges and the herdr-core stream their own compressed ControlMaster (`h-%C`), separate from the file and Git master.
- [x] 1.2 Update the argument tests for the new control path and compression.

## 2. Reusable request channels
- [x] 2.1 Add the remote request loop script: discover Herdr once, print a ready banner, run one `remote-api-bridge` per request line, and print a JSON error line when the bridge prints nothing.
- [x] 2.2 Add a pool of up to two lazily started request channels to `HerdrRemoteBridge`, with a ready wait, a 10 s answer deadline and replacement of a failed channel.
- [x] 2.3 Route API connections: peek at the first line; `events.subscribe`, a line that does not arrive in time and oversized requests keep a dedicated channel; others take an idle pooled channel, or fall back to a dedicated one when none is idle or it fails before the write.
- [x] 2.4 Stop pooled channels, idle or busy, when the bridge stops.

## 3. Tests
- [x] 3.1 Bridge tests with a fake SSH: sequential requests reuse one channel, concurrent requests fall back, Herdr error answers pass unchanged, and a channel that dies after the write is not resent and is replaced.
- [x] 3.2 Make the store's fake remote Herdr keep reading after its input ends, as the real `remote-api-bridge` does, and keep the store's remote tests passing.
- [x] 3.3 Run the bridge, store, core and full unit suites.

## 4. Verification
- [ ] 4.1 Measure against an SSH host (erp-dev) in wooloo-dev: request time before and after, and terminal responsiveness compared with Herdr in Ghostty.
