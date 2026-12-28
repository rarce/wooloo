## 1. The question Herdr misses

- [x] 1.1 `ClaudeQuestionScreen` and `AgentQuestion`; tests on real screens: thirteen forms, and seven screens that are not one.
- [x] 1.2 `TUIQuestionWatch`: when a pane is read, how a form ends, failures, the budget. Tests.
- [x] 1.3 The event stream, the snapshots after a command and Herdr's agent views use it. Tests with a fake server.
- [x] 1.4 Live, on Linux, against herdr 0.9.5 and claude 2.1.358: this code with a small socket client.

## 2. One question after another

- [x] 2.1 `HerdrNotifier` alerts again when the question is known to be another; the seen question keeps its words. Tests.

- [x] 2.2 From the review: only the event stream looks, and commands apply what it knows (D8); a resize is no other question
  (D6); a refused or slow pane does not keep the others from being read, within 1.5 s in all (D3); one alert for each visit
  (D9). Tests, the window's with a pool and a fake server as the app runs.
- [x] 2.3 From the second review, which accepted 156ce9d: a window that gets the keyboard back with the pane in view sees its
  mark (D9), and a pane that got no read keeps its place (D3). Tests.

## 3. Close

- [ ] 3.1 The checks on a Mac listed in the pull request. Then archive.
- [ ] 3.2 With a stable Herdr that has PR 6349: raise the bundled version and take section 1 out (`TODO.md`).
