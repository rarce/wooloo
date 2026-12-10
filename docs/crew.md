# Run a Claude crew in Wooloo

Use a local Git checkout, a local herdr-core session and an authenticated Claude Code CLI. Wooloo bundles the Crew helper and its project skill. The agent terminals must be able to launch Claude from their login shell.

1. Enable herdr-core connections in Settings and connect to a local core. Open a Space whose terminal is in the project checkout.
2. In the left sidebar, choose **AGENTS → Crew**. Choose **Set up crew…** for a new crew or **Manage crew…** for an existing one. Add a coordinator and reviewer, and select the role that writes the board. Save the definitions in `.herdr/crew.toml`.
3. Choose **Crew Skill…** to review and install `/wooloo-crew`. Wooloo keeps the skill in the main checkout. On launch, linked-worktree roles receive that checkout as an additional working directory. If the project has customized the skill, review the diff before replacing it.
4. Choose **Preview startup…**, review the team plan, then choose **Start or Recover**. Open each role terminal and complete any Claude sign-in, trust or permission prompts. Ask the coordinator to assign a specific review, collect the reviewer's evidence and record the result on the board. In **CREW STATUS**, between Explorer and GitHub, read the first urgent decision and the current task for each of the first three roles. Select the decision or the **Open crew board** control in the header to review all decisions, upcoming tasks and recent activity. The collapsed header shows the urgent decision count.
5. Close and reopen Wooloo, reconnect to the same core and return to the Space. Preview again to see which roles are running or need recovery. The board writer maintains the JSON file configured in the manifest. After uncertain message delivery, check for acknowledgment before retrying.

The installed app carries the Crew MIT license at `Contents/Resources/Licenses/herdr-crew/LICENSE`. The signed helper lives at `Contents/Helpers/herdr-crew`. Wooloo keeps a versioned executable in Application Support for role terminals that outlive the app.

[View the crew roster and task summary](images/crew/crew-panels.png)
