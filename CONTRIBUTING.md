# Contributing to wooloo

Thanks for helping. Bug reports, ideas and pull requests are all welcome. For a larger change, open an issue first so we can agree on the approach. `TODO.md` lists work that is already planned.

## Set up

You need macOS 15.6 or later with Xcode 26 (one vendored package needs Swift 6.2; the app itself runs on macOS 14), Git, and [Herdr](https://herdr.dev/) 0.9 or later.

The project signs ad hoc ("Sign to Run Locally"), so no developer account is needed:

```sh
xcodebuild -project wooloo.xcodeproj -scheme wooloo -configuration Debug -destination 'platform=macOS' build
```

Keep a signature: with `CODE_SIGNING_ALLOWED=NO` the app lacks its bundle identity and macOS refuses its notification permission. For interactive checks, open the project in Xcode and run the `wooloo` scheme on My Mac.

Develop against a separate Herdr session, never your main one:

```sh
herdr --session wooloo-ui-test server
herdr --session wooloo-ui-test workspace create --cwd "$PWD" --label wooloo-test
herdr --session wooloo-ui-test server stop   # when finished
```

When running beside another wooloo build, add `WOOLOO_APP_BUNDLE_IDENTIFIER=dev.wooloo.ui-test` to the `xcodebuild` command to give the test app a separate macOS identity and preference domain. Use a different identifier and `-derivedDataPath` for each concurrent worktree, together with the separate Herdr session above.

## Tests

Run the unit tests by replacing `build` with `test` in the command above. Add `-only-testing:woolooTests/ClassName` to run one class. The Git, SSH and Herdr socket tests create disposable repositories and sockets under `/private/tmp/wooloo-tests` and remove them afterwards; they ignore your global Git config.

- **Terminal rendering or surface changes:** also run `scripts/terminal-bench.sh` and `scripts/terminal-e2e.sh`, and compare with the baselines described in `docs/perf/README.md`. Pixel snapshots are compared only where FiraCode Nerd Font Mono is installed; re-record them with `TEST_RUNNER_WOOLOO_RECORD_SNAPSHOTS=1` when a change is intended. Wide CJK cells fall back to PingFang, which macOS updates as a downloadable font asset, so `unicode-scroll.png` can drift with no code change; re-record it when only those glyphs differ.
- **Git worktree changes:** try them in a disposable repository under `/private/tmp`, and confirm that normal removal still rejects dirty worktrees.
- **UI changes:** exercise the affected controls in the app against the isolated Herdr session.
- **Bundled runtime and launchd lifecycle:** `TEST_RUNNER_WOOLOO_RUNTIME_E2E=1 xcodebuild -project wooloo.xcodeproj -scheme wooloo -configuration Debug -destination 'platform=macOS' -only-testing:woolooTests/HerdrRuntimeTests test` runs them against a real server, with temporary config, state and runtime roots and only the `wooloo-ui-test` session. For an interactive isolated setup, launch a test copy with `XDG_CONFIG_HOME`, `XDG_STATE_HOME` and `WOOLOO_RUNTIME_ROOT` pointing under `/private/tmp`, and `WOOLOO_SETUP_SESSION=wooloo-ui-test`.
- **Remote access:** `TEST_RUNNER_WOOLOO_CLOUDFLARE_TUNNEL_TEST=1` runs `RemoteAccessTests/testRealQuickTunnelReachesThisMacsSSH` against a real quick tunnel (`WOOLOO_CLOUDFLARE_TUNNEL_TEST=1` outside `xcodebuild test`).

### What CI runs, and when

| When | What | Workflow |
|---|---|---|
| Pull request, push to `main` | The quick check: a plain build and the strict-concurrency build with its audit (both whole-module, to save time), what `wooloo-crew` links, and every unit test that is not slow | `ci.yml`, required check `Build and test` |
| Pull request that changes only documentation | Nothing on macOS | `ci.yml`, same check |
| Release tag, or by hand on any branch | The full verification: all the unit tests, both builds (per file, as Xcode builds Debug), the audit and both `wooloo-crew` checks | `full.yml`, check `Full verification` |

Documentation is the root `*.md` files and everything under `docs/`, `openspec/` and `site/`.
The detector considers the whole PR, including deletions and both sides of renames; unknown
paths or an unreadable diff run the check. Every push to `main` runs the quick check, including
documentation-only pushes: it may have cancelled the run of the push before it. The required
check rejects failed or cancelled jobs and unexpected skips.

**A green pull request has not run the slow tests.** They are the ones named `slow` in
`scripts/ci-quick-tests.txt`: about one in twenty, mostly crew launching and messaging, files
over SSH, and Git. Before merging a change to one of those areas, run the full verification on
its branch (the branch must contain `full.yml`), and read its result there; it is a separate check
that neither replaces nor blocks `Build and test`:

```sh
gh workflow run full.yml --ref <branch>
```

A new or renamed test runs in the quick check until it is listed as slow. The Python tests fail
when the list names a test that no longer exists: rename or delete its line. To measure the tests
again, download the `wooloo-full-test-log` artifact of two or three full runs and run
`python3 scripts/ci_tests.py update --cut SECONDS LOG...`. The list also names the classes that the
strict job runs; the plain one runs the rest. When a test fails, its file, line
and message are printed at the end of the job's `Test` step.

For CI tooling changes, run `python3 -m unittest discover -s scripts/tests -v` and
`actionlint` when available, and run `full.yml` by hand on the branch when it or what it uses
changes, since a pull request does not run it. Keep the macOS tests, complete-concurrency audit and
ad-hoc signature intact. Compiled products are deliberately not cached: the audit, which the quick
check and the full verification both run, requires fresh compilation evidence for the migrated files.
It reads that evidence from per-file and from whole-module logs, and takes a form it does not recognize as
missing evidence: if a new Xcode changes the log, the audit fails until it is taught the new form.

### Testing the logic on Linux

```sh
python3 scripts/linux_logic_tests.py                      # every test it can run
python3 scripts/linux_logic_tests.py CrewLauncherTests CoreConnectionTests/testAWorktreeCheckoutHasOneSpace
python3 scripts/linux_logic_tests.py --list               # what it runs, and what it leaves out and why
```

It needs Swift (tried with 6.4) and Git. It copies the sources that need no Apple framework into a package under
`build/linux-logic`, builds it and runs the tests, with a home and temporary folders of their own and
without `claude`, `codex`, `herdr` or `gh` in `PATH`. It says which
files and tests it left out and why: views, the terminal and the editor among them. **It only finds mistakes earlier:
the macOS jobs above are what a change is accepted on.**

`scripts/linux_logic_plan.py` declares everything it changes or leaves out, and `scripts/linux-logic` holds the
stand-ins for what Linux lacks. When a source changes under one of those entries the run stops and names it; when a
source starts to need something of Apple's the build fails there. Update the plan, not the source.

## Code

- Swift with four-space indentation, following the existing SwiftUI style: `UpperCamelCase` types, `lowerCamelCase` members, descriptive names such as `WorkspaceRepositoryView`.
- Keep process, file and SSH work off the main thread. Pass command arguments as arrays, quote anything sent to a shell with `WorkspaceFiles.quote`, and validate paths before reading or writing.
- The Xcode project lists its sources explicitly: add new Swift files to `wooloo.xcodeproj/project.pbxproj`.
- After adding or updating a dependency, build once and run `scripts/third-party-notices.py` to refresh `THIRD_PARTY_NOTICES.txt`. When updating the bundled Herdr, first run `scripts/herdr-notices.py` on a Herdr checkout of the new tag.

## Commits and pull requests

Use short imperative commit subjects, for example `Filter explorer to modified files`, and keep each commit focused. A pull request should describe the user-visible change, the build and manual checks you ran, and any local or SSH limitation. Include screenshots for layout changes and link related issues or `TODO.md` items.

By contributing, you agree that your contributions are licensed under the MIT License in `LICENSE`.

## Releases

Maintainers release by tag; `.github/workflows/release.yml` does the rest.

1. Raise `MARKETING_VERSION` in `wooloo.xcodeproj/project.pbxproj` (both configurations of the app target) and merge it. The build number follows it, and Sparkle compares versions by it, so versions are plain `X.Y.Z`: no prerelease suffixes, and a broken release is replaced by the next patch version, never rebuilt under the same one.
2. Optionally write the notes in `docs/releases/vX.Y.Z.md`; otherwise GitHub generates them from the merged pull requests. They appear in the release and in the update dialog.
3. Rehearse: run the full verification on `main` with `gh workflow run full.yml --ref main` and wait for it to pass. Pull requests and `main` run only the quick check, so this is where a bug that only a slow test sees shows up, and before the tag it costs nothing but its time.
4. Push the tag on that commit: `git tag vX.Y.Z && git push origin vX.Y.Z`. The workflow refuses a commit that is not on `main`. It runs the full verification again, on the tagged commit and as part of the tag's own run, beside the release build, and publishes only if both succeed; no quick check and no earlier run counts as evidence.

If the full verification of a tag fails, nothing is published and installed copies see no update. If the failure is not in the code (a runner that died, a test that failed once), use **Re-run failed jobs** on that run: it repeats them on the same commit. Otherwise fix it on `main` through a pull request, rehearse again, and then either raise `MARKETING_VERSION` and push a new tag, or keep the version and move the tag, which is safe only because no release was published under it: `git push origin :refs/tags/vX.Y.Z && git tag -f vX.Y.Z <commit> && git push origin vX.Y.Z`. After moving a tag, never re-run the old tag's run: it would verify and build the old commit. It refuses to publish once the tag names another commit, but only the new push's run can release the new one. Once a release exists, never move its tag; publish the next patch version.

The workflow builds the universal app, publishes `wooloo-X.Y.Z.zip`, the same archive as `wooloo.zip` (for the website's direct download link), `appcast.xml` and `wooloo-X.Y.Z.dSYM.zip` (the build's debug symbols), and installed copies find the update through `https://github.com/rarce/wooloo/releases/latest/download/appcast.xml`. Every release must therefore carry `appcast.xml`; do not publish releases by hand. A fix to an older line (0.2.1 after 0.3.0) is published without becoming the latest release, so it does not replace the feed.

Only Release builds check for updates (`WOOLOO_UPDATES` compilation condition): Debug builds and tests never do, and `WOOLOO_DISABLE_UPDATES=1` turns the updater off in a Release build, as `scripts/terminal-e2e.sh` does.

The archive and the feed are signed with an EdDSA key whose public half is `SUPublicEDKey` in `wooloo/Info.plist`. The private key is the `SPARKLE_PRIVATE_KEY` repository secret, with a copy in the maintainer's Keychain (account `wooloo`, Sparkle's `generate_keys`). Losing it means installed copies can no longer be updated; `scripts/release-appcast.sh` signs a local build with the Keychain copy to try a release without CI.

