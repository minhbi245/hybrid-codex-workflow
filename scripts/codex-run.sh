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
#   scripts/codex-run.sh --session <id> "follow-up"       # resume a SPECIFIC session
#
# Session pinning:
#   A fresh run records the session id codex printed, so --resume reattaches to that
#   exact session instead of `resume --last` (which is filtered only by cwd and would
#   silently follow any other codex run in this repo). --session/-S overrides the
#   recorded id for parallel worktrees or watchdog recovery, and skips the budget.
#   A killed or timed-out run records nothing (the state is dropped before handing off),
#   so --resume will refuse: recover the id with `grep -m1 '^session id:' <run log>`.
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
#   11=no Status line (contract violation)  1=codex itself failed
#   2=bad usage  3=self-delegation guard  4=resume budget spent
#
# Env overrides:
#   CODEX_MODEL         (default: gpt-5.6-sol)
#   CODEX_EFFORT        (default: high)
#   CODEX_REPO          (default: current dir)             working root for -C
#   CODEX_OUT           (default: $TMPDIR/codex-last-<repo>.md)
#   CODEX_RUNLOG        (default: $TMPDIR/codex-run-<repo>.log)  full run transcript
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
SESSION_ID=""  # set by --session to resume a specific session instead of the recorded one

# --- parse args ---------------------------------------------------------------
# A value flag given without its value must produce the documented usage error, not a
# `set -u` unbound-variable crash with a different exit code.
need_val() { [[ $# -ge 2 ]] || { echo "codex-run: '$1' needs a value (see --help)." >&2; exit 2; }; }
while [[ $# -gt 0 ]]; do
  case "$1" in
    --resume) RESUME=1; shift ;;
    -S|--session) need_val "$@"; SESSION_ID="$2"; RESUME=1; shift 2 ;;
    -f|--file) need_val "$@"; PROMPT_FILE="$2"; shift 2 ;;
    -C|--cd)   need_val "$@"; REPO="$2"; shift 2 ;;
    -m|--model) need_val "$@"; MODEL="$2"; shift 2 ;;
    --sol)   MODEL="gpt-5.6-sol";   shift ;;
    --luna)  MODEL="gpt-5.6-luna";  shift ;;
    --terra) MODEL="gpt-5.6-terra"; shift ;;
    --effort) need_val "$@"; EFFORT="$2"; shift 2 ;;
    --fast)    FAST="on";  shift ;;
    --no-fast) FAST="off"; shift ;;
    --danger)  DANGER=1; shift ;;
    -o|--out)  need_val "$@"; OUT="$2"; shift 2 ;;
    -h|--help) grep '^#' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    # Unknown flags are rejected: silently folding a typo'd flag (--effrot) into
    # the prompt would run the order with the wrong settings.
    -*) echo "codex-run: unknown flag '$1' (see --help)." >&2; exit 2 ;;
    *) PROMPT_TEXT="${PROMPT_TEXT:+$PROMPT_TEXT }$1"; shift ;;
  esac
done

