# claude-gemini-workflow configuration
# This file is sourced by the pre-commit hook. Copied to the repo root as
# `.claude-gemini-workflow.conf` at install time. Edit values to taste.

# Reviewer CLI command (must be on PATH). Swap to another review CLI here.
REVIEWER_CMD="gemini"

# Reviewer model. Used ONLY for the Claude<->Gemini review check.
# Leave empty to use the reviewer CLI's own default model.
# NOTE: the gemini CLI does NOT validate this: an unknown id silently falls
# back to a default, so only pin a confirmed-real model id.
# gemini-3.8-flash (stable, built for long-horizon software engineering) is the
# current strong, cheap reviewer. Confirm the CLI really runs it after changing.
REVIEWER_MODEL="gemini-3.8-flash"

# "block" = a STATUS: REJECTED review aborts the commit (exit 1).
# "warn"  = always print the review but never block the commit.
REVIEW_MODE="block"

# Strictness of the PLAN gate: the Claude Code ExitPlanMode hook that reviews a
# plan Claude generates BEFORE any code is written (the plan-mode analogue of the
# commit gate above). Uses the same REVIEWER_CMD / REVIEWER_MODEL as the commit
# gate, only the strictness is separate.
# "block" = a STATUS: REJECTED plan is denied and the feedback is fed back to
#           Claude to revise the plan before you see it.
# "warn"  = always print the review but never block the plan.
PLAN_REVIEW_MODE="block"

# Extra paths to withhold from the reviewed diff, on top of the hook's built-in
# defaults (lockfiles, node_modules, .next, apps/*/migrations). Generated and
# vendored files cannot be meaningfully reviewed, and a multi-minute review of a
# 300KB lockfile is how `--no-verify` becomes a habit.
# Entries are git pathspec globs, one per line, no `:(exclude,glob)` prefix:
#   REVIEW_EXCLUDE_EXTRA=(
#     'src/generated/**'
#     '**/*.snap'
#     '**/openapi.json'
#   )
# Withheld files are still committed; the reviewer is told what was withheld and
# why, so it does not read the gap as an omission.
# CAUTION: never exclude hand written schema migrations. They carry constraints
# and invariants that application code depends on and cannot restate, so they are
# among the most valuable files a reviewer can see. Anchor generated-migration
# patterns to the directory the generator owns.
REVIEW_EXCLUDE_EXTRA=()

# Replaces the built-in exclusion defaults outright, rather than adding to them.
# Leave unset unless you specifically want the defaults gone; REVIEW_EXCLUDE_EXTRA
# is the usual knob. An empty array here means "review everything".
# REVIEW_EXCLUDE=()

# Gemini refuses to run in an "untrusted" folder in headless/automated mode,
# exactly how the pre-commit hook calls it, which makes the review silently
# no-op. This file is sourced by the hook, so exporting the trust flag here makes
# the review invocation run. Affects the review call only. Comment out to opt out
# (then trust the folder once interactively by running `gemini` in the repo).
export GEMINI_CLI_TRUST_WORKSPACE=true
