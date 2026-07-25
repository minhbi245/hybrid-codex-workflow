#!/usr/bin/env bash
# codex-review.sh — Codex-backed review of a frozen diff. Companion to codex-run.sh.
#
# Why a separate script and not a codex-run.sh flag: `codex exec review` has a
# different contract. There is no six-field work order, no resume budget, no session
# to pin, and the output carries no `Status:` line — it emits `[P1]`/`[P2]` findings
# with file:line anchors. Folding that into codex-run.sh would mean parsing two
# unrelated output shapes behind one entry point.
#
# This does NOT replace Claude's review or the land decision. It is a cheap first
# pass that spends Codex tokens finding what a human or Claude would otherwise read
# the whole diff to notice.
#
# Usage:
#   scripts/codex-review.sh                       # auto: dirty tree -> uncommitted,
#                                                 # clean tree -> vs the base branch
#   scripts/codex-review.sh --base main
#   scripts/codex-review.sh --uncommitted
#   scripts/codex-review.sh --commit <sha>
#   scripts/codex-review.sh --base main "focus on the trust-key indexing"
#
# Model/effort flags mirror codex-run.sh:
#   --sol | --luna | --terra | -m <name> | --effort low|medium|high | --fast | --no-fast
#
# Exit codes:
#   0 = no findings   10 = findings present   2 = bad usage   1 = codex failed
#
# No router guard here, deliberately: reviewing a frozen bundle is not hands-on
# self-delegation, so it stays available even when codex-run.sh would refuse.
#
# Env overrides: CODEX_MODEL, CODEX_EFFORT, CODEX_REPO, CODEX_REVIEW_OUT
set -euo pipefail

MODEL="${CODEX_MODEL:-gpt-5.6-sol}"
EFFORT="${CODEX_EFFORT:-medium}"   # medium is enough for a diff read; high is for building
REPO="${CODEX_REPO:-$(pwd)}"
OUT="${CODEX_REVIEW_OUT:-}"
FAST="auto"
SCOPE=""            # --base <ref> | --uncommitted | --commit <sha>, resolved below
BASE=""
COMMIT=""
INSTRUCTIONS=""

# A value flag given without its value must produce the documented usage error (2), not a
# `set -u` unbound-variable crash that exits 1 and reads as "codex failed".
need_val() { [[ $# -ge 2 ]] || { echo "codex-review: '$1' needs a value (see --help)." >&2; exit 2; }; }
while [[ $# -gt 0 ]]; do
  case "$1" in
    --base)        need_val "$@"; SCOPE="base"; BASE="$2"; shift 2 ;;
    --uncommitted) SCOPE="uncommitted"; shift ;;
    --commit)      need_val "$@"; SCOPE="commit"; COMMIT="$2"; shift 2 ;;
    -C|--cd)       need_val "$@"; REPO="$2"; shift 2 ;;
    -m|--model)    need_val "$@"; MODEL="$2"; shift 2 ;;
    --sol)   MODEL="gpt-5.6-sol";   shift ;;
    --luna)  MODEL="gpt-5.6-luna";  shift ;;
    --terra) MODEL="gpt-5.6-terra"; shift ;;
    --effort)  need_val "$@"; EFFORT="$2"; shift 2 ;;
    --fast)    FAST="on";  shift ;;
    --no-fast) FAST="off"; shift ;;
    -o|--out)  need_val "$@"; OUT="$2"; shift 2 ;;
    -h|--help) grep '^#' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*) echo "codex-review: unknown flag '$1' (see --help)." >&2; exit 2 ;;
    *) INSTRUCTIONS="${INSTRUCTIONS:+$INSTRUCTIONS }$1"; shift ;;
  esac
done

# Keyed by the repo's full path, not its directory name: two checkouts both called `app`
# would otherwise overwrite each other's review and one of them would read the other's
# verdict. Same scheme as codex-run.sh's report and run log.
OUT="${OUT:-${TMPDIR:-/tmp}/codex-review-$(basename "$REPO")-$(printf '%s' "$REPO" | cksum | cut -d' ' -f1).md}"

case "$EFFORT" in
  low|medium|high) ;;
  *) echo "codex-review: invalid --effort '$EFFORT' (use low|medium|high)." >&2; exit 2 ;;
esac

# fast_mode is a gpt-5.6 feature; same guard as codex-run.sh.
if [[ "$FAST" == "auto" ]]; then
  if [[ "$MODEL" == gpt-5.6-* ]]; then FAST="on"; else FAST="off"; fi