# Per-repo defaults must be unique per repo PATH, not per directory name: two checkouts
# named `app` running concurrently would otherwise share a report and a run log, and the
# session id harvested from a shared log could be recorded against the wrong repo.
REPO_KEY="$(printf '%s' "$REPO" | cksum | cut -d' ' -f1)"
OUT="${OUT:-${TMPDIR:-/tmp}/codex-last-$(basename "$REPO")-$REPO_KEY.md}"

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
url_host() {  # url_host <url> -> lowercased host, brackets kept for IPv6
  local rest="${1#*://}" colons
  rest="${rest%%/*}"
  colons="${rest//[^:]/}"
  if [[ "$rest" == \[* ]]; then
    printf '%s' "${rest%%\]*}]" | tr '[:upper:]' '[:lower:]'    # [::1]:8080 -> [::1]
  elif [[ "${#colons}" -ge 2 ]]; then
    # Two or more colons and no brackets: a bare IPv6 literal. RFC 3986 requires
    # brackets, so this URL is malformed — but a guard that must fail closed cannot
    # hand a malformed loopback address a free pass, and the port cannot be split off
    # unambiguously here, so keep the whole thing and let the patterns below match.
    printf '%s' "$rest" | tr '[:upper:]' '[:lower:]'
  else
    printf '%s' "${rest%%:*}" | tr '[:upper:]' '[:lower:]'
  fi
}
if [[ -z "${HYBRID_CODEX_FORCE:-}" && -n "${ANTHROPIC_BASE_URL:-}" ]]; then
  host="$(url_host "$ANTHROPIC_BASE_URL")"
  # Whole 127.0.0.0/8, not just 127.0.0.1; `.localhost` resolves to loopback per
  # RFC 6761; bracketed and bare IPv6 loopback both appear in the wild.
  case "$host" in
    localhost|*.localhost|127.*|0.0.0.0|::1|::1:*|'[::1]')
      echo "codex-run: refusing — ANTHROPIC_BASE_URL points at a local proxy ($host)." >&2
      echo "codex-run: work directly instead, or set HYBRID_CODEX_FORCE=1 to override." >&2
      exit 3 ;;
  esac
fi

# --- delegation state (session id + resume budget) ------------------------------
# Why a recorded session id instead of `resume --last`: --last is filtered only by
# cwd, so ANY other codex run in this repo between the run and the resume — a manual
# invocation, a second agent node on the same directory — silently becomes the thing
# you resume. That failure is invisible and worse than an error. Pinning the id the
# fresh run actually printed makes recovery deterministic.
STATE="${TMPDIR:-/tmp}/codex-state-$REPO_KEY"
RUNLOG="${CODEX_RUNLOG:-${TMPDIR:-/tmp}/codex-run-$(basename "$REPO")-$REPO_KEY.log}"

state_get() { grep -m1 "^$1=" "$STATE" 2>/dev/null | cut -d= -f2- || true; }

# The state file is read field-by-field, never sourced — an order hint must not be
# able to execute anything.
state_write() {  # state_write <session-id> <resume-available> <order-hint>
  { printf 'SESSION_ID=%s\n' "$1"
    printf 'RESUME_AVAILABLE=%s\n' "$2"
    printf 'STARTED=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    printf 'ORDER_HINT=%s\n' "$3"
  } > "$STATE"
}

if [[ "$RESUME" -eq 1 ]]; then
  if [[ -n "$SESSION_ID" ]]; then
    # An explicit id is a deliberate act (parallel worktrees, watchdog recovery):
    # trust the caller and skip the per-repo budget, which cannot know about it.
    echo "codex-run: resuming explicit session $SESSION_ID" >&2
  else
    SESSION_ID="$(state_get SESSION_ID)"
    if [[ -z "$SESSION_ID" ]]; then
      echo "codex-run: no recorded session for $REPO — nothing to resume." >&2
      echo "codex-run: a killed or timed-out run leaves no record. Recover its session with:" >&2
      echo "codex-run:   grep -m1 '^session id:' \"$RUNLOG\"" >&2
      echo "codex-run: then rerun with --session <id>, or start a fresh run." >&2
      exit 4
    fi
    # 1 run + 1 resume. Two Proof failures mean the spec is wrong, not the typing:
    # Claude re-specs or takes over, never blind-retries.
    if [[ "$(state_get RESUME_AVAILABLE)" != "1" && -z "${HYBRID_CODEX_FORCE:-}" ]]; then
      echo "codex-run: resume budget spent for $REPO (1 run + 1 resume max)." >&2
      echo "codex-run: re-spec a fresh order or take the task over; HYBRID_CODEX_FORCE=1 overrides." >&2
      exit 4
    fi
    # Print what is being resumed: if a sibling session in this repo recorded the
    # state, the mismatch is visible here instead of corrupting the run silently.
    echo "codex-run: resuming session $SESSION_ID (started $(state_get STARTED))" >&2
    echo "codex-run:   its order began: $(state_get ORDER_HINT)" >&2
    # Consume the token in place so STARTED keeps pointing at the fresh run.
    # temp+mv rather than `sed -i`: the in-place flag needs an empty arg on BSD and
    # must not have one on GNU, and this script installs into projects on both.
    state_tmp="$(mktemp)"
    sed 's/^RESUME_AVAILABLE=1$/RESUME_AVAILABLE=0/' "$STATE" > "$state_tmp"
    mv "$state_tmp" "$STATE"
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

