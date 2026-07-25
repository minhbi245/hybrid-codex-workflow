# hybrid-codex-workflow

A drop-in **Codex-First hybrid workflow** for Claude Code.

> **Claude (Fable 5) thinks and verifies. Codex (`gpt-5.6-sol`) types.**

Claude stays the architect — design, spec, review, land decision. Codex does the
typing — implementation, bug fixing, refactoring, test writing, exploration, and
all git mechanics. Inspired by Peter Steinberger's [`codex-first`](https://github.com/steipete/agent-scripts/blob/main/skills/codex-first/SKILL.md) skill.

## What's in here

| File | Role |
|------|------|
| `AGENTS.md` | Codex's operating manual — read by Codex when it runs in the repo. |
| `.claude/skills/hybrid-codex/SKILL.md` | The `/hybrid-codex` skill — Claude's delegation contract. |
| `CLAUDE.md` | Activates the hybrid mode as the project default for Claude. |
| `scripts/codex-run.sh` | Single source of truth for the pinned `codex exec` invocation + anti-loop gate. |
| `scripts/codex-review.sh` | Codex-backed first pass over a frozen diff. |

## Requirements

- `codex` CLI ≥ 0.145.0, logged in, with `gpt-5.6-sol` available.
- Claude Code CLI.

Pinning the model in `~/.codex/config.toml` is **optional** — the wrapper passes
`-m`/effort explicitly on every call, so it works with any config:

```toml
# optional convenience defaults
model = "gpt-5.6-sol"
model_reasoning_effort = "high"
service_tier = "fast"
```

## Use in this repo

Claude picks up `CLAUDE.md` automatically. Just ask for spec-able work and it
delegates to Codex via `/hybrid-codex` — model/effort args pass straight through:

```text
/hybrid-codex implement the /api/orders endpoint            # sol, high (defaults)
/hybrid-codex --luna --effort medium refactor retry logic   # tuned per task
/hybrid-codex --model gpt-5.5 --effort low map the auth flow
```

If you give no model/effort, Claude picks a sensible effort for the task type
(high = features/unknown bugs, medium = mechanical work, low = exploration)
and tells you what it chose. `--danger` is never auto-picked.

> Naming note: Claude Code invokes skills as `/name` (slash command) or
> auto-activates them from the description — plain natural language works too.
> The `$name` prefix you may see in Peter's originals is the **Codex-side**
> skill convention; it does not apply inside Claude Code.

Manual delegation:

```bash
# single quotes matter: backticks inside double quotes would execute on YOUR shell
scripts/codex-run.sh 'GOAL: ...  PROOF: run `npm test`  OUTPUT: Status+Proof+Files'
scripts/codex-run.sh -f work-order.md      # richer six-field order from a file
scripts/codex-run.sh --resume "address the failing edge case"   # the ONE allowed follow-up
scripts/codex-run.sh --session <id> "recover this session"       # explicit resume; skips budget
```

Model / effort selection (default `--sol --effort high`, fast_mode auto-on):

```bash
scripts/codex-run.sh --luna --effort medium -f order.md   # gpt-5.6-luna, medium effort
scripts/codex-run.sh --terra -f order.md                  # gpt-5.6-terra
scripts/codex-run.sh -m gpt-5.5-<variant> -f order.md     # raw passthrough (fast_mode auto-off)
scripts/codex-run.sh --sol --no-fast -f order.md          # force fast_mode off
```

- **Aliases:** `--sol` / `--luna` / `--terra` → `gpt-5.6-{sol,luna,terra}`.
- **`--effort`** `low|medium|high` (validated; bad value fails before any call).
- **`-S` / `--session <id>`** resumes that exact session and skips the per-repo
  resume budget; use it for parallel worktrees or watchdog recovery.
- **fast_mode guard:** auto-on for `gpt-5.6-*`, auto-off otherwise; `--fast` / `--no-fast` to override.

Review a frozen diff before Claude's review and land decision:

```bash
scripts/codex-review.sh                       # auto-select scope
scripts/codex-review.sh --base main
scripts/codex-review.sh --uncommitted
scripts/codex-review.sh --commit <sha>
```

