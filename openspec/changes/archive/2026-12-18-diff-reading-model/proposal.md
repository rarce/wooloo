## Why

Issue 6a (#391) of the diff-review epic (#385, decisions D11, F7, F8 and M-c). A review is mostly reading, and the diff model reads poorly three ways: the unchanged lines between hunks open only all at once, a hunk header is git's raw `@@ -12,7 +12,9 @@` line, and a change that only moves whitespace cannot be set aside. The engine (#386) already gave the row builder explicit inputs for each of these (`DiffExpansion`, `DiffHunkHeaderFormatting`, `DiffOptions`); this change fills them with the rules, without a view, so #395 (6b) only draws them.

## What Changes

- Fill `DiffExpansion+Steps.swift`: expand a gap 20 lines at a time upward or downward, expand a file whole, fold a gap, a file or everything back, say which directions a gap offers and why a file offers none, and drop what no longer exists after a refresh.
- Fill `HunkHeaderFormatter.swift`: a readable title, "Lines 4–10 · func greet", with git's raw header as the tooltip. It is the `DiffHunkHeaderFormatting` the row builder already accepts.
- Ignoring whitespace (`-w`), off by default: make `-w` reach the diff and the line counts, count the changes it hides ("3 whitespace-only changes hidden", in total and per file) from two numstat results, and say why hunk and line actions are off while it is on. The `-w` argument already exists in `DiffOptions.gitArguments`; this change adds it to the numstat builder.
- Mark a patch made with `-w`, and make the staging core refuse it: `patchText` writes `wooloo-note: ignores-whitespace` into each file's extended header, the parser exposes it as `DiffFile.ignoresWhitespace`, and `stage`, `unstage` and `discard` refuse a file that has it. Under `-w` git prints a context line from the new side when only whitespace differs, so the `index` check and the base comparison of #389 cannot reliably tell such a patch from a normal one.
- Touch only: `DiffExpansion+Steps.swift`, `HunkHeaderFormatter.swift` (the reserved files), `DiffOptions.swift` (the reading options' own file), `DiffModel.swift` (the mark and `DiffFile.ignoresWhitespace`, nothing else), `WorkspaceFiles+Diff.swift` (the argument builders and `patchText`'s caller), `WorkspaceFiles+GitStaging.swift` (the three guards, once #389 is in the epic) and the tests. It does not touch the loader's flow, the live update or the row builder.

## Out of scope

- Views, buttons, the menu and shortcuts: #395 draws and #394 binds (the command names `Expand Context` and `Collapse Context` are already declared by #386).
- Loading the whole sides of a file: the loader does it (`diffSides`); a file whose side is not loaded offers no expansion and says so.
- The patch loader's message for an empty patch: under `-w` a file that changed only in whitespace has an empty patch, and `WorkspaceFiles.diff` falls through to "No text diff available". Telling the person the real reason is the surface's job (#390, #395) with `WhitespaceOnlyChanges.onlyWhitespace`; the loader is not changed here.
- Renames (D12) and the stage, unstage and discard rules: unchanged, except that they refuse a patch made with `-w`.

## Capabilities

### New Capabilities
- `diff-reading`: context expansion in steps, readable hunk headers and ignoring whitespace.

### Modified Capabilities
- None. `diff-engine` already specifies the inputs these rules fill and does not change.