# Default sandbox: workspace-write with network on and the repo's git dir(s)
# writable (verified: `git commit` succeeds; plain workspace-write denies
# index.lock — and with it `git add`, not just the commit). Blast radius stays
# repo + tmp — no $HOME, no dotfiles.
# --danger switches to the full bypass, which codex's own help says is meant
# for externally sandboxed environments; use it only when an order must write
# outside the repo. (Peter's skill nicknames the bypass "--yolo" — in codex-cli
# 0.145.0 that alias exists but is hidden/undocumented, so we pin the canonical
# flag.)
# Resolve the git dir(s) rather than assuming "$REPO/.git". In a plain clone that
# assumption holds, but in a LINKED WORKTREE `.git` is a file and the real dirs both
# live under the main repo: the per-worktree dir (HEAD, index) and the common dir
# (objects, refs, config). Both sit outside $REPO, so the old hardcoded path made
# `git commit` fail under workspace-write in exactly the parallel-worktree setup the
# skill recommends. Verified locally: --git-common-dir returns a RELATIVE path in a
# plain clone and an absolute one from a worktree, hence the cd+pwd normalisation.
gitdirs=()
if wt_gitdir="$(cd "$REPO" && git rev-parse --absolute-git-dir 2>/dev/null)"; then
  gitdirs+=("$wt_gitdir")
  common_gitdir="$(cd "$REPO" && cd "$(git rev-parse --git-common-dir)" && pwd)"
  # Identical in a plain clone; a second entry only appears for a real worktree.
  [[ "$common_gitdir" != "$wt_gitdir" ]] && gitdirs+=("$common_gitdir")
else
  # Not a git repo, or git unavailable: keep the previous default so a non-git order
  # still runs instead of dying on sandbox setup.
  gitdirs=("$REPO/.git")
fi
if [[ -n "$DANGER" ]]; then
  sandbox_fresh=(--dangerously-bypass-approvals-and-sandbox)
  sandbox_resume=(--dangerously-bypass-approvals-and-sandbox)
  echo "codex-run: DANGER mode — full sandbox/approval bypass." >&2
else
  roots_json=""
  for d in "${gitdirs[@]}"; do roots_json+="${roots_json:+,}\"$d\""; done
  sandbox_common=(
    -c sandbox_workspace_write.network_access=true
    -c "sandbox_workspace_write.writable_roots=[$roots_json]"
  )
  sandbox_fresh=(-s workspace-write "${sandbox_common[@]}")
  # `exec resume` has no -s flag; the equivalent config key is sandbox_mode.
  sandbox_resume=(-c sandbox_mode="workspace-write" "${sandbox_common[@]}")
fi

# --- invocation -----------------------------------------------------------------
# Output is tee'd to a log so the session id line can be recovered afterwards, and
# stderr is folded in because codex prints its header (session id included) there on
# some paths. `|| rc=$?` keeps a non-zero codex exit from aborting the script under
# `set -e`: the session id and the report still have to be harvested, and a crashed
# run is exactly when a deterministic resume matters most.
echo "codex-run: model=$MODEL effort=$EFFORT fast_mode=$FAST sandbox=$([[ -n "$DANGER" ]] && echo bypass || echo workspace-write)" >&2
# Announce the run log BEFORE handing off, not after: tailing it to check on a background
# run, or recovering a session id from a run that was killed, both need the path while the
# run is still in flight — which is exactly when a message printed on completion is absent.
echo "codex-run: run log: $RUNLOG" >&2
# Truncate the report first: if codex dies before writing one, a leftover report from
# an earlier run would otherwise be parsed as this run's Status and turn a hard
# failure into a reported success.
: > "$OUT"
rc=0
if [[ "$RESUME" -eq 1 ]]; then
  # Tuning flags are forwarded on resume too: resume re-reads config.toml, so an
  # unflagged resume could silently revert model/effort. Repeat your flags.
  ( cd "$REPO" && command codex exec resume "$SESSION_ID" \
      "${sandbox_resume[@]}" \
      -m "$MODEL" \
      -c model_reasoning_effort="$EFFORT" \
      ${fast_args[@]+"${fast_args[@]}"} \
      -o "$OUT" \
      - < "$P" ) 2>&1 | tee "$RUNLOG" || rc=$?
