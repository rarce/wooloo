# Configure and run a crew in wooloo

Open **AGENTS → Crew** in a Space connected to a local herdr-core session. Choose **Set up crew… → Open setup assistant…** in a Space that has no crew yet. wooloo opens the bundled `herdr-crew up` in a terminal in that Space. Choose a workflow, agent and model profile, review the configuration, and confirm to save and start. With a saved manifest, **Manage Crew… → Start Crew…** shows the startup plan and starts it from wooloo (Claude roles with JSON memory). **Bring Up in Terminal…** runs `herdr-crew up`, with its recovery options, in a tab in the Space; it is the only way to start a crew wooloo can’t start itself. The selected agent needs its normal installation, authentication and hooks.

The role list displays the manifest’s roles, board writer and native tree workers. Select a role to read its instructions, checkout and configured model. In **Crew Board**, **Compact** shows reported tasks and decisions. **Detailed** adds next steps, notes, recent activity and observed core terminals.

### Where a crew's terminals show

A new crew's terminals go to the Space you start it from, in wooloo and in the official Herdr app. Each carries `crew.project`, which identifies the crew, and `herdr.space`, which says where it is. While a crew has terminals running, new roles join the oldest one; with shared Spaces, moving that one to another Space moves the crew there, and you manage it from that Space. Moving a Claude role to another Space updates its `herdr.space`; a Codex role keeps its labels, which its hooks depend on. With shared Spaces, a Codex role, or any role of an older crew, can’t be moved to Unfiled, since the official app would take it back.

A crew started by an earlier wooloo build keeps its labels, so it goes on working and the official app shows it in a Space of its own. It moves to your Space after you close all its role terminals and start it again.

With Spaces that wooloo keeps to itself (not shared with the official app), and from Unfiled, the official app may show the crew's roles in a Space of their own if it also runs on that core.

### Configure Claude roles manually

For a Claude crew with JSON memory, wooloo also provides a native role editor and startup preview.

1. Enable herdr-core connections in Settings and connect to a local core. Open a Space whose terminal is in the project checkout.
2. In the left sidebar, choose **AGENTS → Crew**. Choose **Set up crew…** for a new crew or **Manage crew…** for an existing one. For a new crew choose **Define roles manually…**. Add a coordinator and reviewer, and select the role that writes the board. Save the definitions in `.herdr/crew.toml`.
3. Choose **Crew Skill…** to review and install `/wooloo-crew`. wooloo keeps the skill in the main checkout. On launch, linked-worktree roles receive that checkout as an additional working directory. If the project has customized the skill, review the diff before replacing it.
4. Choose **Start Crew…**, review the team plan, which says what each role will do (starts in a new terminal, already running), then choose **Start N Roles**. The sheet closes and the start goes on in the Crew tab, which shows the roles being started, how many are up and a **Cancel** that stops the helper; roles already started keep running, and starting again recovers the rest. When it ends, the Crew tab says what happened and VoiceOver announces it. A crew belongs to one Space: from another Space the sheet names the owner and offers **Go to Space** instead of starting. Open each role terminal and complete any Claude sign-in, trust or permission prompts. Ask the coordinator to assign a specific review, collect the reviewer's evidence and record the result on the board. The **Crew** tab of the left sidebar is the crew’s status. Pending decisions come first, under **Needs you**; each opens the board writer’s terminal, where the answer goes, or the board when that terminal isn’t running. Each role has the same status mark as the Agents list, taken from its terminal as Herdr reports it, and the board’s current task; a role with no terminal shows a faint mark and “Not running · board: …” with what the board declares, which never counts as needing you. Roles that need you come first. When the board can’t be read the tab says so, with **Retry** and **Open Board…**, and keeps the last read it has, dated. Click a role to open its terminal; **Edit …** is in its context menu, and **Open Crew Board…** in the **⋯** menu shows all decisions, upcoming tasks and recent activity. The **Crew** tab itself shows the number of pending decisions, and the **Needs you** link under the list still jumps to the first agent waiting for you. The Explorer sidebar no longer has a CREW STATUS section.
5. Close and reopen wooloo, reconnect to the same core and return to the Space. Preview again to see which roles are running or need recovery. The board writer maintains the JSON file configured in the manifest. After uncertain message delivery, check for acknowledgment before retrying.

The installed app carries the Crew MIT license at `Contents/Resources/Licenses/herdr-crew/LICENSE`. The signed helper lives at `Contents/Helpers/herdr-crew`. wooloo keeps a versioned executable in Application Support for role terminals that outlive the app.

[View the crew roster and task summary](images/crew/crew-panels.png)
