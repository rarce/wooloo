# Wooloo Crew engine

Build the helper with `scripts/build-crew.sh /path/to/output`. Add `--test` as a second argument to run the Rust suite against the patched sources. The script fetches the exact upstream revision, applies the local core adapter changes and compiles with its Cargo.lock. For an offline checkout set `CREW_SOURCE_REPOSITORY` to a local clone containing both pinned commits. The unmodified 0.17.0 binary is packaged as `herdr-crew-up` for interactive setup and recovery. The patched binary serves the native JSON protocol, skill and startup preview.

The local changes live on the Wooloo feature branch so that integration can be tested before the combined release. Xcode builds the helper for the architectures selected by Xcode and includes it in Contents/Helpers. Building requires Cargo. Release packaging and skill installation are tracked in #215 and #214 respectively.

## Protocol

The Space controller calls `CoreSessionBackend.crew(_:root:space:helper:)`. The helper reads a single v1 JSON request on stdin with the command `wooloo-v1`. A successful reply on stdout contains the canonical root, crew identity, supported flag, declared roles, per-role actions, warnings and observed terminal instances. Execution errors exit with a diagnostic on stderr. A failed start may already have created terminals. Inspect or plan again before retrying.

Inspection reads the manifest. A preview receives terminal records from the already-open connection, so an unavailable endpoint fails in Swift without invoking hc. Start takes the project lock, reads the current configuration and live core state, and reuses the Rust planner. The core document records the crew-to-Space association before the first terminal is launched. The layout gives an explicit user move precedence over automatic placement.

A role terminal carries `crew.project=<crew>` and `herdr.space=<space>`, as upstream 0.17.0 labels it. The request's optional `appSpace` is the Herdr app's id of the Space; a new crew goes there, or without it to a space named after the crew, and a crew with live terminals stays where it is. Terminals without `crew.project`, from earlier builds, belong to the crew their `herdr.space` names. Their running helpers look no further, so wooloo never relabels them.

The client supports local core connections and the engine starts Claude roles with JSON memory. Smoke-test using a disposable Git repository and unique HC_SESSION per server.

In a local core Space, open **Manage Crew…** from the Space menu. Create a manifest or select a role to edit its name, instructions, order or board-writer assignment. Save, then preview the startup plan before starting or recovering terminals. Linked worktrees share the main checkout’s manifest. Tree, wiki and Codex crews open for inspection.

Open **Crew Board…** from a local Space menu to read tasks, pending decisions and recent activity. The read-only `board` operation resolves the main checkout and validates the configured JSON file, including its writer, without contacting a core. The sheet watches the manifest and board directories and refreshes after atomic replacement. Invalid updates leave the last valid reading visible with its read time. The Core terminals section queries the selected local connection independently.

## Agent-to-agent messages

Wooloo launches each Claude conversation with a native name formed from the role and conversation UUID. From a bound role terminal, the helper printed in its generated prompt accepts `--root /absolute/project wooloo-peer ROLE`. A `ready` JSON reply identifies the core, sender, recipient checkout, native name, conversation and terminal token. Match that native name and checkout to one local ListAgents entry and send to its listed address. Ask the peer to acknowledge assignments.

When the native channel is confirmed unavailable before submission, pass the message on stdin to the same helper with `--root /absolute/project wooloo-send ROLE TOKEN`. A missing tool can also be a permission restriction. Stop on a refusal, held request, ambiguous identity or unresolved permission. The helper reports `submitted` with a message ID when core accepts the frame. On `uncertain`, verify receipt before repeating via either transport. Identical recent submissions to the same instance are suppressed.

Role terminals created by an earlier Wooloo build need to be recreated to acquire the sender binding and native session name.

## Install the Claude skill

Open **Manage Crew… → Crew Skill…** in the local Space. Review the proposed content or line changes and choose **Install** or **Replace Reviewed Copy**. The helper writes `.claude/skills/wooloo-crew/SKILL.md` in the main checkout. If the file changed after review, reopen the comparison. Replacement retains the displaced file alongside the template as `SKILL.md.previous-<id>`. If a concurrent save differs from the reviewed text, Wooloo reports the conflict and the preserved path.

Use `/wooloo-crew` in a launched role. When the project skill exists, Wooloo passes the main checkout as a Claude `--add-dir` to linked-worktree roles on launch or recovery. This gives Claude access to the main checkout, including its project skills and the shared board. Worktrees can predate installation or be created from a commit without the skill. For an already running worktree session, relaunch Claude to pick up the additional directory. See [Claude Code skill locations](https://code.claude.com/docs/en/skills).

Each startup prompt names the role, board writer, absolute board path, main checkout and helper command. Wooloo stores the corresponding executable under Application Support by content digest so existing prompts keep working when the window closes or the app is moved or updated.
