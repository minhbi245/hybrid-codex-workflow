#!/usr/bin/env bash
# codex-run.sh — single source of truth for the pinned Codex delegation invocation.
#
# Philosophy: "Codex types, Claude thinks and verifies."
# Claude (architect) writes a self-contained work order; this script hands it to
# Codex (implementer) with the exact pinned flags for codex-cli >= 0.145.0.
#
# Usage:
#   scripts/codex-run.sh "one-line work order"            # prompt as arg
#   scripts/codex-run.sh -f work-order.md                 # prompt from a file
#   echo "work order" | scripts/codex-run.sh              # prompt from stdin
#   scripts/codex-run.sh --resume "follow-up"             # the ONE allowed follow-up
#
# Model selection (daily-driver aliases + raw passthrough):
#   --sol | --luna | --terra    # -> gpt-5.6-{sol,luna,terra}
#   -m/--model <name>           # raw passthrough (e.g. gpt-5.5) — server validates
#
# Reasoning effort:
#   --effort <low|medium|high>  # default: high (validated here, fail-fast)
#
# fast_mode (a gpt-5.6 service_tier=fast feature):
#   auto-ON for gpt-5.6-* models, auto-OFF otherwise (the fast_mode guard).
#   --fast / --no-fast          # force override the guard
#
# Sandbox (default: workspace-write — writes confined to repo + its git dir + tmp,
# network on so installs/fetches work; `git commit` verified working):
#   --danger                    # full bypass (approvals + sandbox). Opt-in only,
#                               # for orders that legitimately write outside the repo.
#
# Exit codes (parsed from the report's `Status:` line):
#   0=DONE  10=DONE_WITH_CONCERNS  20=BLOCKED  21=NEEDS_CONTEXT
#   2=bad usage  3=self-delegation guard  4=resume budget spent
#
# Env overrides:
#   CODEX_MODEL         (default: gpt-5.6-sol)
#   CODEX_EFFORT        (default: high)
#   CODEX_REPO          (default: current dir)             working root for -C
#   CODEX_OUT           (default: $TMPDIR/codex-last-<repo>.md)
#   HYBRID_CODEX_DANGER (default: unset)                    same as --danger
#   HYBRID_CODEX_FORCE  (default: unset)                    bypass guard + resume budget
set -euo pipefail

MODEL="${CODEX_MODEL:-gpt-5.6-sol}"
EFFORT="${CODEX_EFFORT:-high}"
REPO="${CODEX_REPO:-$(pwd)}"
OUT="${CODEX_OUT:-}"
RESUME=0
PROMPT_FILE=""
PROMPT_TEXT=""
FAST="auto"    # auto | on | off  — resolved by the fast_mode guard below
DANGER="${HYBRID_CODEX_DANGER:-}"

# --- parse args ---------------------------------------------------------------
while [[ $# -gt 0 ]]; do
  case "$1" in
    --resume) RESUME=1; shift ;;
    -f|--file) PROMPT_FILE="$2"; shift 2 ;;
    -C|--cd)   REPO="$2"; shift 2 ;;
    -m|--model) MODEL="$2"; shift 2 ;;
    --sol)   MODEL="gpt-5.6-sol";   shift ;;
    --luna)  MODEL="gpt-5.6-luna";  shift ;;
    --terra) MODEL="gpt-5.6-terra"; shift ;;
    --effort) EFFORT="$2"; shift 2 ;;
    --fast)    FAST="on";  shift ;;
    --no-fast) FAST="off"; shift ;;
    --danger)  DANGER=1; shift ;;
    -o|--out)  OUT="$2"; shift 2 ;;
    -h|--help) grep '^#' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    # Unknown flags are rejected: silently folding a typo'd flag (--effrot) into
    # the prompt would run the order with the wrong settings.
    -*) echo "codex-run: unknown flag '$1' (see --help)." >&2; exit 2 ;;
    *) PROMPT_TEXT="${PROMPT_TEXT:+$PROMPT_TEXT }$1"; shift ;;
  esac
done

# Per-repo default for the last-message file: parallel repos must not clobber
# each other's reports.
OUT="${OUT:-${TMPDIR:-/tmp}/codex-last-$(basename "$REPO").md}"

# --- validate effort (fail-fast; avoid a wasted round-trip on a typo) ---------
case "$EFFORT" in
  low|medium|high) ;;
  *) echo "codex-run: invalid --effort '$EFFORT' (use low|medium|high)." >&2; exit 2 ;;
esac

# --- fast_mode guard ----------------------------------------------------------
# fast_mode is a gpt-5.6 (service_tier=fast) feature. Forcing it on another model
# family can error or silently degrade, so default to ON only for gpt-5.6-*.
if [[ "$FAST" == "auto" ]]; then
  if [[ "$MODEL" == gpt-5.6-* ]]; then FAST="on"; else FAST="off"; fi
fi
if [[ "$FAST" == "off" && "$MODEL" == gpt-5.6-* ]]; then
  echo "codex-run: note — fast_mode disabled for a gpt-5.6 model by request." >&2
fi

