# Wooloo Crew engine

Build the helper with `scripts/build-crew.sh /path/to/output`. Add `--test` as a second argument to run the Rust suite against the patched sources. The script fetches the exact upstream revision, applies the local core adapter changes and compiles with its Cargo.lock. For an offline checkout set `CREW_SOURCE_REPOSITORY` to a local clone containing that commit.

The local changes live on the Wooloo feature branch so that integration can be tested before the combined release. Xcode builds the helper for the architectures selected by Xcode and includes it in Contents/Helpers. Building requires Cargo. Release packaging and skill installation are tracked in #215 and #214 respectively.

## Protocol

The Space controller calls `CoreSessionBackend.crew(_:root:space:helper:)`. The helper reads a single v1 JSON request on stdin with the command `wooloo-v1`. A successful reply on stdout contains the canonical root, crew identity, supported flag, declared roles, per-role actions, warnings and observed terminal instances. Execution errors exit with a diagnostic on stderr. A failed start may already have created terminals. Inspect or plan again before retrying.

Inspection reads the manifest. A preview receives terminal records from the already-open connection, so an unavailable endpoint fails in Swift without invoking hc. Start takes the project lock, reads the current configuration and live core state, and reuses the Rust planner. The core document records the crew-to-Space association before the first terminal is launched. The layout gives an explicit user move precedence over automatic placement.

The client supports local core connections and the engine starts Claude roles with JSON memory. Smoke-test using a disposable Git repository and unique HC_SESSION per server.

In a local core Space, open **Manage Crew…** from the Space menu. Create a manifest or select a role to edit its name, instructions, order or board-writer assignment. Save, then preview the startup plan before starting or recovering terminals. Linked worktrees share the main checkout’s manifest. Tree, wiki and Codex crews open for inspection.

Open **Crew Board…** from a local Space menu to read tasks, pending decisions and recent activity. The read-only `board` operation resolves the main checkout and validates the configured JSON file, including its writer, without contacting a core. The sheet watches the manifest and board directories and refreshes after atomic replacement. Invalid updates leave the last valid reading visible with its read time. The Core terminals section queries the selected local connection independently.

## Agent-to-agent messages

Wooloo launches each Claude conversation with a native name formed from the role and conversation UUID. From a bound role terminal, the helper printed in its generated prompt accepts `--root /absolute/project wooloo-peer ROLE`. A `ready` JSON reply identifies the core, sender, recipient checkout, native name, conversation and terminal token. Match that native name and checkout to one local ListAgents entry and send to its listed address. Ask the peer to acknowledge assignments.

When the native channel is confirmed unavailable before submission, pass the message on stdin to the same helper with `--root /absolute/project wooloo-send ROLE TOKEN`. A missing tool can also be a permission restriction. Stop on a refusal, held request, ambiguous identity or unresolved permission. The helper reports `submitted` with a message ID when core accepts the frame. On `uncertain`, verify receipt before repeating via either transport. Identical recent submissions to the same instance are suppressed.

Role terminals created by an earlier Wooloo build need to be recreated to acquire the sender binding and native session name.
