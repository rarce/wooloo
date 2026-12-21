## MODIFIED Requirements

### Requirement: The notice says what changed and when
While a tab has a baseline a strip above the text SHALL show one notice, "Changed on disk · 12:03", with a "View Changes" button and a close button, updated in place by each reload. The time SHALL be this Mac's clock when wooloo detected the change, not the file's modification time. While the last reload was less than 5 s ago the notice SHALL say "Changing…" in place of the time. The notice SHALL NOT say who wrote the file. It SHALL be a strip like the conflict banner (`DocumentBanner`), not a status bar item, so that at any width, 360 pt included, its text and both buttons are whole and reachable without scrolling (#479); it is never hidden while the baseline stands. Its close button SHALL be labelled "Dismiss". It SHALL NOT announce itself to VoiceOver on appearing (the paced announcement below does), and the buttons SHALL be actions of the strip. The overwrite strip (#451) comes before it.
#### Scenario: A rewrite
- **WHEN** an agent rewrites the open file at 12:03
- **THEN** the strip says "Changing…" for 5 s and then "Changed on disk · 12:03" with "View Changes".
#### Scenario: Still writing
- **WHEN** the file is rewritten again 3 s after the first rewrite
- **THEN** "Changing…" stays, because each reload moves the time the 5 s start from, and the time shown is that of the latest.
#### Scenario: Narrow window
- **WHEN** the window is narrow
- **THEN** the strip keeps its whole text, wrapping if it must, with View Changes and the close button beside or below it; the document status and the counts shrink as before.
#### Scenario: Over SSH
- **WHEN** the file changes on a remote machine
- **THEN** the notice shows this Mac's time of the poll that saw it.
