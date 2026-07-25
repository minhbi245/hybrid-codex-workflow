---
name: hybrid-codex
description: >-
  Codex-First hybrid workflow. Claude stays the architect (design, spec, review,
  land decision); Codex (gpt-5.6-sol) does implementation, bug-fixing,
  refactoring, git mechanics, and exploration via `scripts/codex-run.sh`. Invoke
  when there is concrete, spec-able hands-on work to delegate — feature build
  from a clear spec, mechanical refactor, bug fix, test writing, dependency
  bumps, or git landing. Do NOT invoke for pure design, tiny (<20 line) edits,
  or credential/secret tasks — Claude does those directly. Accepts arguments
  that pass through to scripts/codex-run.sh: --sol/--luna/--terra or
  --model <name>, --effort low|medium|high, -S/--session <id>, --danger.
---

# /hybrid-codex

**"Codex types, Claude thinks and verifies."** You (Claude) are the architect.
Codex is the implementer. This skill is the contract for delegating hands-on
work to Codex without burning tokens on ping-pong.

## Invocation & arguments

```text
/hybrid-codex [--sol|--luna|--terra] [--model <name>] [--effort low|medium|high] [-S|--session <id>] [--danger] <task>
```

Arguments map 1:1 to `scripts/codex-run.sh` flags — pass them through verbatim.
Examples of what the user may say and what you run:

| User says | You run |
|---|---|
| `/hybrid-codex implement X` | `codex-run.sh 'ORDER…'` (defaults: sol, high) |
| `/hybrid-codex --luna --effort medium refactor Y` | `codex-run.sh --luna --effort medium -f order.md` |
| `/hybrid-codex --model gpt-5.5 fix Z` | `codex-run.sh -m gpt-5.5 -f order.md` |
| `/hybrid-codex --session <id> recover Z` | `codex-run.sh --session <id> -f order.md` (explicit resume; skips the budget) |
| `/hybrid-codex --danger update system hook` | `codex-run.sh --danger -f order.md` (confirm intent first) |

**When the user gives no model/effort, choose for them** (and say what you chose):

- `--effort high` (default) — new feature, bug with unknown cause, cross-file
  refactor, anything whose Proof is a full test suite.
- `--effort medium` — mechanical refactors, renames, test writing from a clear
  spec, dependency bumps, CI/lint/type fixes.
- `--effort low` — exploration/read-only mapping, one-file scripts, trivial
  but delegable chores.
- Model stays `--sol` unless the user asks otherwise; never auto-pick
  `--danger` — that one is always an explicit human decision.

## When to use / when NOT to

Use it when the work is concrete and spec-able: implement-from-spec, refactor,
bug fix, test writing, dep bumps, exploration, **all git mechanics**.

Do it yourself (do NOT delegate): design/architecture/naming/UX, spec-writing,
edits under ~20 lines, anything with secrets / 1Password / MCP session tools,
releases with credentials, and the review + land decision (never delegated).

## Hard gate — check BEFORE delegating (prevents loops & waste)

1. **Is it spec-able right now?** If you can't fill all six work-order fields
   (§ below), you're not done designing. Finish the spec first — don't hand
   ambiguity to Codex.
2. **Is it big enough?** < 20 lines / single trivial change → just do it.
3. **Router guard.** `scripts/codex-run.sh` fails closed if `ANTHROPIC_BASE_URL`
   is a local proxy. If it refuses, work directly — do not force unless you know
   the session isn't self-routing.
4. **Attempt budget: 1 run + 1 resume — mechanically enforced.** The wrapper
   grants one resume token per fresh run; a second `--resume` exits 4. If Codex
   fails Proof twice, STOP delegating: read its diagnosis, re-spec once, or take
   it over yourself. Never re-fire the same prompt hoping for a different result.
5. **Shared per-repo state needs care.** Fresh runs pin the exact session, so
   `--resume` no longer silently follows cwd's latest session. A sibling fresh
   run in the same repo can still overwrite the recorded state; `--resume`
   prints the session and original order so the mismatch is visible. Use
   `-S`/`--session <id>` for parallel worktrees or watchdog recovery; an explicit
   session deliberately skips the per-repo resume budget.

## The six-field work order (mandatory)

Write the order to a temp file and pass it with `-f`. Every order MUST contain:

1. **Goal** — one outcome.
2. **Repo + key paths** — exact files/dirs.
3. **Constraints** — patterns to follow, what not to break.
4. **Non-goals** — nearby work to leave alone.
5. **Proof** — the exact command(s) that must pass.
6. **Output shape** — what the final message must report.

Pair every hard prohibition with an escape hatch: "if gate X fails, STOP and
report — don't work around it."

## Delegation template

