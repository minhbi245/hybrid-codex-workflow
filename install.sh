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
MARK_BEGIN_TOKEN='hybrid-codex:begin'
MARK_END_TOKEN='hybrid-codex:end'
OWNED=(scripts/codex-run.sh scripts/codex-review.sh .claude/skills/hybrid-codex/SKILL.md)
MERGED=(AGENTS.md CLAUDE.md)
TEMP_FILES=()

cleanup_temp_files() {
  local f
  if [[ ${#TEMP_FILES[@]} -eq 0 ]]; then return 0; fi
  for f in "${TEMP_FILES[@]}"; do rm -f "$f"; done
}
trap cleanup_temp_files EXIT
trap 'exit 1' HUP INT TERM

fetch() {  # fetch <repo-relative-path> -> stdout
  if [[ -n "$SRC" ]]; then cat "$SRC/$1"; else curl -fsSL "$RAW_BASE/$1"; fi
}

preserve_destination_mode() {
  local destination="$1" tmp="$2" mode
  if [[ ! -e "$destination" ]]; then
    # Explicit 644, not `chmod +rw`: the symbolic form is masked by the caller's umask,
    # so a permissive umask would publish a world-writable file. Scripts get +x after mv.
    chmod 644 "$tmp"
    return
  fi
  # Atomic replacement would otherwise replace the destination mode with mktemp's 0600.
  if mode="$(stat -f '%Lp' "$destination" 2>/dev/null)"; then
    chmod "$mode" "$tmp"
  elif mode="$(stat -c '%a' "$destination" 2>/dev/null)"; then
    chmod "$mode" "$tmp"
  else
    echo "hybrid-codex: cannot read permissions for $destination" >&2
    return 1
  fi
}

fetch_temp() {  # fetch <repo-relative-path> into a verified temp beside <destination>
  local path="$1" destination="$2"
  FETCH_TEMP="$(mktemp "${destination}.tmp.XXXXXX")"
  TEMP_FILES[${#TEMP_FILES[@]}]="$FETCH_TEMP"
  if ! fetch "$path" > "$FETCH_TEMP"; then return 1; fi
  if [[ ! -s "$FETCH_TEMP" ]]; then
    echo "hybrid-codex: fetched empty file: $path" >&2
    return 1
  fi
  preserve_destination_mode "$destination" "$FETCH_TEMP"
}

strip_block() {  # remove the managed marker block from a file, in place
  local f="$1" tmp
  [[ -f "$f" ]] || return 0
  tmp="$(mktemp "${f}.tmp.XXXXXX")"
  TEMP_FILES[${#TEMP_FILES[@]}]="$tmp"
  if ! awk -v b="$MARK_BEGIN_TOKEN" -v e="$MARK_END_TOKEN" '
    index($0, b) { if (skip) bad=1; skip=1; next }
    index($0, e) { if (!skip) bad=1; skip=0; next }
    !skip { print }
    END { if (skip || bad) exit 1 }
  ' "$f" > "$tmp"; then
    echo "hybrid-codex: unpaired managed markers in $f; fix the hybrid-codex:begin/hybrid-codex:end markers by hand" >&2
    return 1
  fi
  # drop trailing blank lines left behind by the removed block
  if ! awk 'NF{blank=0} !NF{blank++} {lines[NR]=$0} END{n=NR-blank; for(i=1;i<=n;i++) print lines[i]}' "$tmp" > "$f"; then
    return 1
  fi
  rm -f "$tmp"
  # delete the file only if nothing of the user's own content remains
  [[ -s "$f" ]] || rm -f "$f"
}

write_block() {
  local body="$1" existed="$2"
  if [[ -n "$existed" ]]; then printf '\n' || return 1; fi
  printf '%s\n' "$MARK_BEGIN" || return 1
  cat "$body" || return 1
  printf '%s\n' "$MARK_END" || return 1
}

uninstall() {
  for f in "${OWNED[@]}"; do rm -f "$f" && echo "removed  $f"; done
  rmdir -p scripts .claude/skills/hybrid-codex 2>/dev/null || true
  for f in "${MERGED[@]}"; do
    strip_block "$f"
    echo "stripped $f (managed block)"
  done
  echo "hybrid-codex: uninstalled from $(pwd)"
}

install() {
  # owned files: create/overwrite wholesale
  mkdir -p scripts .claude/skills/hybrid-codex
  fetch_temp scripts/codex-run.sh scripts/codex-run.sh
  mv "$FETCH_TEMP" scripts/codex-run.sh && chmod +x scripts/codex-run.sh
  fetch_temp scripts/codex-review.sh scripts/codex-review.sh
  mv "$FETCH_TEMP" scripts/codex-review.sh && chmod +x scripts/codex-review.sh
  fetch_temp .claude/skills/hybrid-codex/SKILL.md .claude/skills/hybrid-codex/SKILL.md
  mv "$FETCH_TEMP" .claude/skills/hybrid-codex/SKILL.md
  echo "installed scripts/codex-run.sh"
  echo "installed scripts/codex-review.sh"
  echo "installed .claude/skills/hybrid-codex/SKILL.md"

  # merged files: replace our managed block, leave everything else alone
  for f in "${MERGED[@]}"; do
    fetch_temp "$f" "$f"
    local body_tmp="$FETCH_TEMP" block_tmp
    strip_block "$f"                      # idempotency: drop any previous block
    # decide before the >> redirect below creates the file
    local existed=""; if [[ -s "$f" ]]; then existed=1; fi
    block_tmp="$(mktemp "${f}.tmp.XXXXXX")"
    TEMP_FILES[${#TEMP_FILES[@]}]="$block_tmp"
    write_block "$body_tmp" "$existed" > "$block_tmp"
    cat "$block_tmp" >> "$f"
    rm -f "$body_tmp" "$block_tmp"
    echo "merged    $f (managed block appended)"
  done
  echo "hybrid-codex: installed into $(pwd) — see README: https://github.com/minhbi245/hybrid-codex-workflow"
}

case "${1:-}" in
  --uninstall) uninstall ;;
  "")          install ;;
  *) echo "usage: install.sh [--uninstall]" >&2; exit 2 ;;
esac
