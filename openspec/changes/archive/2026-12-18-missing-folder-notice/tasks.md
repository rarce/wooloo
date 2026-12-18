## 1. Backend

- [x] 1.1 `SessionBackend.open(_:)` returning `SessionOpened` (ID and optional `FolderFallback`), defaulting to `create(_:)`
- [x] 1.2 `CoreSessionBackend`: one helper picks the first default folder not known to be gone, else home, and reports the fallback; used by new Spaces (`folder(of:)`) and new tabs

## 2. UI

- [x] 2.1 `HerdrStore.actionNotice`, set from a creation's fallback, cleared on dismiss and on session switch
- [x] 2.2 `HerdrActionNotice` shows the notice when there is no action error; the sidebar announces it to VoiceOver

## 3. Tests

- [x] 3.1 `CoreConnectionTests`: a new tab skips gone default folders; fallbacks are reported for Spaces and tabs; explicit folders and unknown existence report nothing
- [x] 3.2 Copy test for the notice text
- [x] 3.3 Build and run the unit tests
