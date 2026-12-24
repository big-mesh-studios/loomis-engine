#!/usr/bin/env bash
# Guard: the editor and engine must not reintroduce RmlUi, FreeType, or the old C++
# editor facade. Historical planning docs and the retained font license are excluded.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  echo "check_ui_clean: not a git checkout; skipping tracked-file scan" >&2
  exit 0
fi

mapfile -t files < <(git ls-files | grep -Ev '^(docs/|README\.md$|apps/editor/README\.md$|apps/editor/assets/LICENSE\.txt$|tools/check_ui_clean\.sh$)' || true)
if [ "${#files[@]}" -eq 0 ]; then
  exit 0
fi

if matches=$(grep -InEi 'rmlui|freetype|loomis_ui_|editor_ui_web|editor_ui\.cpp|spikes/rmlui|librmlui|-lfreetype' "${files[@]}"); then
  echo "check_ui_clean: removed UI-toolkit references found:" >&2
  echo "$matches" >&2
  exit 1
fi
echo "check_ui_clean: clean"
