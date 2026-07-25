#!/usr/bin/env bash
# install.sh — install/uninstall the hybrid-codex workflow into the CURRENT directory.
#
# Install:    curl -fsSL https://raw.githubusercontent.com/minhbi245/hybrid-codex-workflow/main/install.sh | bash
# Uninstall:  curl -fsSL https://raw.githubusercontent.com/minhbi245/hybrid-codex-workflow/main/install.sh | bash -s -- --uninstall
# (or run a local copy: ./install.sh [--uninstall])
#
# What install does (idempotent — re-running updates in place):
#   scripts/codex-run.sh                      created/updated (owned by this workflow)
#   .claude/skills/hybrid-codex/SKILL.md      created/updated (owned by this workflow)
#   AGENTS.md, CLAUDE.md                      workflow content APPENDED inside marker
#                                             blocks; your existing content is untouched
#
# What uninstall does:
#   removes the two owned files (+ empty parent dirs) and strips the marker
#   blocks from AGENTS.md/CLAUDE.md (file deleted only if nothing else remains).
#
# Env:
#   HYBRID_CODEX_SRC   fetch files from a local checkout instead of GitHub
#                      (e.g. HYBRID_CODEX_SRC=~/dev/hybrid-codex-workflow ./install.sh)
set -euo pipefail

RAW_BASE="https://raw.githubusercontent.com/minhbi245/hybrid-codex-workflow/main"
SRC="${HYBRID_CODEX_SRC:-}"
MARK_BEGIN='<!-- >>> hybrid-codex:begin (managed block — do not edit; reinstall updates it) -->'
MARK_END='<!-- <<< hybrid-codex:end -->'
OWNED=(scripts/codex-run.sh scripts/codex-review.sh .claude/skills/hybrid-codex/SKILL.md)
MERGED=(AGENTS.md CLAUDE.md)

fetch() {  # fetch <repo-relative-path> -> stdout
  if [[ -n "$SRC" ]]; then cat "$SRC/$1"; else curl -fsSL "$RAW_BASE/$1"; fi
}

strip_block() {  # remove the managed marker block from a file, in place
  local f="$1" tmp
  [[ -f "$f" ]] || return 0
  tmp="$(mktemp)"
  awk -v b="$MARK_BEGIN" -v e="$MARK_END" '
    index($0, b) { skip=1; next }
    index($0, e) { skip=0; next }
    !skip { print }
  ' "$f" > "$tmp"
  # drop trailing blank lines left behind by the removed block
  awk 'NF{blank=0} !NF{blank++} {lines[NR]=$0} END{n=NR-blank; for(i=1;i<=n;i++) print lines[i]}' "$tmp" > "$f"
  rm -f "$tmp"
  # delete the file only if nothing of the user's own content remains
  [[ -s "$f" ]] || rm -f "$f"
}

uninstall() {
  for f in "${OWNED[@]}"; do rm -f "$f" && echo "removed  $f"; done
  rmdir -p scripts .claude/skills/hybrid-codex 2>/dev/null || true
  for f in "${MERGED[@]}"; do strip_block "$f" && echo "stripped $f (managed block)"; done
  echo "hybrid-codex: uninstalled from $(pwd)"
}

install() {
  # owned files: create/overwrite wholesale
  mkdir -p scripts .claude/skills/hybrid-codex
  fetch scripts/codex-run.sh > scripts/codex-run.sh && chmod +x scripts/codex-run.sh
  fetch scripts/codex-review.sh > scripts/codex-review.sh && chmod +x scripts/codex-review.sh
  fetch .claude/skills/hybrid-codex/SKILL.md > .claude/skills/hybrid-codex/SKILL.md
  echo "installed scripts/codex-run.sh"
  echo "installed scripts/codex-review.sh"
  echo "installed .claude/skills/hybrid-codex/SKILL.md"

  # merged files: replace our managed block, leave everything else alone
  for f in "${MERGED[@]}"; do
    strip_block "$f"                      # idempotency: drop any previous block
    # decide before the >> redirect below creates the file
    local existed=""; if [[ -s "$f" ]]; then existed=1; fi
    { if [[ -n "$existed" ]]; then printf '\n'; fi
      printf '%s\n' "$MARK_BEGIN"
      fetch "$f"
      printf '%s\n' "$MARK_END"
    } >> "$f"
    echo "merged    $f (managed block appended)"
  done
  echo "hybrid-codex: installed into $(pwd) — see README: https://github.com/minhbi245/hybrid-codex-workflow"
}

case "${1:-}" in
  --uninstall) uninstall ;;
  "")          install ;;
  *) echo "usage: install.sh [--uninstall]" >&2; exit 2 ;;
esac