# --- guard: anti-self-delegation ----------------------------------------------
# Heuristic for router setups: if this Claude session is itself served through a
# LOCAL proxy, delegating to Codex may re-enter the same router. Fail closed
# unless explicitly forced. (Loop *budget* is enforced separately, below.)
if [[ -z "${HYBRID_CODEX_FORCE:-}" && -n "${ANTHROPIC_BASE_URL:-}" ]]; then
  host="$(printf '%s' "$ANTHROPIC_BASE_URL" | sed -E 's#^[a-zA-Z]+://([^/:]+).*#\1#' | tr '[:upper:]' '[:lower:]')"
  case "$host" in
    localhost|127.0.0.1|::1|0.0.0.0)
      echo "codex-run: refusing — ANTHROPIC_BASE_URL points at a local proxy ($host)." >&2
      echo "codex-run: work directly instead, or set HYBRID_CODEX_FORCE=1 to override." >&2
      exit 3 ;;
  esac
fi

# --- resume budget (mechanical: 1 run + 1 resume, then re-spec) -----------------
# A fresh run grants exactly one resume token for this repo; --resume consumes it.
# A second --resume is refused: two Proof failures mean the spec is wrong, not the
# typing — Claude must re-spec or take over, never blind-retry.
BUDGET_MARKER="${TMPDIR:-/tmp}/codex-resume-budget-$(printf '%s' "$REPO" | cksum | cut -d' ' -f1)"
if [[ "$RESUME" -eq 1 && -z "${HYBRID_CODEX_FORCE:-}" ]]; then
  if [[ -f "$BUDGET_MARKER" ]]; then
    rm -f "$BUDGET_MARKER"   # consume the single token
  else
    echo "codex-run: resume budget spent for $REPO (1 run + 1 resume max)." >&2
    echo "codex-run: re-spec a fresh order or take the task over; HYBRID_CODEX_FORCE=1 overrides." >&2
    exit 4
  fi
fi

# --- resolve prompt source ----------------------------------------------------
P="$(mktemp -t codex-order.XXXXXX)"
trap 'rm -f "$P"' EXIT
if [[ -n "$PROMPT_FILE" ]]; then
  cat "$PROMPT_FILE" > "$P"
elif [[ -n "$PROMPT_TEXT" ]]; then
  printf '%s\n' "$PROMPT_TEXT" > "$P"
elif [[ ! -t 0 ]]; then
  cat > "$P"
else
  echo "codex-run: no work order (arg, -f FILE, or stdin required)." >&2
  exit 2
fi

# Reject an empty work order (e.g. piped /dev/null) before spending a Codex call.
if [[ ! -s "$P" ]]; then
  echo "codex-run: work order is empty — nothing to delegate." >&2
  exit 2
fi

# --- assemble tuning + sandbox args --------------------------------------------
fast_args=()
[[ "$FAST" == "on" ]] && fast_args=(--enable fast_mode)

# Default sandbox: workspace-write with network on and the repo's git dir
# writable (verified: `git commit` succeeds; plain workspace-write denies
# .git/index.lock). Blast radius stays repo + tmp — no $HOME, no dotfiles.
# --danger switches to the full bypass, which codex's own help says is meant
# for externally sandboxed environments; use it only when an order must write
# outside the repo. (Peter's skill nicknames the bypass "--yolo" — in codex-cli
# 0.145.0 that alias exists but is hidden/undocumented, so we pin the canonical
# flag.)
GITDIR="$REPO/.git"
if [[ -n "$DANGER" ]]; then
  sandbox_fresh=(--dangerously-bypass-approvals-and-sandbox)
  sandbox_resume=(--dangerously-bypass-approvals-and-sandbox)
  echo "codex-run: DANGER mode — full sandbox/approval bypass." >&2
else
  sandbox_common=(
    -c sandbox_workspace_write.network_access=true
    -c "sandbox_workspace_write.writable_roots=[\"$GITDIR\"]"
  )
  sandbox_fresh=(-s workspace-write "${sandbox_common[@]}")
  # `exec resume` has no -s flag; the equivalent config key is sandbox_mode.
  sandbox_resume=(-c sandbox_mode="workspace-write" "${sandbox_common[@]}")
fi

# --- invocation -----------------------------------------------------------------
echo "codex-run: model=$MODEL effort=$EFFORT fast_mode=$FAST sandbox=$([[ -n "$DANGER" ]] && echo bypass || echo workspace-write)" >&2
if [[ "$RESUME" -eq 1 ]]; then
  # Tuning flags are forwarded on resume too: resume re-reads config.toml, so an
  # unflagged resume could silently revert model/effort. Repeat your flags.
  ( cd "$REPO" && command codex exec resume --last \
      "${sandbox_resume[@]}" \
      -m "$MODEL" \
      -c model_reasoning_effort="$EFFORT" \
      ${fast_args[@]+"${fast_args[@]}"} \
      -o "$OUT" \
      - < "$P" )
else
  command codex exec \
    "${sandbox_fresh[@]}" \
    -m "$MODEL" \
    -c model_reasoning_effort="$EFFORT" \
    ${fast_args[@]+"${fast_args[@]}"} \
    -C "$REPO" \
    -o "$OUT" \
    - < "$P"
  # Fresh run completed: grant the single resume token.
  : > "$BUDGET_MARKER"
fi

echo "codex-run: last message written to $OUT" >&2

# --- status exit code (turns the report contract into a machine check) ----------
status="$(grep -m1 -E '^Status:' "$OUT" 2>/dev/null | sed -E 's/^Status:[[:space:]]*//' | tr -d '[:space:]' || true)"
case "$status" in
  DONE)                exit 0 ;;
  DONE_WITH_CONCERNS)  exit 10 ;;
  BLOCKED)             exit 20 ;;
  NEEDS_CONTEXT)       exit 21 ;;
  *) echo "codex-run: warning — no 'Status:' line in report (contract violation)." >&2; exit 0 ;;
esac