fi
fast_args=()
[[ "$FAST" == "on" ]] && fast_args=(--enable fast_mode)

# Pick the scope the caller almost certainly meant: uncommitted work if the tree is
# dirty, otherwise the branch against its base. In the hybrid flow Codex commits
# locally, so the post-delegation review is normally the branch-vs-base case.
if [[ -z "$SCOPE" ]]; then
  if [[ -n "$(git -C "$REPO" status --porcelain 2>/dev/null)" ]]; then
    SCOPE="uncommitted"
  else
    # Resolve a base that actually exists. Defaulting straight to `main` sends
    # `--base main` at repos whose trunk is master/trunk/develop, and codex then fails
    # on a missing ref while the docs promise the no-argument form just works.
    # `|| true` matters: without origin/HEAD the pipeline fails, and under `set -e` a
    # failing command substitution in an assignment kills the script instead of falling
    # through to the candidate probe below.
    BASE="$(git -C "$REPO" symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null | sed 's#^origin/##' || true)"
    if [[ -z "$BASE" ]]; then
      for cand in main master trunk develop; do
        if git -C "$REPO" rev-parse --verify --quiet "$cand" >/dev/null 2>&1 ||
           git -C "$REPO" rev-parse --verify --quiet "origin/$cand" >/dev/null 2>&1; then
          BASE="$cand"; break
        fi
      done
    fi
    if [[ -z "$BASE" ]]; then
      echo "codex-review: cannot determine a base branch — pass --base <branch>." >&2
      exit 2
    fi
    # On the base branch itself, `--base <same branch>` is an EMPTY diff and codex
    # would truthfully report no findings about nothing. Review the last commit
    # instead — after a delegation that committed locally, that is the change.
    if [[ "$(git -C "$REPO" branch --show-current 2>/dev/null)" == "$BASE" ]]; then
      SCOPE="commit"; COMMIT="HEAD"; BASE=""
    else
      SCOPE="base"
    fi
  fi
  echo "codex-review: auto-selected scope '$SCOPE${BASE:+ $BASE}${COMMIT:+ $COMMIT}'." >&2
fi

scope_args=()
case "$SCOPE" in
  base)        scope_args=(--base "$BASE") ;;
  uncommitted) scope_args=(--uncommitted) ;;
  commit)      scope_args=(--commit "$COMMIT") ;;
esac

echo "codex-review: model=$MODEL effort=$EFFORT fast_mode=$FAST scope=$SCOPE${BASE:+ $BASE}${COMMIT:+ $COMMIT}" >&2

# Truncate first: a leftover review from an earlier run would otherwise survive a
# failed invocation and get counted as this run's verdict.
: > "$OUT"
rc=0
if [[ -n "$INSTRUCTIONS" ]]; then
  # Custom instructions go on stdin so quoting/backticks can never reach the shell.
  printf '%s\n' "$INSTRUCTIONS" | ( cd "$REPO" && command codex exec review \
    "${scope_args[@]}" -m "$MODEL" -c model_reasoning_effort="$EFFORT" \
    ${fast_args[@]+"${fast_args[@]}"} -o "$OUT" - ) || rc=$?
else
  ( cd "$REPO" && command codex exec review \
    "${scope_args[@]}" -m "$MODEL" -c model_reasoning_effort="$EFFORT" \
    ${fast_args[@]+"${fast_args[@]}"} -o "$OUT" ) || rc=$?
fi

# A nonzero codex exit is a failed review even when partial output landed: counting tags
# in a truncated response would report "no findings" for a review that never ran.
if [[ "$rc" -ne 0 ]]; then
  echo "codex-review: codex exited $rc — review failed$([[ -s "$OUT" ]] && echo " (partial output at $OUT)")." >&2
  exit 1
fi

echo "codex-review: review written to $OUT" >&2

# Findings are emitted as `- [P1] <title> — <file>:<lines>`; count the severity tags.
# Deliberately a count, not a severity ladder: inventing P1-vs-P2 exit codes would put
# a triage decision in a script instead of in the reviewer.
findings="$(grep -cE '\[P[0-9]\]' "$OUT" 2>/dev/null || true)"
findings="${findings:-0}"
if [[ "$findings" -gt 0 ]]; then
  echo "codex-review: $findings finding(s) — read $OUT before landing." >&2
  exit 10
fi
echo "codex-review: no findings." >&2
exit 0
