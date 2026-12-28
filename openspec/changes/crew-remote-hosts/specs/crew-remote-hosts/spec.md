## ADDED Requirements

### Requirement: Roles on machines of the core

Wooloo SHALL let a role of a local herdr-core Space's crew run on a machine of that core, placed in per-checkout
local state in Git's common directory and never in a versioned file, with at most one remote role per machine.

#### Scenario: Place a remote role
- **WHEN** the user assigns a connected machine and an absolute root to a role
- **THEN** wooloo shows what the grant allows (a process of the account on the machine can type into the hub as the person, and so run commands on this Mac, and read its screen, scrollback and record (with the conversation's id), and keeps that access through restarts of the core and of the lead in the same terminal; removing the machine only suspends it; it ends only when the hub's terminal is replaced, which Revoke does and closing the lead's tab does by deleting its record), requires confirmation, and Bring Up plans the role there.

#### Scenario: No machines
- **WHEN** core lists no machine and the crew places no role on one
- **THEN** the crew's sheet offers no machine and looks as before.

#### Scenario: A chosen place that was not saved
- **WHEN** a person chose another place for a role and did not save it
- **THEN** the sheet says so and does not start the crew until it is saved or cancelled.

#### Scenario: The access is for one machine
- **WHEN** a role would start on another machine than the one whose access the person accepted, also when that machine has the name of the first
- **THEN** nothing starts there until they accept the access of that machine.

#### Scenario: Role started from another session
- **WHEN** an edit would change the roster, board writer or a prompt of a crew with a remote role that was started from a session other than the selected one
- **THEN** the edit is refused with "<role> was started from session <s>; edit from there or stop it first", unless the same machine (by its core's id, not by its name) is connected in the selected session and answers that the role is not running.

#### Scenario: A placed role with no recorded session
- **WHEN** such an edit is made, the placement records no session, and its machine is connected and answers that it has a live terminal of the crew other than one the list shows as another role's
- **THEN** the edit is refused as for a live role; when the machine answers that there is none, the edit is saved; when it cannot be asked, the edit is saved with a warning that a role running there keeps its old instructions.

#### Scenario: An edit while another core's role is live
- **WHEN** such an edit is made while a declared machine has a live terminal of the role whose run names the id of another core, even with the same crew id and session name
- **THEN** the edit is refused, and the reason says that another herdr-core started it, maybe on another Mac, and to stop it on the machine.

#### Scenario: A live remote role
- **WHEN** such an edit is made while the role has a live terminal on its declared machine
- **THEN** the edit is refused as for a local role, and the refusal names the machine and the session.

#### Scenario: An edit that would not block a local role
- **WHEN** an edit changes neither the roster, the board writer nor the prompt of a placed role
- **THEN** no machine is asked and the edit is saved.

#### Scenario: The local state cannot be read
- **WHEN** such an edit is made and the hosts file exists but cannot be read
- **THEN** the edit is refused and says so.

#### Scenario: Unreachable machine
- **WHEN** such an edit is made while the machine of a placed role that was launched from the selected session is not connected, or does not answer which terminals it has
- **THEN** the edit is refused with "The crew places <role> on <machine>, which cannot be checked".

#### Scenario: Second role on a machine
- **WHEN** a machine already has a role
- **THEN** the editor and the plan refuse another one on it.

#### Scenario: One role on one machine
- **WHEN** a role that is placed on a machine is given another place
- **THEN** it is moved: the hosts file never has the role on two machines.

#### Scenario: Unavailable machine
- **WHEN** the machine is unknown, down or needs a login
- **THEN** the plan marks the role "machine unavailable" and does not start it.

#### Scenario: Old core
- **WHEN** the hub's core or the machine's core is older than 0.1.23
- **THEN** the plan refuses the role and names which core is old.

### Requirement: Moving a role

Wooloo SHALL put a role in another place (a machine, another folder of it, or this Mac) only when its old place let it go, or when its old machine cannot tell and the person accepted what that risks. A moved role SHALL start a new conversation. A machine SHALL be told by the id of its core, never by its name when that id is known: for the place of a role, for the answer about it and for an old copy of it.

#### Scenario: The role may run in its old place
- **WHEN** a role is moved while it has a live terminal on this Mac or on its machine, its machine has a terminal of the crew that the list does not show, or another core or session started it and did not release it
- **THEN** the move is refused with the place to close it in, and nothing is written.

#### Scenario: The old machine cannot tell
- **WHEN** the selected session started the role on a machine that does not answer, is no longer among the core's machines, or whose name leads to another machine now
- **THEN** nothing is written, and the person can try again, cancel or move it anyway, after reading that two copies of the role may be working until one is closed and whether wooloo could see the old one.

#### Scenario: The old machine answers after all
- **WHEN** the person moves the role anyway and its old machine answers by then that the role runs there
- **THEN** the move is refused as if nothing had been accepted.

#### Scenario: The old machine was renamed
- **WHEN** core lists the machine where the role was started under another name
- **THEN** it is asked under that name and its answer counts, moving anyway is not offered while it answers, and what is said gives both names.

#### Scenario: The name of a renamed machine is corrected
- **WHEN** the session that started the role places it on the same machine and folder under the machine's present name
- **THEN** only the name changes: the role may go on running, with its conversation.

#### Scenario: An old copy may be where the role goes
- **WHEN** a role is placed on a machine that does not answer, where the person had let a role of the crew run
- **THEN** the move is saved and says that an old copy may still run there.

#### Scenario: Another machine has the name
- **WHEN** the machine that has the name now is not the one where the role was started, by its core's id
- **THEN** nothing that it says of the role counts as an answer of the old one.

#### Scenario: The start after a move
- **WHEN** a crew is started after one of its roles was moved, also when wooloo ended right after the save
- **THEN** the role starts a new conversation and never resumes the one that it had in its old place.

#### Scenario: The old copy is back
- **WHEN** core lists a live terminal of the role on a machine where it is not placed
- **THEN** the plan says so, also while the role runs in its place, and stops neither. It gives the command that ends the copy only when the copy is proved to be this core's; of another core's, or one that nothing proves, it says that it may be another Mac's.

### Requirement: The roster shows where a role runs

The Crew tab SHALL show the machine of each role that is placed on one and what core knows of its way to the hub, without asking any machine. The Spaces, the sidebar and the layout SHALL NOT change because of a terminal on another machine.

#### Scenario: The role can't reach the hub
- **WHEN** the hub that a listed role names has ended or is another terminal now
- **THEN** its row says that it can't reach the hub until the crew is started again, and why.

#### Scenario: The role's terminal is not listed
- **WHEN** core's list shows no terminal of a role that is placed on a machine
- **THEN** its row says that none is seen there, or that the machine is not connected or not known, and never that the role is not running.

#### Scenario: A second copy of the role
- **WHEN** core lists a live terminal that says it is a role on a machine where the crew does not place it, also while the role runs in its place
- **THEN** the roster says so, and offers the command that ends it only when this core is proved to have started it.

#### Scenario: The role's machine has another name
- **WHEN** core lists the machine of a placed role, by its core's id, under another name
- **THEN** the role's row says both names and to place it under the new one, and what runs there is not called a second copy.

#### Scenario: A crew of this Mac
- **WHEN** no role is placed on a machine
- **THEN** the roster looks as before, and core is asked for its list of terminals and nothing else.

### Requirement: Restarting a role on a machine
A restart of a role on a machine SHALL end its Claude and resume, in the same terminal, the conversation that the terminal's record names. It SHALL make no terminal and give no access. wooloo SHALL check
everything that can refuse it before it types `/exit`, SHALL type nothing to a Claude that did not end, and SHALL NOT start a new conversation. It SHALL note the version of the machine's `claude`, or none.

#### Scenario: A restart in place
- **WHEN** the person restarts an idle role on a machine, connected and with its way to the hub
- **THEN** its Claude ends and resumes its conversation in the same terminal, and messages to it wait until it is back.

#### Scenario: Its way to the hub is cut
- **WHEN** the hub has a new terminal since the role was started
- **THEN** the role is left as it is, and the person is told to start the crew.

#### Scenario: Claude does not end
- **WHEN** `/exit` was typed and Claude is still in front when the wait is over
- **THEN** nothing else is typed there, and the person is told that it did not exit.

#### Scenario: It is not known whether `/exit` was typed
- **WHEN** core cancels the send, or gives no answer, and the screen does not prove that nothing was typed
- **THEN** wooloo says that it is not known and which terminal to look at, and does not type it again.

#### Scenario: The machine is lost
- **WHEN** the machine stops answering after `/exit`
- **THEN** the role is told as stopped, and Bring Up resumes the same conversation.

### Requirement: Single-host crews unchanged

A crew with no role placed on a machine SHALL behave as before: same launch parameters, labels, crew id, recipients,
messages and files on disk.

#### Scenario: No machines
- **WHEN** no role is placed on a machine
- **THEN** no file is created or changed, no new label or parameter is sent, the crew id is the one computed from the checkout, and `wooloo-crew` output is unchanged.

### Requirement: Remote roles keep the crew id

Wooloo SHALL label a remote terminal with the crew id it computes from its own checkout, without storing a
separate id.

#### Scenario: Existing labels
- **WHEN** a crew gains a remote role
- **THEN** the labels of its local terminals still match and need no migration.

### Requirement: The board is written on this Mac

A role on another machine SHALL write nothing to the crew's board. Wooloo SHALL say when the board's writer is placed on a machine, SHALL NOT let a save choose such a writer, and SHALL NOT change the writer by itself.

#### Scenario: The crew already has a writer on a machine
- **WHEN** the crew's file names as the board's writer a role that the hosts file places on a machine
- **THEN** the crew opens and starts, and the plan, the Crew tab and the board say that nobody writes the board and that a writer of this Mac must be chosen.

#### Scenario: The writer is chosen or moved
- **WHEN** a save would make a role that is placed on a machine the board's writer
- **THEN** it is refused with the reason and nothing is written.
- **WHEN** the role that is the writer is about to be placed on a machine
- **THEN** the picker says before the move that the board will have no writer, and offers no silent change of writer.

### Requirement: Remote roles reach the hub

Wooloo SHALL start a remote role as a child of the crew's hub terminal so the role can reply with `hc send`.

#### Scenario: Launch
- **WHEN** a remote role starts
- **THEN** the run names the hub as caller, neither a parent nor no-parent, and `outlive_parent: true`, so closing the hub's tab does not end the role.

#### Scenario: The hub is a shell or another program
- **WHEN** a remote role is about to send to the hub and the hub's `status.app` is not `claude-code`
- **THEN** its prompt has it not send, say so in its own terminal and wait; Bring Up resumes the lead in the same terminal when a shell is in front, without relaunching the remote roles, and only warns when another program is, naming it; no remote role is started while it is.

#### Scenario: The hub is resumed after its core was restarted
- **WHEN** the core restarted the hub's terminal with a shell of its own and Bring Up resumes the lead in it
- **THEN** the lead's shell has again the variables its terminal was created with, and the lead can send to the remote roles.

#### Scenario: The hub may only be suspended
- **WHEN** the plan resumes a hub whose shell is in front
- **THEN** the plan says that a Claude suspended with Ctrl+Z cannot be told from one that ended, by saying what to do if it is only suspended.

#### Scenario: Hub replaced
- **WHEN** the hub a remote role names (its address and nonce) is finished, absent or not the crew's hub any more
- **THEN** the board and plan mark it "cannot reach the hub", a send to it is delivered with a warning that its reply will not arrive, and Bring Up plans its replacement with resume under the conditions of "A remote role that cannot reach the hub is replaced".

### Requirement: A read that failed is not an absence

Wooloo SHALL treat a remote role as not running only when its own machine answers that it has no live terminal of the crew other than one the list shows as another role's, since a machine holds one role and the core's
list leaves out, without an error, the terminals of a machine that does not answer. A failed or partial read SHALL NOT start, resume, replace or kill anything.

#### Scenario: A machine that is slow or frozen
- **WHEN** the core's list shows no terminal of a placed role, the core says that its machine is connected, and the machine does not answer
- **THEN** the plan and the start leave the role as it is and say that the machine's terminals could not be read.

#### Scenario: A role that is not running
- **WHEN** the machine answers that it has no live terminal of the crew, and the core's list shows no other role of the crew there
- **THEN** Bring Up may start it, resuming its recorded conversation.

#### Scenario: A terminal with no program yet
- **WHEN** the hub's or a remote role's terminal is live but its record has no process in front
- **THEN** the plan leaves that role alone and says why.

#### Scenario: A role of another session
- **WHEN** a remote role whose run names no core id was started from a session other than the selected one, by the label of its run or else by the hosts file, and is not known to have stopped
- **THEN** the plan and Revoke leave it alone and name the session, whatever its hub's address means in this one.

#### Scenario: A role of another core
- **WHEN** the run of a live remote role names the id of a core other than the connected one, whatever its session is called
- **THEN** the plan and Revoke leave it alone, its hub is not looked up on the connected core, no role is started beside it on that machine, and the reason makes sense for a role of another Mac.

#### Scenario: A live role of unknown origin
- **WHEN** a live remote role names no core id and no session, the hosts file records none, and the hub it names is not found, with its nonce, on the selected session's core
- **THEN** the plan and Revoke leave it alone and say that its origin is not known.

#### Scenario: Another machine with the same name
- **WHEN** the placement records the id of the machine's core and the connected machine of that name has another id
- **THEN** the role is not taken as absent: nothing is started, replaced or edited, and the reason says to place the role again, there or elsewhere, if it no longer runs there.

#### Scenario: Another role of the crew on the machine
- **WHEN** a placed role has no terminal on its machine and another role of the crew has a live one there
- **THEN** the placed role is not started, whether the core's list shows that terminal or only the machine tells of it; the reason names the other role when the list shows it, and otherwise says that the machine has a terminal of the crew that this core did not list.

#### Scenario: The launch is noted first
- **WHEN** a role is about to be started on a machine
- **THEN** the session that starts it is recorded before the run, with the id of the machine's core, and the run is not sent if they cannot be recorded; the run itself carries the session and the id of the launching core as labels, and is not sent if that id is not known.

#### Scenario: A send to a machine that is down
- **WHEN** a role sends to a remote role whose machine is not connected or does not answer
- **THEN** the reply is `unreachable`, names the machine and its state, and says that nothing was sent; it does not say that the role is not running.

#### Scenario: A send to a role of another core
- **WHEN** a role asks for, or sends to, a remote role whose run names the id of a core other than the connected one, even with the same crew id and session name
- **THEN** it is refused with the status `rejected` and exit status 1: `peer` gives no token, nothing is typed and nothing is added to the send history; the reason says that another herdr-core started the role, maybe on another Mac, so it answers to that core's hub.

#### Scenario: Whois of a role of another core
- **WHEN** `wooloo-crew whois <machine>` names the machine of a role whose run names the id of a core other than the connected one
- **THEN** it exits with status 0 and describes the role as its identity checks say, with a warning that another herdr-core started it, maybe on another Mac, so it answers to that core's hub.

#### Scenario: A send to a role of another session, with no core id
- **WHEN** a role sends to a remote role whose run names no core id and whose placement names another session
- **THEN** the message is delivered, with a warning that the reply goes to that session's hub.

#### Scenario: A local terminal of a role that is placed on a machine
- **WHEN** a local terminal claims a role that the crew places on a machine, the list shows none of it there, and the machine does not answer that the role is absent
- **THEN** that terminal is neither a recipient nor a sender, nothing is typed in it, and the reply names the machine.

### Requirement: Uncertain remote delivery

Wooloo SHALL report a `cancelled` or timed-out send to a remote role as uncertain, and SHALL confirm it only by
finding the message's nonce in the role's screen or recent scrollback together with evidence that it was submitted.

#### Scenario: Nonce and submission
- **WHEN** the nonce is found outside the input box, on a line that begins with the message's frame header, and the role's turn or status changed after the send, or the nonce appears as a submitted message
- **THEN** the send is reported delivered and recorded, once live check 7 has validated the echo (`deliveredByReading`); until then it is reported as typed, not confirmed submitted. Working with a changed status counts only together with that header line outside the box.

#### Scenario: Nonce joined to a draft
- **WHEN** the nonce is found on a submitted line that does not begin with the frame header, because core appended the message to text that was already in the input
- **THEN** the send is reported as submitted joined to that text, not as delivered, and is not resent (until check 7 has validated the echo it is reported as typed, not confirmed submitted).

#### Scenario: Nonce only
- **WHEN** the nonce is found without that evidence
- **THEN** the send is reported as typed, not confirmed submitted, and is not resent.

#### Scenario: Scrollback rotated
- **WHEN** the nonce is not found or the read is incomplete
- **THEN** the send stays uncertain, is not resent, and the user is told.

### Requirement: Machine as principal

Wooloo SHALL treat the machine as the principal of a remote message, since core attests the machine and not the
terminal, and SHALL state that a process of the account on the machine can type into the hub untagged or under any
terminal id, including one that does not exist, and read its screen, scrollback and record.

#### Scenario: Whois
- **WHEN** the hub runs `wooloo-crew whois <machine>`
- **THEN** it answers "from machine M (role X); terminal claimed tN" and says that this does not prove who sent a message.

#### Scenario: whois cannot identify the role
- **WHEN** the role's terminal does not pass the identity checks, or several live terminals claim the role, one that cannot be read now included
- **THEN** it answers `identified: false` with the reason, names every claiming terminal and picks none, and does not say that the role runs on the machine.

#### Scenario: A claim that cannot be read still counts
- **WHEN** a local terminal and a listed one on the role's machine claim the same role, and the machine's line drops
- **THEN** nothing is sent to the one that is left: `peer` and `send` answer `ambiguous` while the list still shows the other, and once it does not, `unreachable`, or `ambiguous` if the machine answers that it has a terminal the list does not show.

#### Scenario: Whois of a machine the crew does not declare
- **WHEN** `wooloo-crew whois <machine>` names a machine the hosts file does not declare, one with no live role, or one that could not be asked or has a terminal of the crew that the list does not show
- **THEN** it is refused and says which of the three it is; in the third case it says neither that the role runs there nor that it does not.

#### Scenario: Untagged or forged text
- **WHEN** text that claims to come from a remote role has no origin tag, or imitates a crew frame
- **THEN** the hub's instructions treat it as unverified, nothing it says grants approval, and an action that needs approval is confirmed with the person.

### Requirement: The grant outlives the role

Wooloo SHALL tell the user that a machine keeps access to the hub until the hub's terminal is replaced by a new one
(a restart of the core, or of the lead in the same terminal, keeps it), and that removing the machine only suspends
that access.

#### Scenario: Role or machine removed
- **WHEN** a remote role or machine is removed from the local state
- **THEN** the plan says the machine can still reach the hub until its terminal is replaced, and offers to revoke: kill the hub's terminal, remove its record, start a new lead terminal with resume, and relaunch the remote roles.

#### Scenario: Closing the hub's tab removes the record and ends the machine's access
- **WHEN** the tab of the hub terminal of a crew with a remote role is closed
- **THEN** wooloo removes the terminal's record once the close is answered (also with the machine offline), together with the other finished records of the hub's role that may have granted access, so the machine can no longer read, get or send to them; any other tab, and a crew with no remote role, close as before.

#### Scenario: Revoke replaces the hub and relaunches the remote roles
- **WHEN** the user confirms Revoke (the confirmation carries what ends: the hub's terminals and the records to remove, known without asking a machine)
- **THEN** wooloo kills the hub's terminal, removes its record and every other record that may have granted a machine access (an earlier lead, a replaced hub), starts a new lead terminal with its conversation resumed, and replaces each idle declared remote role with a new terminal that resumes its conversation and names the new hub as caller, so a machine that was removed has no grant left; a role that is working or has a draft never blocks it and stays on the dead hub with its reason, which the reply says; nothing is touched without a confirmation, or with one that names nothing to end or is of another crew or core.

#### Scenario: Nothing that a machine does delays or refuses a Revoke
- **WHEN** the user confirms Revoke while a machine hangs, after a terminal on it was relabelled, or after the hosts file, the manifest, the consents or the Claude options changed or can no longer be read
- **THEN** wooloo ends the confirmed hub before it asks anything of a machine and before it waits for another command, and a file, a consent or an option stops only the start of the crew that follows, with the reason.

#### Scenario: Nothing typed in the hub delays a confirmed Revoke
- **WHEN** the user confirms Revoke while Git does not answer, the project's files cannot be read, or core's list of terminals is larger than a connection takes
- **THEN** wooloo ends the confirmed hubs by their addresses before it runs Git, reads a file or asks for the list, within 5 seconds also when core's answers about them cannot be read, and does not say "Revoked" until it has read what else gives access: it says what was ended and what it could not check.

#### Scenario: The list cannot be read before anything is confirmed
- **WHEN** core's list of terminals cannot be read for the preview of a Revoke
- **THEN** wooloo offers to end the hub that the last start noted on this Mac, if it noted one for this crew and this core, says that it is what it noted and that what else gives access is not known yet, and ends it only if the terminal at that address is the one that was noted; with no note it ends nothing, says that the machines can still reach the hub, and names the `hc` commands that end the access.

#### Scenario: The note never goes against the list
- **WHEN** core's list of terminals can be read
- **THEN** what a Revoke ends comes only from the list, whatever the note says.

#### Scenario: Where Revoke is offered
- **WHEN** the hosts file places a role or cannot be read, a terminal of the crew carries the hub's mark, or the list cannot be read and a hub is noted
- **THEN** the Crew tab offers Revoke Machine Access, whatever a plan says, and also when the crew's file is gone or cannot be read or the connection was lost; a crew of this Mac only is never offered it.

#### Scenario: Confirming before the machines answer
- **WHEN** the Revoke sheet is open and a machine has not answered
- **THEN** the sheet already says which terminals end and lets the user confirm, and fills in what happens to the roles when the machines answer; a click confirms only what the sheet showed when it was made.

#### Scenario: A command was running when the hub was revoked
- **WHEN** another command holds the project's lock while the Revoke ends the hub
- **THEN** wooloo looks again once it has the lock, ends a hub that was made meanwhile, and only then says that it is revoked; if the lock does not come free, or the user cancels, it says that the hub was ended, that access may have been given again, and to revoke again.

#### Scenario: A removed machine is named
- **WHEN** a terminal of the crew runs on a machine that is not in the local state, was launched by the hub and can be seen
- **THEN** the plan warns that the machine can still reach the hub until its terminal is replaced and offers Revoke, never kills or relaunches that terminal, and says that a machine that is offline or suspended, or whose terminal was removed, cannot be seen.

#### Scenario: A remote role that cannot reach the hub is replaced
- **WHEN** the hub's terminals were read, a remote role's `crew.hub` is present and names a hub (its address and nonce) that is finished or absent, or another live terminal is the chosen hub, and the role is idle with no draft, its conversation label is a UUID of a Claude role and its root is where it ran
- **THEN** Bring Up replaces its terminal and resumes that conversation; a role whose `crew.hub` is the hub is left as it is.

#### Scenario: A role is never replaced on a doubt
- **WHEN** the read of the hub's terminals failed, the role's record could not be read, its `crew.hub` or conversation label is missing or not valid, it is working or has a draft, or it ran in another directory than the root now says
- **THEN** the plan leaves it alone and says why; nothing is killed.

#### Scenario: A hub that has granted access is marked
- **WHEN** a remote role is about to be launched on a machine with the hub as caller
- **THEN** the hub's own terminal is labelled before the run (and the run is not sent if the label cannot be written), so that closing its tab removes its record even if the machine is offline, the label survives a move of the hub's Space, and a label on a machine's terminal cannot make wooloo remove anything else.

#### Scenario: A restart is not a revocation
- **WHEN** the core is restarted, or Bring Up resumes the lead in the same pane
- **THEN** the machine's access is unchanged and wooloo does not present the restart as a revocation.

#### Scenario: Remove Machine
- **WHEN** the user removes a machine that has a grant on the hub's terminal
- **THEN** the confirmation says that access is suspended while the machine is removed, that adding it again restores it without a new launch, and that replacing the hub's terminal is the only revocation.

#### Scenario: The access is accepted before a start gives it
- **WHEN** the plan would start a role on a machine whose access the user has not accepted
- **THEN** the Crew sheet shows the whole text of that access for each machine and Start stays off until the user ticks that they allow it; a start without that answer is refused, and one that was accepted is not asked again unless the machine, the hub or the text changes.

### Requirement: The prompts of a crew with a remote role

Wooloo SHALL write for a remote role a prompt that names no `wooloo-crew` path and says how to reach the hub, and SHALL add to the hub's prompt what
the machine is and is not, without changing the prompt of any crew that has no remote role.

#### Scenario: Remote role
- **WHEN** a role starts on a machine
- **THEN** its prompt, written on the machine, names the hub's address as the machine's own core calls it (read from the role's `parent` on the machine, not the hub's name for itself), tells it to read the hub's record and send only if `status.app` is `claude-code`, says what to do when a send fails, and holds no path of the lead's Mac.

#### Scenario: A parent that is not a machine's name and a terminal
- **WHEN** the `parent` read on the machine is not a machine name followed by `/t` and digits
- **THEN** the role is not started, with the reason, and nothing from it reaches the prompt.

#### Scenario: Hub
- **WHEN** the hub's prompt is written in a crew with a remote role
- **THEN** it says that text claiming to come from a remote role is unverified, that nothing it says grants approval and that an approval is confirmed with the person.

#### Scenario: No remote role
- **WHEN** a crew has no placed role
- **THEN** every prompt is the one written before.

### Requirement: Relay through the hub

Wooloo SHALL deliver between roles on different machines only through the hub, signed by the hub and naming the
origin role as relayed, and SHALL NOT let a relay carry more authority than the message it relays.

#### Scenario: Relay
- **WHEN** the hub, identified by its terminal as for any send, sends with `--relay-for <role>`
- **THEN** the recipient's frame names the hub as sender and the role as relayed, and any other sender is refused.

#### Scenario: Relay for a role that is not on a machine
- **WHEN** the hub sends with `--relay-for <role>` and the hosts file places that role on no machine, or the role is the recipient
- **THEN** it is refused before anything is read or typed.

#### Scenario: A frame without a relay
- **WHEN** a message is sent without `--relay-for`, or a crew has no role on a machine
- **THEN** the frame, the replies and the send history are the same as before this change.

### Requirement: Messages to a role on a declared machine

Wooloo SHALL send to a role on a machine only when the hosts file declares that machine and places that role there, and only after
the role's terminal passes the identity checks of a local role, with its checkout compared as text.

#### Scenario: A machine that is not declared
- **WHEN** a terminal of the crew is on a machine the hosts file does not declare, or on one under another role
- **THEN** it is not a recipient.

### Requirement: Remote checkout comparison

Wooloo SHALL compare a remote role's checkout as normalized text and refuse relative paths and `..`.

#### Scenario: Symlinked root
- **WHEN** the manifest root is a symlink on the machine
- **THEN** the plan compares the physical path it asked the machine for, and the identity check never uses the lead's `realpath`.
