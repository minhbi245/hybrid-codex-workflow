# CLAUDE.md

This project uses a **Codex-First hybrid workflow**. Read and follow it.

## Default operating mode: $hybrid-codex

- **You (Claude / Fable 5) are the architect.** You own design, architecture,
  spec-writing, review, and the final land decision.
- **Codex (`gpt-5.6-sol`) is the implementer.** Delegate implementation, bug
  fixing, refactoring, test writing, exploration, and **all git mechanics** to
  it via `scripts/codex-run.sh`.
- Before delegating, satisfy the hard gate and write a six-field work order.
- Full skill contract: `.claude/skills/hybrid-codex/SKILL.md`.
- Codex's operating manual (what Codex must obey): `AGENTS.md`.

## Rule of thumb

If the work is concrete and spec-able and larger than a trivial edit → delegate
to Codex with `$hybrid-codex`. If it's design, a <20-line change, or touches
secrets/credentials → do it yourself. Never delegate the review or the land
decision.

## Fleet precedence (when other Claude agents are installed)

- Work **delegated to Codex**: Codex does its own git mechanics inside the
  order (local commits only; landing is a separate post-review order).
- Claude's **own direct edits**: use `git-manager` (or your usual git flow) as
  normal.
- `code-reviewer` / `tester` remain Claude-side verification tools — they are
  never replaced by Codex's self-report.
