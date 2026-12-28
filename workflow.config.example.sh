# claude-gemini-workflow configuration
# This file is sourced by the pre-commit hook. Copied to the repo root as
# `.claude-gemini-workflow.conf` at install time. Edit values to taste.

# Reviewer CLI command (must be on PATH). Swap to another review CLI here.
# This reviews every commit unless REVIEWER_CHAIN (below) opts into Codex.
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

# --- Codex at commit time (OPT-IN) -------------------------------------------
# Uncomment REVIEWER_CHAIN to review commits with Codex first. Gemini then
# reviews a commit ONLY when the Codex usage limit (your ChatGPT plan's) is
# reached. Any other Codex failure (timeout, error, signed out, unclear reply)
# BLOCKS the commit. Docs-only commits skip the commit review (and docs never
# trigger a PR review). Gemini stays the plan reviewer and the PR reviewer.
# Needs: npm install -g @openai/codex, then `codex login` (choose ChatGPT), and
# python3. Codex runs from an empty temp folder with every tool disabled, so it
# sees only the prompt, never the repo or .env files. Local only, no cloud.
# Every key in this block is commented out on purpose: install.sh appends only
# uncommented keys to an existing conf, so an upgrade never switches reviewers.
# REVIEWER_CHAIN="codex gemini"
# CODEX_MODEL="gpt-6.1-terra"
# CODEX_EFFORT="medium"
# CODEX_TIMEOUT_SECONDS="120"
# Treat the limit as reached at this 5-hour or weekly usage percent (default 100).
# CODEX_LIMIT_PERCENT="100"

# Gemini's model when it reviews as the Codex fallback, the PR reviewer or the
# plan reviewer. Defaults to REVIEWER_MODEL.
# GEMINI_MODEL="gemini-3.8-flash"

# Docs-only commits: skipped by the commit gate when Codex is in the chain
# (REVIEW_SKIP_DOCS_ONLY defaults to 1 then, 0 otherwise). A commit is docs-only
# when EVERY path matches DOCS_ONLY_PATTERNS. Files that steer the reviewers
# (GEMINI.md, CLAUDE.md, AGENTS.md, decisions.md, .claude/, templates/) are
# never docs-only, at any depth.
# REVIEW_SKIP_DOCS_ONLY=1
# DOCS_ONLY_PATTERNS=( '*.md' '**/*.md' '*.mdx' '**/*.mdx' '*.txt' '**/*.txt' '*.rst' '**/*.rst' 'LICENSE' )

# Sensitive areas: missing tests block a commit ONLY when the change affects
# sign-in and sign-up, permissions and tenancy, payments and seats, usage limits,
# saved data and migrations, account export and deletion, recordings, or
# scoring. Elsewhere they are a NOTE that never blocks. List your project's paths
# for each area as 'area|glob' so the reviewer doesn't have to guess (globs as in
# REVIEW_EXCLUDE_EXTRA). Files not listed may still be judged sensitive.
# REVIEW_SENSITIVE_PATHS=(
#   'sign-in|src/auth/**'
#   'permissions|src/access/**'
#   'payments|src/billing/**'
#   'saved data|migrations/**'
# )

# PR review: bash "$(git rev-parse --git-common-dir)/hooks/cgw/review-pr"
# Risk-based: Gemini reviews the branch's whole diff before merge only if it
# changes code under a REVIEW_SENSITIVE_PATHS glob (tests and docs don't count).
# An empty or missing list means EVERY PR is reviewed. --force reviews any PR.
# One prompt up to PR_REVIEW_PART_BYTES, otherwise parts that keep a file with
# its tests. After a rejection, re-runs cover only the files changed since, plus
# their tests, at most PR_REVIEW_MAX_RERUNS times; then the PR goes to the user.
# PR_REVIEW_BASE="origin/main"
# PR_REVIEW_PART_BYTES=400000
# PR_REVIEW_MAX_PART_BYTES=1500000
# PR_REVIEW_MAX_RERUNS=2
# Test files (changes only to these don't make a PR sensitive):
# REVIEW_TEST_PATTERNS=( '**/*.test.*' '**/*.spec.*' '**/*_test.*' '**/__tests__/**' '**/test/**' '**/tests/**' '**/e2e/**' )

# Plan gate timing. Claude Code cancels the hook at 300 s (and would then let the
# plan through), so the hook finishes inside this budget: attempt 1 gets up to
# PLAN_REVIEW_ATTEMPT_SECONDS, a retry gets the rest. If both fail, the plan is
# shown to you marked NOT REVIEWED.
# PLAN_REVIEW_BUDGET_SECONDS=270
# PLAN_REVIEW_ATTEMPT_SECONDS=170

# Hard limit for one Gemini review, in seconds (a timeout blocks the commit).
# REVIEW_TIMEOUT_SECONDS=1200
