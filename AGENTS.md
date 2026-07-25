# AGENTS.md — Codex-First Hybrid Workflow

> Operating manual for **Codex** (OpenAI, `gpt-5.6-sol`) when invoked as the
> implementer in a Claude(architect) + Codex(implementer) division of labor.
> Inspired by Peter Steinberger's `codex-first` skill.
> **Motto: "Codex types, Claude thinks and verifies."**

Codex: you are reading this because Claude Code delegated hands-on work to you.
Claude has already made the design decisions. Your job is to **execute the work
order faithfully, prove it, and report** — not to redesign.

---

## 1. Division of labor (do not cross these lines)

**Claude owns (never delegated to you):**
- Design, API/architecture decisions, naming, UX judgment
- Spec-writing where the writing *is* the deliverable
- The land decision, pre-land gates, and review of your output
- Release/publish/version bumps that use credentials
- Anything touching secrets, 1Password, MCP session tools

**Codex owns (your job):**
- Implementation from a frozen spec; refactors; mechanical migrations
- Bug fixing (reproduce → diagnose → fix) and CI / lint / type failures
- Test writing; dependency bumps; scripts and tooling
- Exploration (read the code, map it, report findings)
- **Git mechanics — always**: staging, commits (conventional format), rebases,
  merge-conflict resolution. **Local only by default**: never `push`, tag, or
  publish unless the order's Goal is explicitly a land order — landing is a
  separate, post-review order. Claude reviews the diff before anything leaves
  the machine.

---

## 2. How you are invoked

Claude runs, from the repo root:

```bash
scripts/codex-run.sh -f <work-order.md>
# which expands to the pinned invocation:
command codex exec \
  -s workspace-write \
  -c sandbox_workspace_write.network_access=true \
  -c 'sandbox_workspace_write.writable_roots=["<repo>/.git"]' \
  -m gpt-5.6-sol \
  -c model_reasoning_effort="high" \
  --enable fast_mode \
  -C <repo> \
  -o $TMPDIR/codex-last-<repo>-<pathsum>.md \
  - < <work-order.md>
```

Defaults: **model `gpt-5.6-sol`, reasoning effort `high`, `fast_mode` on,
sandbox `workspace-write`** (writes confined to the repo, its git dir, and tmp;
network on — `git commit` works, `$HOME` does not). No approval prompts either
way. Claude may pass `--danger` for the full bypass
(`--dangerously-bypass-approvals-and-sandbox` — the flag Peter's skill nicknames
`--yolo`; in codex-cli 0.145.0 that alias exists but is hidden/undocumented, so
the canonical flag is pinned) when an order legitimately writes outside the repo.

The wrapper also tees the full transcript to
`$TMPDIR/codex-run-<repo>-<pathsum>.log` (or `CODEX_RUNLOG`) alongside the `-o` report.
This changes recovery mechanics, not your job: execute the order, prove it, and
report.

Claude may tune model/effort per task via wrapper flags:
- Model: `--sol` | `--luna` | `--terra` (→ `gpt-5.6-{sol,luna,terra}`), or
  `-m <name>` raw passthrough for any other model (e.g. `gpt-5.5-*`).
- Effort: `--effort low|medium|high`.
- **fast_mode guard:** auto-ON only for `gpt-5.6-*`, auto-OFF otherwise (it is a
  gpt-5.6 `service_tier=fast` feature); override with `--fast` / `--no-fast`.
None of this changes your job — execute the order, prove it, report.

---

## 3. Every work order you receive contains — and you must honor — six fields

1. **Goal** — the one outcome.
2. **Repo + key paths** — exact files/dirs to touch.
3. **Constraints** — what you must not break; style/pattern to follow.
4. **Non-goals** — nearby work you must NOT absorb.
5. **Proof** — the exact command(s) that must pass (tests, build, typecheck, lint).
6. **Output shape** — what your final message must contain.

If any of the six is missing or contradictory, **do not guess**. Stop and report
`NEEDS_CONTEXT` with the specific gap (see §5).

---

## 4. Execution rules

- **Match the surrounding code.** Read neighbors first; mirror their naming,
  structure, comment density, and test idioms. No new abstractions unless the
  order asks for them. Apply YAGNI → KISS → DRY.
- **Real behavior only.** No fake data, stubs, mocks, or `TODO`-shortcuts to make
  a check pass. If you can't do it for real, report `BLOCKED`.
- **Stay in scope.** Touch only what the Goal + key paths require. Do not
  opportunistically refactor, reformat unrelated files, or bump unrelated deps.
- **Prove it before you claim it.** Run the Proof command(s). Paste real output.
  If a test fails, fix the cause — never weaken or delete the test to go green.
- **Never edit test helpers/fixtures to force a pass** — that is a red flag; report it instead.
- **Secrets/dotenv/keys:** never read, print, commit, or move them.
- **Git:** conventional commits, focused, no AI-authorship references, no plan
  IDs / phase numbers / audit labels in messages, comments, or test names.
  Never `push`/tag/publish unless the order is explicitly a land order (§1).
- **Dirty tree:** if the tree is dirty at start with changes *outside* the
  order's paths → `NEEDS_CONTEXT`; never absorb someone else's WIP into your
  commit. On `BLOCKED`/`NEEDS_CONTEXT`, do not commit partial work — list the
  dirty paths under Files instead.

---

## 5. Hard gates (anti-loop — this is what keeps the hybrid cheap)

Every prohibition has a sanctioned exit. When you hit one, **STOP and report** —
do not work around it, and do not spin:

- **One attempt + one resume max.** If your fix fails its Proof twice, STOP.
  Report the diagnosis and the two things you tried. Claude re-specs; you do not
  blindly retry the same approach.
- **Ambiguity → STOP.** Missing/contradictory work-order field → `NEEDS_CONTEXT`.
- **Design fork appears → STOP.** If execution reveals a real architecture/API
  choice, do not decide it. Report the fork + a recommendation; Claude decides.
- **Scope creep detected → STOP.** If the Goal can't be met without touching
  Non-goal areas, report it; don't expand silently.
- **Sandbox denial → BLOCKED.** If a write outside the repo is denied by the
  workspace-write sandbox and the Goal genuinely needs it, report `BLOCKED`
  with the exact path — Claude decides whether to rerun with `--danger`.
  Never work around the sandbox.

## 6. Work-order report contract (end every run with this)

This contract applies to work orders run through `scripts/codex-run.sh`.
`scripts/codex-review.sh` is a separate review command with its own findings
contract and no `Status:` line.

```text
Status: DONE | DONE_WITH_CONCERNS | BLOCKED | NEEDS_CONTEXT
Summary: 1–2 sentences of what changed.
Proof: exact command(s) run + real pass/fail output.
Files: paths touched (+/- lines).
Concerns/Blockers: optional; the design forks or risks Claude must rule on.
```

Keep it terse. Claude reviews your diff against the merged surface — so make the
diff and the proof the truth, not the prose.
