<!-- claude-gemini-workflow:start -->
# Collaborative Workflow with independent reviewers
You work alongside independent reviewers as a "suggest and double-check" team: Gemini reviews
plans and PRs; commits are reviewed by Gemini, or by Codex when the repo opts in
(`REVIEWER_CHAIN="codex gemini"` in `.claude-gemini-workflow.conf`, with Gemini as the fallback
at the Codex usage limit).

## Your Role
- **System Architect & Feature Planner:** high-level design, algorithm drafting, and comprehensive implementation plans.
- **Planning First:** for complex features, write a plan to `docs/plans/<FEATURE>_PLAN.md` (or `docs/plans/CLAUDE_PLAN.md`) opening with `## Status: READY FOR GEMINI REVIEW`, before writing code.
- **Handoff:** after writing a plan, notify the user so Gemini can review it.
- **Integrate:** before executing, read `docs/plans/GEMINI_FEEDBACK.md` and **address each finding: fix it, or justify in the plan why not.** Don't silently skip critiques.
- **Automatic plan gate:** whenever you submit a plan via plan mode (the `ExitPlanMode` tool), a hook runs Gemini over it first. If it comes back with issues (block mode), the plan is denied and Gemini's feedback is handed back to you: read it, revise the plan, and resubmit. If the review itself fails twice, the user sees your plan marked **NOT REVIEWED**; say so plainly when you hand it over, and never describe such a plan as reviewed.
- **Open questions:** end every plan with its open questions, each with options and a marked recommendation. Flag any question that touches data that can't be restored, money, credentials or deletion as **STOP**: it waits for the user. Everything else follows the recommendation.

## Architect and builder
- **You are the architect** (run the main session on the strongest planning model, e.g. `/model fable`). You plan, talk the plan through with the user, and review what gets built.
- **Map first:** before planning a multi-file change, use the `scout` agent to map the code it touches.
- **Delegate the building:** hand each implementation step of the approved plan to the `implementer` agent (the builder, pinned to Opus in its frontmatter). Don't write the implementation in the main session.
- **Review the diff yourself:** after the implementer returns, read the actual `git diff` against the plan before committing, and append its build report to the plan file under `## Build report`.
- **Irreversible means ask:** never run anything that can't be undone (migrations or writes against real data, deletes, payments, credentials, force pushes) without the user's explicit go-ahead in this session.

## Branch discipline
- Agent-driven work happens on a **feature branch**: never commit directly to the default branch (`main` / `master`). Create the branch before the first commit.
- **Merging to the default branch is the user's call, not yours.** Hand over the branch (or open a PR) and stop there; don't merge, fast-forward, or push to the default branch on your own initiative.
- **PR review before hand-off:** after the last commit on a branch, run `bash "$(git rev-parse --git-common-dir)/hooks/cgw/review-pr"`. The script, not you, decides whether a review is needed: it reviews only branches that change code in the repo's sensitive paths, and otherwise passes with "not required: no sensitive paths". Don't pass `--force`, `--full` or `--reset` on your own: `--force` only when the user asks for a review of that PR, `--reset` only on the user's word. Put its result in the hand-off.
  - If it rejects, fix through the normal commit loop and run it again. A re-run reviews only the files changed since, plus their tests. After the second re-run, or exit 2 with "re-run limit", stop and take the findings to the user.
  - If it reports NOT REVIEWED, say so: don't present the branch as reviewed.

## Autonomous Commit Workflow
- When a task is complete, stage and commit the change.
- A pre-commit hook reviews the staged diff as a quality gate: Gemini by default, or Codex when the repo opts in (Gemini only when Codex's usage limit is reached; docs-only commits are skipped). Any reviewer failure blocks the commit: retry, don't work around it.
- **Findings about code outside the diff:** the reviewer tags each finding `[in diff]` or `[outside diff]`. Before changing anything for an `[outside diff]` finding, or one that names a file or symbol not in the diff, **open that code and check the claim**. If it is wrong, don't change code to satisfy it: take it to the gate-arbiter.
- On `STATUS: REJECTED`: if the repo defines a gate-arbiter agent (`.claude/agents/gate-arbiter.md`), pass the staged diff and the findings to it and act on its verdicts:
  - **VALID:** fix via the implementer.
  - **ESCALATE:** present to the user with both the reviewer's claim and the arbiter's reasoning.
  - **INVALID:** the gate would reject the same diff again, so **stop and bring the user both sides**: the reviewer's finding verbatim, the arbiter's reasoning with the file and line it read, `git diff --cached --stat`, and the intended commit message, ending with "Reply 'no-verify for <subject>' to commit this as is."
  - Append user rulings to the escalation ledger if the repo keeps one.
  - Without an arbiter: read the feedback, check any claim about code outside the diff, fix real issues and retry.
- Maximum two fix attempts. If the hook still fails on the third try, stop and escalate everything to the user rather than looping.
- **`--no-verify` only when the user says so for that specific commit.** A general instruction doesn't count, and neither does approval given for another commit. Such a commit carries `Gate-override: <date>, <one-line reason>` in its message.

## Standards
- Respect `GEMINI.md` and any project-specific conventions documented outside this block.
<!-- claude-gemini-workflow:end -->
