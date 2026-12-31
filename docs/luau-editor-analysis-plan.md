# Luau editor analysis: autocomplete and live diagnostics

Status: **implemented**. This is an editor-only feature, not an LSP and not a
runtime dependency.

Implementation note: completion popups are intentionally triggered only in member-access
context (`variable.` or `variable.prefix`, with a real expression before the dot and
outside comments/strings), rather than on ordinary word typing, so the mobile keyboard
keeps the code visible. Live diagnostics still run after every debounced edit.

## Goal

Use the pinned Luau **Analysis** library (`Luau::Frontend::check` and
`Luau::autocomplete`) from the built-in code editor to provide:

- live red squiggle/underline diagnostics while typing, without saving first;
- type-aware autocomplete with a compact popup and keyboard/touch acceptance;
- the existing compile-on-save diagnostics remain the final execution check.

The same upstream library is used by Spacescape's editor-only analysis artifact `/workspace/spacescape`'s Luau editor integration, but Loomis calls the C++ API directly instead of implementing LSP.

## Architecture

```
editor code buffer / Zig runtime
        │  debounced source update / completion query / check
        ▼
src/scripting/luau_analysis.cpp  (C ABI, editor-only)
        │  Frontend::check / Luau::autocomplete / loadDefinitionFile
        ▼
Luau.Analysis + Luau.Config + Luau.Ast + Luau.Compiler + Luau.Common
```

### 1. Editor-only analysis artifact/build

- Build and install `Luau.Analysis` + `Luau.Config` alongside the pinned `0.751`
  libraries for native, wasm, and Android dependencies.
- Keep the VM/compiler bridge used by games unchanged. Native/Android/headless editor
  targets link the analysis object and libraries; browser editor gets a separate
  editor-only `luau_analysis_web.mjs` artifact so game builds do not grow by the type
  checker.
- Add the Analysis headers/libs to `tools/build_native_deps.sh`,
  `tools/build_web_deps.sh`, `tools/build_android_deps.sh`, `build.zig`, and the
  headless/native/Android link scripts.

### 2. C++ analysis bridge (`src/scripting/luau_analysis.cpp`)

A small session-oriented C ABI:

- `create` / `destroy` / `reset`
- `set_source(name, source, length)` / `remove_source(name)` (marks dependents dirty)
- `set_specifier(specifier, module)` (project `require` aliases)
- `load_definitions(source)` (register generated `loomis`/behavior Luau definitions)
- `check(module)` -> diagnostics list: line, UTF-8 byte column start/end, message,
  severity; copy results into caller-owned buffers or a JSON string returned to the
  Zig/JS host.
- `complete(module, line, byte_column)` -> completion items: label, kind, detail,
  insert text, parentheses, replace-dot-with-colon, type-correct hint.

Use a `Frontend` with `FrontendOptions` (`retainFullTypeGraphs`, `forAutocomplete`,
`runLintChecks = false` initially, `moduleTimeLimitSec` cap), a nonstrict config, a
file resolver keyed by project script name, and standard built-in globals registered in
both normal and autocomplete globals. Catch all C++ exceptions at the boundary.

### 3. Project script model and definitions

- Feed all project scripts into the analysis session, keyed by script name, and register
  the `require` spellings accepted by the runtime.
- Generate a **Luau-native** definition stub (using Luau `declare` syntax) for the
  `loomis` API and generated behavior APIs. Existing LuaLS `---@class` typings stay for
  external tooling; the Analysis frontend does not understand those comments.
- Keep definitions generated from the same API/schema source where practical.

### 4. Zig runtime integration

- Add a small analysis manager in the editor runtime, lazily initialized only when the
  code editor is opened or the first query is needed.
- On edits, mark the source dirty and debounce (about 150ms) before running `check` for
  the active script; when a result arrives, store diagnostics and mark the UI dirty.
- Keep diagnostics live in `CodeEditorState` (line/column byte ranges) independent of
  the existing `ScriptDefinition.diagnostic` used by validation and the status panel.
- On member-access edits (`variable.`, then further prefix characters), debounce a
  `complete` query; do not open a popup for ordinary word typing or comments/strings.
  Cache the latest items with their base column so accepting replaces the correct range.
- Feed the active buffer directly to analysis so Save is not required. On Save,
  `reloadScriptSource` still compiles the script and remains authoritative for runtime
  validity.

### 5. Editor UI

- **Diagnostics**:
  - Add diagnostic ranges to `CodeEditorView`.
  - Draw red wavy/underline markers under the affected columns using existing font
    advance measurement (`ui_fonts.rangeWidth`) and the virtualized visible-row layout.
  - Keep the bottom diagnostics panel; show the active/current error message and line,
    or a summary when multiple diagnostics exist.
- **Autocomplete popup**:
  - Show a compact popup anchored below the caret line (flip above if near the bottom)
    with label, kind, and type detail; keep it within the code area and above the
    virtual keyboard safe area.
  - Keyboard: Up/Down select, Enter/Tab accept, Escape dismiss; keep normal editing
    behavior otherwise. Trigger on word typing, `.`/`:`, and Ctrl+Space.
  - Touch/mouse: tap an item to accept; tapping elsewhere dismisses.
  - Insert text into `CodeBuffer`, replacing from the completion word/dot base to the
    caret; support `insertText`, parentheses recommendation, and `.` -> `:` replacement.
- Keep row rendering virtualized and fractional-scroll aware.

### 6. Verification

- C++/bridge unit coverage through a small native test executable or the Zig test suite:
  - completion on `loomis.` and local/dot members;
  - a deliberate type error produces a diagnostic with a range;
  - `require` cross-file completion with a specifier map;
  - UTF-8 byte-column handling.
- Editor runtime tests: debounce/update, diagnostic range storage, completion accept
  behavior (including partial word replacement and dot-to-colon).
- Headless smoke: open the code editor, type an error in memory, confirm diagnostics
  appear without saving; trigger autocomplete and accept an item; confirm idle rendering
  still stops after analysis settles.
- Build checks: native headless smoke, editor web build, and `android-editor-core`.

## Non-goals for this slice

- Full LSP protocol, external `luau-lsp` process, or multiplayer/workspace indexing.
- Hover documentation, signature help, rename, or go-to-definition (the same analysis
  session can add these later).
- Background worker/thread isolation initially. Start with debounced synchronous checks
  under a time cap; move to a worker/thread if measurements show main-thread stalls on
  large scripts/mobile.
