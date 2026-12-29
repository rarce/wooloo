## Context

Measured on Linux on 2026-12-28 with herdr 0.9.5 and claude 2.1.358, in a session of its own:

- The form is on the screen before Herdr says `idle` or `done` (about 50 to 250 ms before, in four of four).
- Esc closes a form and Herdr reports nothing: same state, same `state_change_seq`.
- After an answer there is a moment (60 ms seen) with the form gone and Herdr still at `done`, before `working`.
- `/theme` ends with the very keys of a question ("enter to select · esc to cancel").
- What Claude reports by OSC 7501 does not change while the person moves through a form of several questions. Two questions
  sent in one message go from `blocked` to `blocked` with another `msg`.

## Decisions

- **D1. wooloo recognises the form.** Options weighed:
  - *Raise the bundled Herdr*: the proper way, once a stable release has PR 6349. None has. It would also not reach a Herdr
    the person installed.
  - *An override of Claude's detection manifest* (`~/.config/herdr/agent-detection/claude.toml`): it works, but the folder is
    shared by every session and client of the person's Herdr, it hides the later updates of the manifest, and it needs a
    setting, a way back and a rule to step aside. It would also have to be installed on each SSH host. A rule on the keys
    alone takes `/theme` for a question.
  - *Only for the server wooloo manages*: Herdr has one configuration folder for all sessions, so there is no such place
    without moving the server's whole configuration (`XDG_CONFIG_HOME`), which its terminals inherit. And most of the cases
    seen are in the person's own Herdr.
  - *`pane.report_agent`*: accepted, but the screen's state wins.
  - *`pane.output_matched` subscriptions*: Herdr would read every pane continuously, matches one line at a time, and does not
    say when the match ends.
- **D2. When a screen is read** (`TUIQuestionWatch`). Only of a Claude agent that Herdr calls `idle` or `done`: once per
  `state_change_seq`, once more a second later, and each second while its form is open. A form counts as closed after two
  looks without it, half a second apart, so the moment after an answer is not taken for a finished turn. `working` or
  `blocked` from Herdr ends it at once. The read is `pane.read` with source `detection`, the text Herdr's rules see, which
  does not depend on the scroll. The reads happen before the snapshot is delivered, so there is no "Done" alert first.
- **D3. Limits on the reads.** The reads hold a snapshot 1.5 s at most, in all: each read gets what is left of that time,
  and the panes left are read right after it. The ones with no read yet since their agent stopped go first, then the
  ones that waited longest, and one that got no read keeps its place: on a line with time for one read in each round, a new
  form is still found and an open one still ends, only later. A pane the server refuses waits 5 s, alone.
  When the server does not answer the round stops for 5 s, and that pane comes last in the next one. An open question stays
  open meanwhile. A server that takes more than 1.5 s for one screen is back at what Herdr says.
- **D4. The rule asks for the whole form** (`ClaudeQuestionScreen`): the keys last on the screen, a numbered option above
  them, and the "Ask" header right under a rule. A quoted form has the prompt under it; a draft has the prompt's mark in it;
  menus have no such header. When the wording changes, it stops matching and wooloo is back at what Herdr says.
- **D5. It steps aside by itself.** An agent Herdr calls `blocked` is not read. With a Herdr that has PR 6349 nothing is left
  to correct, and the code can go (`TODO.md`).
- **D6. Which question it is** (`AgentQuestion`: kind and words). herdr-core gives both. On the TUI the words are read from the
  form, whatever its width; a form of several questions gives none, since it shows another as the person moves. When Herdr
  itself reports the question, nothing is known. Two questions differ only when both say something and it is not the same.
  Their spaces don't count: Claude breaks Japanese and long paths inside a word, so a resize moves them.
- **D7. The seen question** is remembered with its words, so one asked in the same turn during a lost connection is marked.
- **D8. Only the event stream looks.** In the app the stream belongs to a store that all windows share
  (`HerdrMetadataPool`), and commands to each window's store. If a command also read screens, it could find or end a question
  that the stream then never publishes, and it would make a focus or a split wait. So a command's snapshot only applies what
  the stream's watch knows. When a look changes that, the stream reads another snapshot, whose order is later than the look:
  a window that meanwhile read one with the old answer takes it. A store that stops leaves its watch behind, so a stream
  that ends late clears nothing of the next one.
- **D9. One alert for each visit.** herdr-core's `msg` is free text, and a program may rewrite it while it waits (a
  countdown), or a second blocked child may take the first one's place. While the agent still carries the mark of the
  question before, another one gives no new sound or notice: it already says that it needs the person. Once they have looked
  at the pane, the next one alerts. The price: a second question gives no new sound when the first was answered from
  somewhere else and nobody looked at the pane here. A window that gets the keyboard back with the pane in view counts as a
  look, or a mark from while Settings had it would outlive the visit.

## Risks

- A window of up to about 1.5 s in which a closed form still shows "needs you".
- On a slow SSH line a snapshot can come up to 1.5 s later when many Claude agents are at rest, plus the time of reading one
  more snapshot each time a question is found or ends.
- Right after a form opens, a command's snapshot can show the agent at rest in that window for the moment until the stream
  has looked. It gives no alert: those come from the stream.
- Herdr's own TUI, its sounds and other clients still miss the question: only Herdr can correct that.
- Another agent's forms, and Claude's other dialogs, are still Herdr's to notice.
