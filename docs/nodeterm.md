# Running the hybrid workflow inside nodeterm

This note documents running this workflow inside nodeterm (a node-based terminal manager whose Agent nodes can launch Claude Code or Codex CLI directly) and is deliberately not installed into other projects, because it is irrelevant to anyone not using nodeterm.

1. **Codex stays headless.** Delegate through `scripts/codex-run.sh` as usual; do not run work orders through an interactive Codex agent node. That loses the `Status:`-derived exit-code contract, mechanically enforced resume budget, and pinned session id, while inverting the workflow's token economics: Claude must read a full interactive transcript instead of the small `-o` report. Codex agent nodes remain appropriate for exploration that needs no contract.

2. **The architect must be a Claude Code agent node, not the SDK Chat node.** The Chat node is not a PTY, so it has no shell tool and cannot invoke the wrapper.

3. **Exactly one committer.** nodeterm's source-control panel can stage, commit, push, and generate commit messages with its own agent, making it a third writer beside Codex. One click on Push bypasses the review-before-land rules. Keep git mechanics with Codex; [`AGENTS.md` §1](../AGENTS.md#1-division-of-labor-do-not-cross-these-lines) and [“Landing is a separate order”](../.claude/skills/hybrid-codex/SKILL.md#landing-is-a-separate-order) are canonical. Treat the panel and its diff view only as read-only review surfaces.

nodeterm's Codex status hook currently disables pre-existing `~/.codex` hooks; tracked upstream in [issue #51](https://github.com/eneskirca/nodeterm/issues/51), with [PR #52](https://github.com/eneskirca/nodeterm/pull/52) open, so a machine-local workaround is needed only until it merges.