### Code signing

Local builds and the release workflow's build job sign ad hoc. The publish job then re-signs the app with wooloo's release certificate (`scripts/sign-release.sh`), from the innermost code outwards: Sparkle's helpers, the bundled Herdr (identifier `dev.wooloo.herdr`), then the app. macOS ties what a user grants (protected folders such as Documents or Desktop, Keychain items, notifications) to the app's designated requirement, which for an ad hoc app is the exact binary's hash and so changed with every release; with the certificate it is the bundle identifier plus the certificate, which does not change. It is a self-signed certificate, not an Apple Developer ID, so the app is still not notarized and Gatekeeper still blocks its first launch. Sparkle accepts the change of signature because it validates updates by their EdDSA signature (`SUVerifyUpdateBeforeExtraction`), not by the code signing identity.

The certificate is `scripts/release-signing-certificate.pem`; its private key is the `WOOLOO_SIGNING_P12` secret (the `.p12`, base64) with `WOOLOO_SIGNING_PASSWORD`, plus the maintainer's offline copy. `sign-release.sh` refuses any other certificate. Keep it: a new certificate, even a renewal, makes macOS ask every user for access again, as the switch from ad hoc did once. It is valid until 2046. To create it (once), or to try a signed build locally:

```sh
scripts/create-signing-certificate.sh ~/wooloo-signing        # writes the .p12, its password and the .pem
cp ~/wooloo-signing/wooloo-signing.pem scripts/release-signing-certificate.pem
base64 -i ~/wooloo-signing/wooloo-signing.p12 | gh secret set WOOLOO_SIGNING_P12
gh secret set WOOLOO_SIGNING_PASSWORD < ~/wooloo-signing/wooloo-signing.password

WOOLOO_SIGNING_P12_FILE=~/wooloo-signing/wooloo-signing.p12 \
WOOLOO_SIGNING_PASSWORD_FILE=~/wooloo-signing/wooloo-signing.password \
    scripts/sign-release.sh build/DerivedData/Build/Products/Release/wooloo.app
```

## Crash and hang reports

macOS writes a crash report to `~/Library/Logs/DiagnosticReports/wooloo-*.ips`. When the app stops responding for 3 seconds, `HangWatchdog` saves a `sample` of its threads to `~/Library/Logs/wooloo/Hangs/hang-*.txt`; the main thread's stack shows where it was stuck. Both stay on the Mac until the user shares them.

To read the frames of a release build, unzip that release's `wooloo-X.Y.Z.dSYM.zip` and symbolicate against it, for example `atos -o wooloo.app.dSYM/Contents/Resources/DWARF/wooloo -arch arm64 -l <load address> <address>`. Opening an `.ips` in Console, or dragging it into Xcode's Devices and Simulators window, also uses a dSYM that Spotlight finds.