else
  # Invalidate the recorded session BEFORE handing off. The state file is written only
  # after codex returns, so a killed or timed-out run would otherwise leave the PREVIOUS
  # run's session behind with its budget token intact — and a bare `--resume` would
  # reattach to the wrong session, which is the exact failure pinning exists to remove.
  # Dropping it first turns that silent misfire into the exit-4 message below, which
  # names the recovery.
  rm -f "$STATE"
  command codex exec \
    "${sandbox_fresh[@]}" \
    -m "$MODEL" \
    -c model_reasoning_effort="$EFFORT" \
    ${fast_args[@]+"${fast_args[@]}"} \
    -C "$REPO" \
    -o "$OUT" \
    - < "$P" 2>&1 | tee "$RUNLOG" || rc=$?

  # Record the session this run actually created, plus the single resume token.
  # Verified on codex-cli 0.145.0: the header line reads `session id: <uuid>`.
  sid="$(grep -m1 -E '^session id:' "$RUNLOG" 2>/dev/null | sed -E 's/^session id:[[:space:]]*//' | tr -d '[:space:]' || true)"
  hint="$(grep -m1 -E '[^[:space:]]' "$P" | cut -c1-100 || true)"
  if [[ -n "$sid" ]]; then
    state_write "$sid" 1 "$hint"
    echo "codex-run: session $sid recorded (resume with --resume, or --session $sid)" >&2
  else
    # No id means no deterministic resume. Say so rather than leaving a stale state
    # file that a later --resume would follow into the wrong session.
    rm -f "$STATE"
    echo "codex-run: warning — no 'session id:' line in output; --resume unavailable." >&2
  fi
fi

echo "codex-run: last message written to $OUT" >&2

# A codex-level failure (crash, auth, bad model) is a failure even if a partial report
# landed: codex's own exit code reflects codex, while the report's Status reflects the
# task. Masking the former with the latter would turn an auth error into a reported
# success via the no-Status fallback below.
# Normalised to 1, not passed through: the codes below (10/20/21) mean specific report
# statuses, so forwarding a raw codex rc that happens to land in that range would read
# as DONE_WITH_CONCERNS/BLOCKED/NEEDS_CONTEXT for a run that never reported at all.
# codex-review.sh collapses to 1 for the same reason — the two wrappers must agree.
if [[ "$rc" -ne 0 ]]; then
  echo "codex-run: codex exited $rc — treating as failure$([[ -s "$OUT" ]] && echo " (partial report kept at $OUT)")." >&2
  exit 1
fi

# --- status exit code (turns the report contract into a machine check) ----------
status="$(grep -m1 -E '^Status:' "$OUT" 2>/dev/null | sed -E 's/^Status:[[:space:]]*//' | tr -d '[:space:]' || true)"
case "$status" in
  DONE)                exit 0 ;;
  DONE_WITH_CONCERNS)  exit 10 ;;
  BLOCKED)             exit 20 ;;
  NEEDS_CONTEXT)       exit 21 ;;
  # A missing Status is a contract violation, never a success. Exiting 0 here would let
  # a run that died mid-report — or ignored the report contract outright — read as DONE
  # to any caller branching on the exit code, which is what the skill tells callers to do.
  *) echo "codex-run: error — no 'Status:' line in report (contract violation); see $OUT." >&2; exit 11 ;;
esac
