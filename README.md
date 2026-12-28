# claude-gemini-workflow

A portable, drop-in kit for the **"Claude plans → an independent model reviews"** collaboration
loop. Claude acts as architect/planner; a reviewer double-checks the _plans_, every _commit_ and,
before merge, the whole _PR_ when it touches a sensitive area. Gemini reviews everything by default. Optionally, Codex (signed in
with a ChatGPT plan) reviews commits, with Gemini as the fallback at the Codex usage limit: see
[Which reviewer runs when](#which-reviewer-runs-when).

## The loop

1. **Plan** — Claude writes an implementation plan to `docs/plans/<FEATURE>_PLAN.md` opening
   with `## Status: READY FOR GEMINI REVIEW`, then notifies you.
2. **Review** — Gemini verifies the plan against the real codebase as an _independent_ reviewer,
   focusing on what the author is blind to — architecture/system fit, requirement & edge-case
   gaps, integration/contract compatibility, and simpler alternatives — and writes critiques to
   `docs/plans/GEMINI_FEEDBACK.md` (opening with a `**Status: ...**` line + numbered **Fix:**
   items).
3. **Integrate** — Claude reads the feedback and folds it in before coding.

Two of these steps are also **enforced automatically**, so the loop holds even when nobody
remembers to run it:

- **Plan gate** — when Claude submits a plan in Claude Code's plan mode (the `ExitPlanMode` tool),
  a `PreToolUse` hook runs the reviewer over the plan _before_ you approve it. `STATUS: REJECTED`
  (in `block` mode) denies the plan and feeds the critique straight back to Claude to revise; in
  `warn` mode it just prints the review. Same reviewer, same rubric as step 2.
- **Commit gate** — on `git commit`, a pre-commit hook runs the reviewer over the staged diff and
  prints a pass/fail banner: a green **✓ REVIEW PASSED** with an itemized checklist of what was
  verified, or a red **✗ REVIEW FAILED** with actionable feedback. `STATUS: REJECTED` aborts the
  commit; Claude fixes and retries — at most twice, then it stops and hands everything to you
  rather than looping. (Color shows only on an interactive terminal.) The gate **fails closed**:
  a missing reviewer, an error, a timeout or a reply without a clear `STATUS` blocks the commit.

A third review is run by Claude rather than a hook:

- **PR review** — before asking you to merge, Claude runs
  `bash "$(git rev-parse --git-common-dir)/hooks/cgw/review-pr"`. The script decides from the
  repo's sensitive-path list whether a review is needed: if the branch changes code in a sensitive
  area, Gemini reviews the whole diff, split into parts only when it is large; otherwise it passes
  with "not required". See [PR review](#pr-review).

**Optional — arbitration.** A rejected gate doesn't mean the reviewer was right. If the repo has a
`.claude/agents/gate-arbiter.md` agent (the installer seeds one), Claude routes the findings there
first. The arbiter judges each finding **cold** — it didn't write the code and has no conversation
context — against the diff and the repo, and returns a per-finding verdict:

- **VALID** → Claude fixes it, using the arbiter's precise fix description.
- **INVALID** → the finding is wrong, with the evidence that refutes it. The gate would reject the
  same diff again, so Claude **stops and brings you both sides**: the reviewer's finding verbatim,
  the arbiter's reasoning with the file and line it read, the diff summary and the intended commit
  message. Only if you say so **for that commit** does it commit with `--no-verify`, recording
  `Gate-override: <date>, <reason>` in the message.
- **UNCERTAIN** → **escalated to you**, with both the reviewer's claim and the arbiter's reasoning.

**Findings about code outside the diff.** The commit reviewer sees only the diff, so it tags each
finding `[in diff]` or `[outside diff]`. Many wrong rejections come from the second kind: a claim
about a caller or a definition the reviewer could not see. On such a finding the hook tells
Claude to **open that code and check the claim before changing anything**, and to take a wrong
claim to the arbiter instead of changing code to satisfy it.

The template carries an **undismissable concerns** placeholder: fill it with your repo's critical
domains (data integrity, auth, money, migrations, public contracts — whatever applies), and
findings touching them can only be fixed or escalated, never dismissed. Findings are classified by
practical effect rather than wording, and ties break toward escalation. If the repo keeps a
`decisions.md` at its root, the arbiter reads it first and won't re-escalate what you've already
ruled on. This is why the reviewer scaffold insists each finding be specific and evidence-anchored:
it has to survive being judged by someone who wasn't there.

## Architect, builder, reviewer

The kit also splits the Claude side into roles, so the expensive planning model only plans and
the code is written by a model pinned for building:

| Role | Who | Model |
| --- | --- | --- |
| Architect: plans, talks it through with you, reviews the diff | main Claude Code session | your strongest planner (e.g. `/model fable`) |
| Scout: maps the code before planning | `.claude/agents/scout.md` | `haiku` |
| Builder: implements one plan step, runs tests, reports back | `.claude/agents/implementer.md` | `opus` |
| Plan gate | Gemini, via the `ExitPlanMode` hook | `GEMINI_MODEL` / `REVIEWER_MODEL` |
| Commit gate | Gemini, or Codex when opted in (Gemini at the Codex limit) | `REVIEWER_MODEL`, `CODEX_MODEL` |
| PR review | Gemini, via `review-pr` | `GEMINI_MODEL` / `REVIEWER_MODEL` |
| Arbiter: judges rejected-gate findings cold | `.claude/agents/gate-arbiter.md` | inherits the session's |
| Final say on STOP and ESCALATE items, merging | you | |

One session runs the whole loop: scout maps, the architect writes the plan with its open
questions (each with a recommendation; irreversible ones flagged **STOP**), the plan gate reviews
it, you answer only the STOP items, the architect hands each step to the implementer, reviews the
diff, and commits through the commit gate. Plans, feedback and build reports live in
`docs/plans/`, so nothing is copied between tools by hand.

The installer seeds `implementer.md` and `scout.md` only if they don't exist. To change a model,
edit the `model:` line in the agent's frontmatter.

## Which reviewer runs when

| Review | Default install | With Codex opted in (`REVIEWER_CHAIN="codex gemini"`) |
| --- | --- | --- |
| Plan (`ExitPlanMode` hook) | Gemini | Gemini |
| Commit (pre-commit hook) | Gemini, every commit | **Codex**, every commit except docs-only; **Gemini only when the Codex usage limit is reached** |
| PR, before merge (`review-pr`) | Gemini, if the PR changes code under `REVIEW_SENSITIVE_PATHS` (every PR when the list is empty) | Same |

Codex is **off unless you turn it on**. A conf that never mentions `REVIEWER_CHAIN` keeps
reviewing every commit with `REVIEWER_CMD` exactly as before, and upgrading the kit never turns
Codex on: its settings ship commented out.

### Codex at commit time (opt-in)

Why: Codex is fast at commit review (seconds rather than minutes), it runs on a ChatGPT plan you
may already pay for, and a different model from the one reviewing your plans and PRs catches
different mistakes.

**Set it up** on each machine that commits:

```bash
npm install -g @openai/codex    # the Codex CLI
codex login                     # choose "Sign in with ChatGPT"; no API key needed
codex login status              # should say: Logged in using ChatGPT
```

It also needs `python3`. Then uncomment in `.claude-gemini-workflow.conf`:

```sh
REVIEWER_CHAIN="codex gemini"
# optional: CODEX_MODEL="gpt-6.1-terra"  CODEX_EFFORT="medium"  CODEX_TIMEOUT_SECONDS="120"
```

Re-run `install.sh` and it checks `python3`, the Codex CLI and the sign-in for you.

**What Codex can see: only the prompt.** The hook runs `codex exec` from a fresh, empty temp
folder, with no user config, a read-only sandbox, and the shell, code-mode, web, MCP, plugin,
browser and sub-agent tools all disabled. The read-only sandbox alone is not enough: with its
tools on, Codex can still `cat` files outside its folder. If Codex reports any tool use anyway
(for example after an update re-enables one), the review is void and the commit is blocked. It
runs locally; the hook never uses Codex cloud.

**When a review doesn't come back clean:**

| Codex outcome | What happens |
| --- | --- |
| `STATUS: APPROVED` | commit allowed |
| `STATUS: REJECTED` | commit blocked; never retried on Gemini |
| **Usage limit reached** | banner `Codex limit reached (…), reviewing with the next reviewer`; **Gemini reviews** and its verdict decides. A Gemini error or timeout blocks |
| Codex rerouted to another model | treated as the limit: Gemini reviews, so a model you didn't choose never approves a commit |
| Anything else: timeout (`CODEX_TIMEOUT_SECONDS`, default 120 s), error, signed out, unknown model, unclear reply, a tool call | **commit blocked**, with the cause and its fix (e.g. `codex login`) |

**At the Plus limit.** Before each review the hook asks Codex for your plan's 5-hour and weekly
usage (`codex app-server`, `account/rateLimits/read`). If either is at the limit (or at
`CODEX_LIMIT_PERCENT`), the commit goes straight to Gemini. If the check can't answer, Codex is
tried anyway, and a limit error from the run itself (usage-limit codes, HTTP 429, "rate limit")
also falls back to Gemini. Nothing is ever waved through: the fallback still reviews, and with no
fallback configured the commit blocks. Commit reviews resume on Codex once the window resets.

**Docs-only commits** skip the commit review when Codex is in the chain. Docs never trigger a PR
review either, so a pure docs change isn't reviewed at all. That's deliberate: the patterns below
keep anything that steers behaviour out of "docs".
- A commit is docs-only when every path matches `DOCS_ONLY_PATTERNS`, which lists file extensions
  only (`*.md`, `*.mdx`, `*.txt`, `*.rst`, `LICENSE`), so code or a schema under `docs/` is still
  reviewed.
- Files that steer the reviewers are never docs-only, at any depth: `GEMINI.md`, `CLAUDE.md`,
  `AGENTS.md`, `decisions.md`, `.claude/` and `templates/`.

### What every reviewer is told

- **Missing tests block only in sensitive areas:** sign-in and sign-up, permissions and tenancy,
  payments and seats, usage limits, saved data and migrations, account export and deletion,
  recordings, scoring. Anywhere else an untested change gets a `NOTE:` bullet (shown in yellow)
  and does not block. List your project's paths per area in `REVIEW_SENSITIVE_PATHS` so the
  reviewer doesn't have to guess.
- **Deleted files are listed** (`=== FILES DELETED BY THIS CHANGE ===`), so a test that expects a
  file gone isn't mistaken for a broken one. A commit that only deletes files is reviewed on what
  it removes.
- **Each finding is tagged** `[in diff]` or `[outside diff]` (see arbitration above).

### PR review

Run it after the last commit on a branch, before the merge:

```bash
bash "$(git rev-parse --git-common-dir)/hooks/cgw/review-pr"            # base: origin/HEAD, origin/main, …, main
bash "$(git rev-parse --git-common-dir)/hooks/cgw/review-pr" --base origin/develop
bash "$(git rev-parse --git-common-dir)/hooks/cgw/review-pr" --comment  # also post the summary on the PR (gh)
bash "$(git rev-parse --git-common-dir)/hooks/cgw/review-pr" --force    # review even with no sensitive path
```

- **Risk-based: the script decides, never the agent.**
  - A review runs only if the branch changes code matching a `REVIEW_SENSITIVE_PATHS` glob, and
    the script prints which files triggered it.
  - Changes only to tests (`REVIEW_TEST_PATTERNS`) or docs (`DOCS_ONLY_PATTERNS`) don't count, even
    under a sensitive path.
  - Otherwise it prints `not required: no sensitive paths` and exits 0.
  - **No list, or an empty one, means every PR is reviewed.**
  - You can ask for a review of any PR: Claude then runs it with `--force`.
- **Re-runs after a rejection are scoped and capped.**
  - The next run reviews only the files changed since the rejected commit, plus their tests (a test
    file in the PR with the same stem), and passes the earlier findings to the reviewer.
  - At most `PR_REVIEW_MAX_RERUNS` (default 2) re-runs. After a second re-run rejects, the summary
    says the PR goes to you, and a third run is refused (exit 2) without calling the reviewer.
  - `--full` makes a re-run cover the whole PR (it still counts). `--reset` clears the branch's
    count; use it only when you decide to.
  - Running again with no new commits since a rejection exits 1 at once, with no reviewer call.
  - Approval clears the state. Rewriting the branch's history starts over.

- **What it reviews:** the branch's diff from its merge base, with the same withheld-file,
  deleted-file and referenced-file handling as the commit gate.
- **How it splits:** up to `PR_REVIEW_PART_BYTES` (default 400 KB) goes in one prompt. A larger PR
  is split into parts that keep related files together: `login.ts` and `login.test.ts` share a
  part, and a file is never cut in half. Every part gets the full list of changed files and is
  told not to reject for a test or caller that the list shows is elsewhere in the PR.
- **Verdict:** the PR passes only if every part is approved. A part that errors or times out is
  retried once, then reported **NOT REVIEWED**.
- **Exit status:** 0 passed or not required, 1 rejected, 2 not reviewed or re-run limit reached.
- **Summary:** saved to `.git/claude-gemini-workflow/pr-review-<sha>.md`.
- **Who merges:** the PR review never merges anything. Merging stays your call.

**Cost.** The PR review is the only paid Gemini use once Codex reviews commits, and only PRs that
touch a sensitive path pay it. Per reviewed PR it costs about:

```
parts × (part diff bytes + ~26 KB of instructions and context) × ~0.74 tokens/byte  × input price
+ parts × ~3,700 output and thinking tokens                                        × output price
```

From 1 January 2027, `gemini-3.8-flash` costs $1.50 per million input tokens and $7.50 per million
output tokens, thinking included. At those prices a 100 KB PR is about $0.17, and a 1 MB PR (three
parts) about $1.30. Re-runs after fixes cost the same again.

### Plan gate: never passes silently

- **Timing:** the hook is registered with a 300 s timeout. It gives the review up to 170 s and, on
  a timeout, error or unclear reply, **retries once** within a 270 s budget. It finishes before
  Claude Code's own limit, because a hook Claude Code cancels lets the plan through as if
  reviewed.
- **When both attempts fail** (or the reviewer or `jq` is missing), the plan is shown to you with
  **NOT REVIEWED** at the top and the cause:
  - the hook writes the banner into the plan file before reviewing, so even a cancelled hook
    leaves it there
  - it asks Claude Code to prompt you (`permissionDecision: "ask"`) with the reason
  - a warning message is shown alongside

  You decide knowingly; nothing is blocked and nothing passes unmarked.

## What it catches, in practice

A worked example is more convincing than a description, so here is one from this
repository's own history.

Commit `f91655f` rewrote punctuation across the two hooks. The edit was applied with
`perl … > file.tmp && mv file.tmp file`, an ordinary enough way to rewrite a file — except
that the temp file is created with default permissions, so the `mv` replaced two `755`
hooks with `644` ones. The diff read as a pure punctuation change. Nothing failed: the
author had checked the rewrite with `bash -n` and a grep, and both said it was fine.

The gate rejected it:

```
✗ hooks/pre-commit file mode regression: Changing the file permission mode from
  executable (100755) to non-executable (100644) will prevent Git from executing this
  pre-commit hook during commits, silently disabling the commit gate.
  Fix: Revert the file mode change of hooks/pre-commit to maintain 100755.
```

Shipping that would have installed non-executable gates into every repository that ran
`install.sh` afterwards, and the failure mode is the worst kind: git skips a hook it cannot
execute without saying anything, so every later commit would have gone through unreviewed
while looking exactly like a commit that passed. The person least likely to spot it is the
one who wrote it, which is the whole premise of an independent reviewer.

Note what the reviewer read to find it. Nobody told it to check file modes; it was in the
diff header, and it noticed.

## Known failure mode: at-token expansion

**Fixed in the hooks, documented here because the symptom is so misleading.**

The reviewer CLI expands at-prefixed tokens into file paths before the model
sees the prompt. The reviewer then reads code that was never written, and
reports on it honestly and with complete confidence.

Reproduce it in one command, with no repository involved beyond a file or two
to expand into:

```bash
printf 'Echo this line back EXACTLY:\n\nconst re = /^[^@\\s]+@[^@\\s]+$/ and @media (min-width: 768px)\n' | gemini
```

Unfixed, the reply comes back mangled, with each at-token replaced by a path to
some file in the working directory:

```
const re = /^[^ @docs/some-file.md]+@[^ @docs/some-file.md]+$/ and @src/collections/Media.ts (min-width: 768px)
```

**Why it matters more than it looks.** A TypeScript codebase is full of
at-tokens: scoped packages, path aliases, JSDoc tags, decorators. CSS has
at-rules. So most real diffs arrive corrupted. In one 18KB diff the reviewer
rejected a correct email regex as broken and claimed every alias import had a
leading space, while the code compiled cleanly throughout.

**It also explains hangs.** An expanded token can pull whole files into the
prompt, so a diff that looks small arrives enormous. The same 18KB diff took 57
seconds raw and 13 seconds neutralised, and larger ones spun at 100% CPU for
forty minutes.

**The fix**, in `neutralise_at()` in both hooks: a word joiner (U+2060) after
each at-sign. It stops the token matching and is invisible to the model, which
still reads `@media` as `@media`. Applied to the diff body, the withheld list,
the plan body and the GEMINI.md standards, since all four carry at-tokens.

If you see the reviewer confidently describing code that does not match what is
on disk, check this first, and check the file before acting on the finding.

## Editing the hooks

Two things bite when modifying `hooks/*`:

**Preserve the mode.** Rewrite in place with `perl -i`, or `chmod +x` afterwards. See above
for what happens otherwise.

**macOS still ships bash 3.2**, and the hooks target it deliberately. Under `set -u`,
expanding an empty or unset array is an error, and `${arr+set}` resolves against element 0,
so an explicitly empty `arr=()` cannot be told apart from an unset one that way. Both have
been hit here in practice, in the exclusion list and again in a consumer's own check. Use
`${arr[@]+"${arr[@]}"}` for every array expansion, and `declare -p arr` when you need
"declared but empty" to differ from "never set". Testing only on a modern bash surfaces
neither.

**Run the tests** with macOS's own bash: `/bin/bash tests/run.sh` (or name tests:
`bash tests/run.sh T8 T13`). They use stub `codex`, `gemini` and `gh` binaries, so they cost
nothing; `CGW_LIVE=1` adds one real Codex review.

## Install

**1. Get the kit** — clone it once to a stable location outside any single project:

```bash
git clone https://github.com/majstorjames/claude-gemini-workflow ~/tools/claude-gemini-workflow
# update later with:  git -C ~/tools/claude-gemini-workflow pull
```

**2. Install into a repo** — from inside the git repo you want to add the workflow to:

```bash
cd /path/to/your-repo
bash ~/tools/claude-gemini-workflow/install.sh --dry-run   # preview — writes nothing
bash ~/tools/claude-gemini-workflow/install.sh             # apply
```

The installer is **non-destructive**:

- Your existing `CLAUDE.md` / `GEMINI.md` are never overwritten — the scaffold is injected
  between `<!-- claude-gemini-workflow:start -->` / `:end` markers (replaced on re-run, appended
  if absent). Originals are backed up to `*.bak`.
- Plan templates, the config file, and any pre-existing `pre-commit` hook are backed up / only
  created if missing.
- `.claude/agents/gate-arbiter.md` is created only if absent — an existing one is left completely
  alone, so the concerns you wrote into it survive every upgrade.
- Re-running is idempotent.

## Applying to other repositories

The kit is self-contained: the installer targets **the git repo of your current directory** and
reads its templates/hook from **its own folder**. So the single central clone from the Install
step above can install into any number of repos — just `cd` into each one and run its
`install.sh`:

```bash
cd /path/to/other-repo
bash ~/tools/claude-gemini-workflow/install.sh --dry-run   # preview
bash ~/tools/claude-gemini-workflow/install.sh             # apply
```

**Alternative — vendored per repo:** clone the kit _into_ a repo (e.g. under `tools/`) and run it
locally, so the workflow travels with that project:

```bash
cd /path/to/other-repo
git clone https://github.com/majstorjames/claude-gemini-workflow tools/claude-gemini-workflow
bash tools/claude-gemini-workflow/install.sh
```

Each install is non-destructive and idempotent, and adds a `.gitignore` block for its own local
artifacts automatically. After installing, remember to:

- edit `.claude-gemini-workflow.conf` for the reviewer CLI / model / mode;
- ensure the reviewer CLI (e.g. `gemini`) is installed, **authenticated**, and — for Gemini —
  able to **trust this folder** (see [Prerequisites & trust](#prerequisites--trust));
- fill in the **undismissable concerns** placeholder in `.claude/agents/gate-arbiter.md` with your
  repo's critical domains (the installer reminds you when it creates the file);
- undo file edits via the `*.bak` files; bypass a review with `git commit --no-verify` (see
  [Bypass](#bypass)).

The installer also **checks for the reviewer CLI** at the end. If `gemini` is missing it offers
to install it (`npm install -g @google/gemini-cli`); pass `--yes` to auto-confirm in
non-interactive use. `claude` itself is **not** checked or installed — no script invokes it; it's
how you *drive* the workflow, not a runtime dependency of the commit gate.

### Opting out / retiring

If a repo decides to retire the workflow, make that decision stick against future installer runs:
create `.claude-gemini-workflow.disabled` at the repo root with a one-line reason (ideally a
pointer to the decision doc), and remove the hooks per [Uninstall](#uninstall). From then on every
`install.sh` run against that repo — including `--dry-run` — is a no-op: it prints the reason and
exits before touching any file, so a habitual re-run can't silently reinstate the workflow.
Delete the sentinel file to re-enable installs.

## Configure

Installed to the repo root as `.claude-gemini-workflow.conf`:

```sh
REVIEWER_CMD="gemini"    # the commit reviewer; any CLI that reads a prompt on stdin (for Codex, use REVIEWER_CHAIN)
REVIEWER_MODEL=""        # empty = use the CLI's default model; set (e.g. "gemini-3.8-flash") to pin one
REVIEW_MODE="block"      # commit gate: "block" = reject aborts commit; "warn" = review only
PLAN_REVIEW_MODE="block" # plan gate: "block" = reject denies + revises the plan; "warn" = review only
export GEMINI_CLI_TRUST_WORKSPACE=true   # let Gemini run in this folder headlessly (see below)
```

> The reviewer model is for the **review check only** — it does not touch your app's own LLM
> configuration.

Everything else is optional and ships commented out in the example config, with an explanation
of each:
- **Codex:** `REVIEWER_CHAIN`, `CODEX_MODEL`, `CODEX_EFFORT`, `CODEX_TIMEOUT_SECONDS`,
  `CODEX_LIMIT_PERCENT`.
- **Gemini:** `GEMINI_MODEL`, the model when Gemini is the fallback, PR or plan reviewer.
- **Docs-only commits:** `REVIEW_SKIP_DOCS_ONLY`, `DOCS_ONLY_PATTERNS`.
- **Sensitive areas:** `REVIEW_SENSITIVE_PATHS`.
- **PR review:** `PR_REVIEW_BASE`, `PR_REVIEW_PART_BYTES`, `PR_REVIEW_MAX_PART_BYTES`,
  `PR_REVIEW_MAX_RERUNS`, `REVIEW_TEST_PATTERNS`. Which PRs are reviewed comes from
  `REVIEW_SENSITIVE_PATHS`.
- **Plan gate timing:** `PLAN_REVIEW_BUDGET_SECONDS`, `PLAN_REVIEW_ATTEMPT_SECONDS`.
- **Timeouts and context:** `REVIEW_TIMEOUT_SECONDS`, `REVIEW_CONTEXT_MAX_BYTES`,
  `REVIEW_REFERENCED_FILES`.

The hook invokes the reviewer as `"$REVIEWER_CMD" [-m "$REVIEWER_MODEL"]` with the prompt piped on
stdin — the `-m` flag is only passed when `REVIEWER_MODEL` is non-empty, so an empty value lets the
CLI choose its own default model. Gemini runs with **no tools** for the commit and PR reviews (a
system-settings file loaded only for the review call), so it reviews only what it is given; files
the diff imports but does not change are added as read-only context.

## Prerequisites & trust

The reviewer CLI must be **installed and authenticated** on the machine that commits. For the
default reviewer that's the [Gemini CLI](https://github.com/google-gemini/gemini-cli):

```bash
npm install -g @google/gemini-cli   # or run without installing: npx @google/gemini-cli
gemini                              # once, to sign in
```

The installer also **requires** these, and stops without changing anything if one is missing:
- [`jq`](https://jqlang.github.io/jq/), used to merge the plan hook into
  `.claude/settings.local.json` and to read the plan from the `ExitPlanMode` payload
- `timeout` (or `gtimeout`; older macOS: `brew install coreutils`)
- `perl`

With Codex opted in it also checks `python3`, `codex` and `codex login status` (see
[Codex at commit time](#codex-at-commit-time-opt-in)).

**Workspace trust.** Gemini refuses to run in an "untrusted" folder in the headless/automated
mode the hooks use, so in an untrusted repo the review errors and the commit is **blocked** with
`REVIEW DID NOT RUN`. Fix it either way:

- **Config (default):** the seeded `.claude-gemini-workflow.conf` exports
  `GEMINI_CLI_TRUST_WORKSPACE=true`. The hook sources the conf, so this makes the review call run.
  Comment the line out to opt out.
- **Interactive:** run `gemini` in the repo once and accept the trust prompt.

> **Upgrading an existing install:** `git pull` the kit and re-run `install.sh`. It refreshes the
> hooks (and their helpers in `.git/hooks/cgw/`), raises the plan hook's timeout to 300 s, and the
> marked `CLAUDE.md` / `GEMINI.md` blocks, and **appends any config keys the kit has
> gained** (e.g. `PLAN_REVIEW_MODE`) to your `.claude-gemini-workflow.conf` — backing it up to
> `.claude-gemini-workflow.conf.bak` first. Your existing **values are never changed** (a key
> that's already set, even if commented out, is left alone), so you only edit a value when you want
> to override its default. Agent files (`.claude/agents/*.md`) are never overwritten; to pick up a
> newer arbiter template, compare `templates/agents/gate-arbiter.template.md` with yours by hand.

## Troubleshooting

**✗ REVIEW DID NOT RUN, commit BLOCKED.** The commit gate **fails closed**: if the reviewer CLI
errors, times out or answers without a clear `STATUS`, the commit is blocked rather than let
through unreviewed. (The plan gate instead shows the plan marked **NOT REVIEWED**; see
[Plan gate](#plan-gate-never-passes-silently).) The hook reads the reviewer's stderr and names the
likely cause; the ones seen in practice:

| Symptom in stderr | Cause | Fix |
|---|---|---|
| `API_KEY_INVALID` / `API key not valid` | invalid or not-yet-propagated API key | check `GEMINI_API_KEY`; if the key is new, wait a few minutes and retry |
| `UNAUTHENTICATED` / `ACCESS_TOKEN_TYPE_UNSUPPORTED` | CLI not authenticated, or a stale credential | run `gemini` interactively and re-select the auth method |
| trust / untrusted-folder wording | workspace not trusted | see [Prerequisites & trust](#prerequisites--trust) |
| `CODEX REVIEW FAILED` mentioning login / 401 | Codex signed out | `codex login`, choose ChatGPT |
| `CODEX REVIEW TIMED OUT` | no answer within `CODEX_TIMEOUT_SECONDS` | retry; a timeout is not a limit, so it doesn't fall back |
| `CODEX USED A TOOL, review void` | a Codex update re-enabled a tool | check the `--disable` flags in `hooks/cgw/lib.sh` against `codex features list` |

**`AQ.`-prefixed keys are valid.** Google's current API-key format starts with `AQ.`, not the older
`AIza`. Don't rotate a key just because of its prefix. A freshly created key can be rejected for a
few minutes before it propagates, so retry the identical invocation before concluding it's bad.

**Multiple `gemini` installs shadow each other.** A Homebrew and an npm install can sit on the same
PATH at different versions, so the one you tested interactively isn't the one the hook runs.
`which -a gemini` reveals it — keep exactly one.

**OAuth may be unavailable.** Google-account (OAuth) sign-in for individuals can be blocked pending
the Antigravity migration. API-key auth is the reliable path for the hooks.

**`git pull` on a kit clone aborts over `.gitignore`.** An older install edited the kit's own
tracked `.gitignore`. Run `git checkout -- .gitignore` and pull again; current installs detect the
kit's own repo and skip that step.

## Bypass

```bash
git commit --no-verify                         # skip the commit gate for one commit
```

This is a **user-authorized** escape hatch, not an agent one: the Claude scaffold instructs Claude
never to reach for `--no-verify` on its own — only when you say so **for that specific commit**
(typically after the arbiter ruled a finding wrong and Claude showed you both sides). A general
instruction, or approval given for another commit, doesn't count.
A gate Claude can silently skip is not a gate. When Claude can't get past the reviewer, the
intended outcome is escalation to you, not a bypass.

For the **plan gate**: set `PLAN_REVIEW_MODE="warn"` in `.claude-gemini-workflow.conf` to make it
review-only, or remove the `ExitPlanMode` entry from `.claude/settings.local.json` to disable it.

## Uninstall

Restore the `*.bak` files, delete `.claude-gemini-workflow.conf`, and remove
`.git/hooks/pre-commit` (or restore `pre-commit.bak`) and `.git/hooks/cgw/`. For the plan gate, remove
`.claude/hooks/plan-review` and the `ExitPlanMode` entry from `.claude/settings.local.json`. For
arbitration, delete `.claude/agents/gate-arbiter.md` — with no arbiter present, Claude falls back
to reading the reviewer's feedback directly.

To make the removal permanent, also create a `.claude-gemini-workflow.disabled` sentinel at the
repo root with a one-line reason — future `install.sh` runs then no-op instead of reinstalling
(see [Opting out / retiring](#opting-out--retiring)).

## Contents

```
install.sh                     one-command installer (--dry-run supported)
workflow.config.example.sh     default reviewer CLI / model / mode
hooks/pre-commit               the commit review-gate hook (git)
hooks/plan-review              the plan review-gate hook (Claude Code ExitPlanMode)
hooks/cgw/                     installed beside the hook as .git/hooks/cgw/:
  lib.sh                       shared code: config, prompt rules, reviewers, verdicts
  referenced-files.sh          adds files the diff imports as read-only context
  codex-events.py              reads Codex's JSON events: ok / limit / tool used / error
  codex-limits.py              reads the ChatGPT plan's Codex usage before a review
  review-pr                    the PR review (run by Claude before handing over a branch)
tests/run.sh                   test suite with stub reviewers (bash tests/run.sh)
templates/
  CLAUDE.section.md            planner scaffold (Claude side)
  GEMINI.section.md            reviewer scaffold (Gemini side)
  agents/gate-arbiter.template.md  arbiter agent that adjudicates failed-gate findings
  agents/implementer.template.md   builder agent (Opus) that implements one plan step
  agents/scout.template.md         read-only code-mapping agent (Haiku)
  docs/plans/*.template.md     plan + feedback skeletons

seeded in your repo (create-if-missing):
decisions.md                   escalation ledger — gate dispute rulings the arbiter reads first
```

## License

[MIT](LICENSE) — free to use, modify, and distribute.