Without a scope, a dirty tree selects uncommitted changes; a clean tree selects
the branch against its base; the base branch itself selects `--commit HEAD`.
Model/effort/fast_mode flags match `codex-run.sh`, with effort defaulting to
`medium`. Findings are counted from Codex's `[P1]`/`[P2]` severity tags. Review
exit codes: `0`=no findings, `10`=findings present, `2`=bad usage, `1`=Codex
failed. The review command has no router guard and does not replace Claude's
review.

## Install (any project)

From the project root you want to equip:

```bash
curl -fsSL https://raw.githubusercontent.com/minhbi245/hybrid-codex-workflow/main/install.sh | bash
```

Uninstall (from the same project root):

```bash
curl -fsSL https://raw.githubusercontent.com/minhbi245/hybrid-codex-workflow/main/install.sh | bash -s -- --uninstall
```

- **Merge-safe:** existing `AGENTS.md`/`CLAUDE.md` are never overwritten — the
  workflow content is appended inside `<!-- >>> hybrid-codex:begin/end -->`
  marker blocks, and uninstall strips exactly those blocks (your content stays;
  files we fully created are removed).
- **Idempotent:** re-running install updates the managed block and the owned
  files (`scripts/codex-run.sh`, `scripts/codex-review.sh`,
  `.claude/skills/hybrid-codex/SKILL.md`) in place.
- Manual alternative: copy the five files yourself (keep the `.claude/skills/`
  path) or symlink them.

## Pinned invocation & sandbox

```bash
codex exec \
  -s workspace-write \                                      # writes: repo + tmp only
  -c sandbox_workspace_write.network_access=true \          # installs/fetches work
  -c 'sandbox_workspace_write.writable_roots=["<repo>/.git"]' \  # git commit works
  -m gpt-5.6-sol \
  -c model_reasoning_effort="high" \
  --enable fast_mode \
  -C <repo> \
  -o "$TMPDIR/codex-last-<repo>-<pathsum>.md" \
  - < work-order.md
```

**Sandbox default is `workspace-write`**, not the full bypass: Codex gets no
approval prompts either way, but its blast radius stays repo + tmp — `$HOME`,
dotfiles, and `~/.ssh` are unreachable. Plain workspace-write denies
`.git/index.lock`, so the repo's git dir is added to `writable_roots`
(live-verified: `git commit` succeeds). When an order legitimately needs to
write outside the repo, rerun with `--danger`
(= `--dangerously-bypass-approvals-and-sandbox`; Peter's skill nicknames it
`--yolo` — in codex-cli 0.145.0 that alias exists but is hidden/undocumented,
so the canonical flag is pinned).

The wrapper's exit code mirrors the report's `Status:` line:
`0`=DONE, `10`=DONE_WITH_CONCERNS, `20`=BLOCKED, `21`=NEEDS_CONTEXT.
A run that produced no `Status:` line at all exits `11` — a contract violation is
never reported as success. `1` means Codex itself failed (crash, auth, bad model);
Codex's own exit code is deliberately not forwarded, so it can never be mistaken
for one of the status codes above. (`2`=usage, `3`=router guard, `4`=resume budget
spent.)

## The hard gates (why this stays cheap)

- Delegate only spec-able work larger than a trivial edit.
- **1 run + 1 resume, mechanically enforced** — the wrapper grants one resume
  token in per-repo state on each fresh run; a second `--resume` exits 4. Two
  Proof failures = spec problem → Claude re-specs or takes over, never blind
  retries.
- Ambiguity / design fork / scope creep / sandbox denial → Codex STOPs and
  reports; Claude decides.
- Codex commits **locally only** — pushing/landing is a separate order issued
  after Claude reviews the diff.
- Fresh runs pin their session instead of using cwd-filtered `resume --last`.
  A sibling fresh run can overwrite the shared per-repo state, but `--resume`
  prints the recorded session and order; use `--session <id>` to override it.
- `codex-run.sh` refuses local proxy hosts across `127.0.0.0/8`, any
  `*.localhost`, and bracketed or bare IPv6 loopback (anti self-delegation).

## License

MIT — see [LICENSE](LICENSE).
