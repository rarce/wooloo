## 1. Build and packaging

- [x] 1.1 Remove the Xcode "Build Crew" phase, `scripts/build-crew.sh`, `scripts/crew-notices.py`, `scripts/crew-core-smoke.py` and the helper sources in `Vendor/herdr-crew` (keep `LICENSE`)
- [x] 1.2 Update `scripts/sign-release.sh`, `.github/workflows/release.yml` and `scripts/check-crew-package.sh` (fails if the bundle has `Helpers/herdr-crew*`)
- [x] 1.3 Notices: herdr-crew as "ported to Swift" (MIT), without the helper's crates

## 2. App

- [x] 2.1 Remove `CrewEngine`, its setting and the helper's protocol call
- [x] 2.2 Remove Bring Up in Terminal… and the helper's assistant; Bring Crew Up… opens the plan or the assistant
- [x] 2.3 Read-only crews point to the separately installed herdr-crew CLI

## 3. Tests and docs

- [x] 3.1 Update the Crew tests; freeze the fixture recorder (`--helper` required)
- [x] 3.2 Update `docs/crew.md`, `docs/crew-claude-nativo.md` and `CLAUDE.md`