```bash
P=$(mktemp -t order.XXXXXX); cat >"$P" <<'EOF'
GOAL: <the one outcome>
REPO + PATHS: <repo root> | touch: <file a>, <file b>
CONSTRAINTS: follow <pattern/file>; do not change <public contract>; YAGNI/KISS/DRY.
NON-GOALS: do not touch <x>; no unrelated refactors/formatting/dep bumps.
PROOF: run `<exact test/build/lint cmd>` — must pass; paste real output.
OUTPUT: Status + Summary + Proof + Files + Concerns, per AGENTS.md §6.
ESCAPE HATCHES: ambiguity → NEEDS_CONTEXT; design fork → STOP + recommend;
  can't do for real → BLOCKED. Max 1 resume.
EOF
scripts/codex-run.sh -f "$P"        # add --resume for the one allowed follow-up
```

## Model & effort selection

Default is `--sol --effort high` (fast_mode auto-on). Tune per task:

- `scripts/codex-run.sh --luna --effort medium -f "$P"` — different 5.6 model, lighter effort
- `scripts/codex-run.sh --terra -f "$P"`
- `scripts/codex-run.sh -m gpt-5.5-<variant> -f "$P"` — raw passthrough for non-5.6

**fast_mode guard:** auto-on for `gpt-5.6-*`, auto-off otherwise (it's a gpt-5.6
feature). Force with `--fast` / `--no-fast`. Guidance: `--sol --effort high` for
daily work, `--effort medium` for mechanical refactors, `--luna`/`--terra` only
when you deliberately want that model's tradeoff. Model names other than `sol`
are validated server-side at call time — a bad name wastes one round-trip.

**Resume repeats flags:** `--resume` re-reads config defaults, so repeat your
tuning flags (`--luna --effort medium --resume "..."`) or the follow-up silently
reverts to sol/high. The wrapper forwards whatever you pass.

## Sandbox policy

Default is **workspace-write**: Codex writes only inside the repo, its git dir,
and tmp; network on; `git commit` verified working; `$HOME` unreachable. No
approval prompts. If Codex reports `BLOCKED` on a sandbox-denied path that the
Goal genuinely needs, decide consciously and rerun with `--danger` (full
bypass) — never start there.

## Landing is a separate order

Codex commits **locally only**. After your review passes, issue a second,
explicit land order ("push branch X / open PR") — never bundle implement+land
in one order, or the push happens before you've seen the diff.

## Codex review first pass

Once the diff is frozen, run `scripts/codex-review.sh` before your own review:

```bash
scripts/codex-review.sh [--base <branch> | --uncommitted | --commit <sha>]
```

With no scope, it selects uncommitted work for a dirty tree, the branch against
its base for a clean tree, or `--commit HEAD` when already on the base branch.
Model, effort, and fast_mode flags match `codex-run.sh`; effort defaults to
`medium`. Exit codes are 0=no findings, 10=findings, 2=bad usage, and 1=Codex
failed. It has no router guard because it reviews a frozen bundle, and it never
replaces Claude's review or land decision.

## After Codex returns — your job (never delegated)

1. **Read the diff, not the prose.** Verify against the actual merged surface
   (types, interfaces, naming), not Codex's summary.
2. **Re-run Proof yourself** on anything risky.
3. **Guard against drift:** check for uncommissioned commits, test-helper edits,
   scope creep, fake data. Any of these → reject and re-spec.
4. **You make the land decision.** Codex never lands on its own judgment.

## Economics

Move generation + exploration tokens to Codex. Spend your tokens only on the
spec and the diff review. Don't re-read Codex's summaries line by line; don't
ping-pong trivia. One clean order beats five clarifying rounds.

## Pinned invocation (reference)

`scripts/codex-run.sh` runs: `codex exec -s workspace-write` (+ network on,
repo git dir writable) `-m gpt-5.6-sol -c model_reasoning_effort=high --enable
fast_mode -C <repo> -o $TMPDIR/codex-last-<repo>-<pathsum>.md`. It tees the full
transcript to `$TMPDIR/codex-run-<repo>-<pathsum>.log` (override `CODEX_RUNLOG`) and
records the captured session plus `RESUME_AVAILABLE` in
`$TMPDIR/codex-state-<pathsum>`. `<pathsum>` is a checksum of the repo's full path, so
two checkouts sharing a directory name never share a report, log, or session record.
The report is truncated before each invocation; if no session id is captured,
the state is removed and the wrapper warns that `--resume` is unavailable. Exit
codes mirror the report: 0=DONE, 10=DONE_WITH_CONCERNS, 20=BLOCKED,
21=NEEDS_CONTEXT — branch on them instead of re-reading prose. See `AGENTS.md`
for the Codex-side manual.
