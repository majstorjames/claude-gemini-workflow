# Plan: Codex at commit, Gemini per PR, and a plan gate that never passes silently

## Status: APPROVED BY GEMINI (revision 3.1, round 2); BUILT on `feat/codex-reviewer`, awaiting the owner's go

Revision 3.1, 28 Dec 2026. It folds in all 8 findings of Gemini's review of revision 2, the 5 findings of
its first review of revision 3, and the owner's rulings of 28 Dec. This file is tracked in a **public** repository, so it describes the
kit only. Trial evidence from private projects, per-project path lists and cost figures are kept
outside this repository.

### Rulings in force

| # | Ruling |
|---|---|
| R1 | **Codex is an explicit opt-in.** An install that doesn't ask for it behaves exactly as today |
| R2 | **Commit gate:** every commit **except docs-only** goes to Codex at `medium` effort. Gemini reviews a commit only when Codex's usage limit is reached |
| R3 | **Any Codex failure other than the usage limit blocks the commit** |
| R4 | **PR review:** each PR gets one review of its whole diff **by Gemini before merge**, split into parts when it is large |
| R5 | **Plan gate:** stays on Gemini. On a timeout or error, **retry once inside the hook**. If it still fails, **show the user the plan with "NOT REVIEWED" at the top**. No state file |
| R6 | Missing tests block **only** in sensitive areas: sign-in and sign-up, permissions and tenancy, payments and seats, usage limits, saved data and migrations, account export and deletion, recordings, scoring. Elsewhere it is a `NOTE:` |
| R7 | The reviewer sees the files a commit deletes |
| R8 | A finding about code outside the diff: **Claude checks that code before changing anything** |
| R9 | A finding the arbiter rules wrong **goes to the user with both sides**. `--no-verify` only when the user says so **for that commit** |

### Gemini's revision-2 findings and where they are addressed

| # | Finding | Where |
|---|---|---|
| 1 | Installer upgrade would switch existing installs to Codex | Phase 1, "Opt-in"; test T1 |
| 2 | Helper scripts hard-coded to a repo-tracked path | Phase 0, "Helper location"; T12 |
| 3 | No prerequisite checks (`timeout`, `python3`, Codex sign-in) | Phase 6; T15 |
| 4 | Tool tripwire as a text grep | Phase 1, tripwire row; T6 |
| 5 | Stateless loop guard; settings timeout left at 60 s | Phase 5 (retry inside one run, no state); installer updates the timeout |
| 6 | Codex timeout and limit matching | Phase 1 timeout row; Phase 2 limit detection; T3, T5 |
| 7 | "Commit as is" after an arbiter ruling can't work | Phase 3, arbiter section (R9) |
| 8 | Delete-only commits skip review | Phase 3, deleted files; T9 |

### Gemini's revision-3 findings (round 1) and where they are addressed

| # | Finding | Where |
|---|---|---|
| 3.1 | Path-order splitting separates code from its tests and callers; hunk splits break files | Phase 4, "Splitting" and "Part rubric"; T13 |
| 3.2 | `review-pr` path breaks in linked worktrees; helper search misses `$HOOK_DIR` | Phase 0 `cgw_helper`; Phase 4 "How it runs"; T12 |
| 3.3 | `docs/**` lets code and schemas skip review; `decisions.md` and nested steering files not protected | Phase 1, docs-only; T8 |
| 3.4 | `origin/<default branch>` is not resolvable everywhere | Phase 4, "Base"; T13 |
| 3.5 | `updatedInput` must not invent a `planFilePath` | Phase 5, step 2; T14 |

Round 2 approved with three suggestions, all adopted:
- **Generic stems:** in PR grouping, a generic basename (`index`, `types`, `mod`, `main`, `utils`, `default`) is keyed with its parent directory (`auth/index`).
- **Plan text from the file:** `plan-review` reads the plan text from `planFilePath` when `plan` is empty.
- **Codex temp folder:** removed right after the Codex call, with the `EXIT` trap kept as a fallback.

---

## Context

**Why Codex at commit time.** Trials on a private project's real commit history sent Codex
(`gpt-6.1-terra`, signed in with ChatGPT Plus) the exact prompts Gemini had received.
- **Speed:** about 9 s per review at `medium` effort; Gemini 3.8 Flash took 130 to 236 s on some
  of the same prompts.
- **Accuracy:** each reviewer caught real bugs the other let through, and Codex repeated none of
  Gemini's checked false alarms.
- **Plus usage:** about 0.25% of the 5-hour window per review. A busy day of commit reviews fits
  inside the Plus limit.

**Why Gemini per PR.** A second model on the whole change catches what the commit-time reviewer
misses and sees docs-only commits that skipped the commit gate. One review per PR keeps the paid
Gemini cost bounded. The cost scales with PR bytes: parts per PR × (part bytes + about 26 KB
overhead) × 0.735 tokens per byte at the input rate, plus about 3,700 output and thinking tokens
per part at the output rate.

**Facts that shape the design** (verified on Codex CLI 0.180.0):
1. **The read-only sandbox does not keep Codex out of files.** With tools on, Codex read a canary
   file outside its folder. Turning off `shell_tool` and `code_mode_host`, and loading no user
   config, stopped it, including against an adversarial prompt.
2. **`codex exec --json` writes events only** (`thread.started`, `turn.*`, `item.*`), not the
   prompt. A harmless `error` item ("code-mode host is disabled") appears in every locked-down
   run.
3. **Limits are readable.** `account/rateLimits/read` over `codex app-server` returns the 5-hour
   and weekly `usedPercent`, `rateLimitReachedType` and `ordinaryUsageAllowed`.
4. **An unknown model fails loudly** (exit 1). Codex can also "automatically switch … due to usage
   limits", so the reported model has to be checked.
5. **Hiding deletions causes false rejections.** With `--diff-filter=ACMR`, a reviewer told a
   test expects a file gone, but not shown that the file was deleted, rejects the change.
6. **Claude Code's own hook timeout lets the tool call through.** A cancelled `ExitPlanMode` hook
   shows the plan as if reviewed. Claude Code re-reads the plan file at `planFilePath` after hooks
   run, so a changed `plan` in `updatedInput` is ignored when that field is present.

---

## Phase 0: Bring the kit's hook up to the hardened version

### Files: `hooks/pre-commit`, `hooks/referenced-files.sh` (new), `install.sh`
The kit's hook still fails open when the reviewer is missing or errors, and has no timeout, no
tool lock-down and no referenced-files context. A hardened version that has all four runs in a
downstream install. Port it here first, as its own commit, with project-specific comments removed:
- **Fails closed** when the reviewer is missing, errors or returns no clear `STATUS`.
- **Timeout:** `REVIEW_TIMEOUT_SECONDS` (default 1200) through `timeout -k 15`. A timeout blocks.
- **Gemini runs with no tools:** a system settings file whose allowlist names no real tool and
  allows no MCP server, loaded only for the review call.
- **Referenced files:** `referenced-files.sh` lists relative JS/TS imports on added lines that
  resolve to files outside the diff, within a byte budget, as read-only context.
- **Linked worktrees:** the conf falls back to the main checkout's copy; scratch goes in the
  per-worktree git dir.

**Helper location (finding 2).** The downstream copy hard-codes
`$ROOT/scripts/hooks/referenced-files.sh`. Other repos don't have that directory, so the context
would silently vanish. The hook resolves helpers relative to itself:

```bash
HOOK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
cgw_helper() {   # first match wins: beside this script, in cgw/ under it, then a repo-tracked copy
  for d in "$HOOK_DIR" "$HOOK_DIR/cgw" "$ROOT/scripts/hooks"; do
    [ -f "$d/$1" ] && { printf '%s\n' "$d/$1"; return 0; }
  done
  return 1
}
```

- `install.sh` copies every helper into `$(git rev-parse --git-common-dir)/hooks/cgw/`, so linked
  worktrees share it, and makes the executables `chmod +x`.
- A helper that the active configuration needs but that can't be found **blocks** the commit,
  naming the paths it looked in. It never silently degrades.

## Phase 1: Codex as the commit-gate backend (opt-in)

### File: `hooks/pre-commit`
`run_reviewer <backend>` gives back `ok`, `limit`, `error` or `timeout`, plus the reply text.
Prompt building and verdict parsing are shared.

**Opt-in and backward compatibility (finding 1).** `install.sh` appends any *uncommented* key
from `workflow.config.example.sh` that an existing conf lacks, so an upgrade could have switched
everyone to Codex.
- `workflow.config.example.sh` carries the Codex keys **commented out**. The installer's key scan
  matches only `^KEY=` and `^export KEY=`, so commented keys are never appended.
- The hook computes `REVIEWER_CHAIN="${REVIEWER_CHAIN:-$REVIEWER_CMD}"`. A conf with only
  `REVIEWER_CMD="gemini"` behaves exactly as today.
- A test runs `install.sh` over an existing Gemini-only conf and asserts that no Codex key was
  added and the hook calls Gemini only.

```bash
# --- Codex (opt-in) ---------------------------------------------------------
# Uncomment to review commits with Codex first, falling back to Gemini ONLY when
# the Codex usage limit is reached. Needs `codex login` (ChatGPT) and python3.
# REVIEWER_CHAIN="codex gemini"
# CODEX_MODEL="gpt-6.1-terra"
# CODEX_EFFORT="medium"
# CODEX_TIMEOUT_SECONDS="120"
# CODEX_LIMIT_PERCENT="100"
```

**The Codex call:**

```bash
EMPTY="$(mktemp -d)"; trap 'rm -rf "$EMPTY"' EXIT
(cd "$EMPTY" && "$TIMEOUT_BIN" -k 10 "${CODEX_TIMEOUT_SECONDS:-120}" codex exec \
   --ephemeral --ignore-user-config --ignore-rules --skip-git-repo-check \
   -s read-only -c 'approval_policy="never"' --web-search disabled --no-subagents \
   --disable shell_tool --disable code_mode_host --disable plugins --disable apps \
   --disable browser_use --disable browser_use_external --disable computer_use \
   --disable image_generation --disable multi_agent --disable goals \
   -m "$CODEX_MODEL" --effort "$CODEX_EFFORT" --json -C "$EMPTY" \
   -o "$SCRATCH/codex-last.txt" - < "$PROMPT_FILE" > "$SCRATCH/codex.jsonl" 2> "$ERR_FILE")
```

| Decision | Choice | Why |
|---|---|---|
| Isolation | Empty `mktemp -d`; shell and code mode off; `--ignore-user-config` | Fact 1. It also keeps a user's own Codex MCP servers out |
| Timeout (finding 6) | Its own `CODEX_TIMEOUT_SECONDS`, default **120 s**. A timeout **blocks** (R3) | Codex took 33 s at most in the trials. The 1,200 s Gemini limit would freeze a hung commit for 20 minutes |
| Tool tripwire (finding 4) | `hooks/cgw-codex-events.py` parses `codex.jsonl` **as JSON events**. Any `item.started` or `item.completed` whose `item.type` is `command_execution`, `mcp_tool_call`, `file_change` or `web_search` voids the review, and the commit is **blocked**. Items of type `error` are ignored. No text grep | Fact 2 |
| Verdict | Read from the `-o` last-message file; same `STATUS:` contract; unclear means **blocked** | Unchanged contract |
| Model | `CODEX_MODEL`; an unknown id exits 1, so **blocked** | Fact 4 |
| At-neutralising | Applied for both backends | Harmless for Codex, needed for Gemini |
| Local only | Never `--cloud` or `--env`; a test asserts it | Diffs never leave for a cloud task |

**Docs-only commits skip the commit review (R2).**
- **Defined:** every staged path (added, changed, renamed or deleted, both sides of a rename)
  matches `DOCS_ONLY_PATTERNS`. The default lists **extensions only**, with no whole-directory
  wildcard, so code, `package.json` or an `openapi.json` under `docs/` is still reviewed:
  `'*.md' '**/*.md' '*.mdx' '**/*.mdx' '*.txt' '**/*.txt' '*.rst' '**/*.rst' 'LICENSE'`.
- **Never docs-only, whatever they match**, matched by **basename at any depth**:
  - `GEMINI.md`, `CLAUDE.md`, `AGENTS.md`
  - `decisions.md`, the escalation ledger the arbiter reads
  - anything under a `.claude/` or `templates/` directory

  These files steer the reviewers and agents themselves. A commit touching any of them is
  reviewed.
- **The skip says so:** `[cgw] docs-only commit (N files): no commit review; the PR review covers
  it.`
- **When it applies:** the skip is on when `REVIEW_SKIP_DOCS_ONLY=1`. That defaults to 1 when the
  chain includes Codex, and to 0 otherwise, so Gemini-only installs keep today's behaviour.

## Phase 2: Fallback and blocking (R2, R3)

| Codex outcome | Result |
|---|---|
| `STATUS: APPROVED` | allowed |
| `STATUS: REJECTED` | **blocked**. Never retried on Gemini |
| Usage limit | banner "Codex limit reached (5h N%), reviewing with Gemini", then Gemini's verdict decides. A Gemini error or timeout **blocks** |
| Anything else: timeout, unclear verdict, tripwire, signed out, network, unknown model | **blocked**, with the cause and its fix |
| A model other than `CODEX_MODEL` reported for the turn | treated as a **limit**, so Gemini reviews |

**Detecting the limit (finding 6):**
1. **Preflight.** `hooks/cgw-codex-limits.py`, with a 10 s timeout, reads `account/rateLimits/read`
   through `codex app-server`. It returns `limit` when:
   - `rateLimitReachedType` is set, or
   - `ordinaryUsageAllowed` is false, or
   - the 5-hour or weekly `usedPercent` is at or above `CODEX_LIMIT_PERCENT`.

   If the preflight itself fails, Codex is tried anyway.
2. **After a failed run.** `cgw-codex-events.py` reads the `turn.failed` and `error` events in
   `codex.jsonl` **and** the stderr file. It matches, case-insensitively:
   - the codes `usageLimitExceeded`, `rateLimitExceeded` and `usage_limit_reached`
   - `429`, `quota`, `usage limit`, `rate limit` and `limit reached`

   A match means `limit`. That is safe under R3, because a limit goes to Gemini, which still
   reviews: nothing is waved through. An error matching nothing **blocks**.
3. **Still unconfirmed:** the real Plus-limit payload hasn't been observed. Two fixtures pin the
   classification: the code-name form and the HTTP-429 text form. The first real limit gets
   recorded into the test set.

## Phase 3: What the commit reviewer sees and how it judges

### Deleted files (R7, finding 8)
- **Every commit with deletions** gets an `=== FILES DELETED BY THIS COMMIT ===` section:
  - The names come from `git diff --cached --name-only --diff-filter=D`, and withheld patterns
    still apply.
  - It carries the instruction: "these files no longer exist after this commit; code and tests
    that expect them gone are consistent with the change".
  - The withheld-file list includes deletions too.
- **Delete-only commits are reviewed, not skipped.** "Nothing to review" now means no non-withheld
  added, changed or renamed content **and** no non-withheld deletions.
  - A delete-only commit goes to the reviewer with the deletion list and the removed content
    (`git diff --cached --diff-filter=D`), up to `REVIEW_CONTEXT_MAX_BYTES`.
  - Over that budget, the files are listed by name, marked "content omitted for size".
- **Docs-only deletions** follow the docs-only rule.

### Missing tests (R6)
The rejection rule in the prompt (and in the `GEMINI.md` template) becomes:

> Missing tests are grounds to REJECT only when the change affects a sensitive area: **sign-in and
> sign-up; permissions and tenancy; payments and seats; usage limits; saved data and migrations;
> account export and deletion; recordings; scoring.** For any other untested change, add a bullet
> starting `- NOTE:` and do not reject for it.

- **Path hints.** `REVIEW_SENSITIVE_PATHS` is a conf array of `'area|glob'` entries. The prompt
  gets a line naming the staged files that fall in each area, so the model doesn't guess. Files
  outside the list may still be judged sensitive from their content: the list helps, it doesn't
  limit. Each project fills in its own list. The example config shows the format with generic
  globs.
- **Rendering.** `NOTE:` bullets show under APPROVED and don't block.

### Findings about code outside the diff (R8)
- **Reviewer:** each finding starts with `[in diff]` or `[outside diff]`. The second means the
  claim depends on code the reviewer cannot see.
- **Hook:** on REJECTED, when any finding is tagged `[outside diff]`, the hook prints:
  > `[cgw] A finding is about code outside the diff. Before changing anything, open that code and
  > check the claim. If it is wrong, do not change code to satisfy it: take it to the
  > gate-arbiter.`
- **Claude:** `templates/CLAUDE.section.md` carries the same rule as a standing instruction. It
  also covers untagged findings that name a file or symbol not in the diff.

### The arbiter, and when `--no-verify` is allowed (R9, finding 7)
`templates/agents/gate-arbiter.template.md` and `templates/CLAUDE.section.md`:
- The arbiter reads the code the finding names, then rules **VALID** or **INVALID**. ESCALATE
  stays for the undismissable concerns it already has.
- **VALID:** fix it. The normal loop.
- **INVALID:** **stop.** The same diff would be rejected again, so neither a fix nor a re-commit
  makes sense. Claude presents the dispute to the user and appends it to the escalation ledger
  (`decisions.md`, which `install.sh` already creates). The presentation contains:
  - the reviewer's finding, verbatim
  - the arbiter's reasoning, with the file and line it read
  - `git diff --cached --stat`
  - the intended commit message
  - the line "Reply 'no-verify for <subject>' to commit this as is."
- **`--no-verify` is used only after the user says so for that specific commit.** The commit
  message then carries `Gate-override: <date>, <one-line reason>`. A general instruction doesn't
  count, and neither does approval given for another commit.

## Phase 4: The PR review (R4)

### File: `hooks/review-pr` (new)
Installed beside the other helpers, in `$(git rev-parse --git-common-dir)/hooks/cgw/review-pr`.
**How it runs**, from any checkout including a linked worktree, where `.git` is a file:
`bash "$(git rev-parse --git-common-dir)/hooks/cgw/review-pr" [--base <ref>] [--comment]`. The
templates and README give exactly this line. Its helpers are found by `cgw_helper`, which searches
`$HOOK_DIR` itself first.

**Base.** The first of these that resolves:
1. `--base`
2. `PR_REVIEW_BASE` from the conf
3. `git symbolic-ref --short refs/remotes/origin/HEAD`
4. `origin/main`, `origin/master`, `main`, `master`

If none resolves, the run stops with a message to pass `--base` (exit 2, not reviewed). The diff
is `git diff "$(git merge-base "$BASE" HEAD)" HEAD`, so it is the branch's own change, not the
distance to a moving remote tip.

| Decision | Choice | Why |
|---|---|---|
| What | The branch's diff from its merge base. Same withheld patterns, deletion section and referenced-files context as the commit gate | One review of the whole change, including docs-only commits that skipped the commit gate |
| Reviewer | Gemini (`GEMINI_MODEL`, falling back to `REVIEWER_MODEL`), the same no-tools settings and at-neutralising as the commit gate, same timeout | R4 |
| Splitting | **One prompt when the diff fits** `PR_REVIEW_PART_BYTES`, default **400 KB**. Above that, split into parts that keep related files together. **A file is never split.** Every part's prompt carries the **full changed-file manifest with sizes** and "you are reviewing part k of n" | Most PRs need one part. Splitting by path order would separate code from its tests |
| Grouping (only when splitting) | Files are grouped by **stem**: a file's name without directories, test or spec markers and extension, so `src/auth/login.ts` and `tests/auth/login.test.ts` share the stem `login`. Each group goes whole into the first part with room. A group or single file bigger than a part becomes a part of its own; up to the model's practical limit, a hard cap of `PR_REVIEW_MAX_PART_BYTES`, default 1.5 MB. A file over the cap is listed as **not reviewed for size**, and the PR does not pass until the user rules | Keeps tests with the code they cover; never feeds the reviewer half a function |
| Part rubric (only when splitting) | The part prompt adds: "Files listed in the manifest but not shown in this part exist in the PR. Do not reject for a missing test, caller or definition that the manifest shows is in the PR; add a `- NOTE:` instead. Reject only for problems visible in the files shown" | A part can't see the others; the manifest stands in for them |
| Verdict | The PR passes only if **every part** is `APPROVED`. An unclear or failed part is retried once, then reported as **NOT REVIEWED**, and the PR does not pass | Same fail-closed rule as the commit gate |
| Output | A summary on stderr and in `<git-dir>/claude-gemini-workflow/pr-review-<head-sha>.md`. Exit 0 pass, 1 rejected, 2 not reviewed. `--comment` also posts the summary with `gh pr comment`. Off by default, because posting is outward-facing | The user merges; Claude never does |
| When | Claude runs it after the last commit, before asking the user to merge, and puts the summary in the hand-off. Workflow rule in `templates/CLAUDE.section.md` | No CI dependency or new CI secret |
| Rules | R6 tests rule, deletions and `[outside diff]` tags, same as the commit gate | One rubric |

## Phase 5: The plan gate (R5, findings 5 and 3)

### Files: `hooks/plan-review`, `install.sh`

**Timing.**
- **Claude Code's cap:** the hook entry's `"timeout"` is **300**. The installer writes it for new
  entries and **updates an existing entry's timeout**; today it stays at 60.
- **The hook's own budget:** `PLAN_REVIEW_BUDGET_SECONDS`, default **270**, which leaves margin
  for kill grace under Claude Code's 300.
- **Attempt 1** gets `min(PLAN_REVIEW_ATTEMPT_SECONDS (default 170), budget − 40)`.
- **Attempt 2** gets whatever is left, minus 10 s. It is skipped when fewer than 30 s remain.
- **Timeouts** use `timeout -k 5`.

**What counts as a failure (retry once):**
- a timeout
- a non-zero exit
- a reply with no clear `STATUS`

**What is not retried** (straight to NOT REVIEWED):
- a missing reviewer CLI
- a missing `jq`
- an unreadable payload

**Outcomes:**

| Outcome | Hook does |
|---|---|
| APPROVED (either attempt) | removes its own banner, if it wrote one; exit 0; verdict on stderr as today |
| REJECTED (either attempt), block mode | removes its banner; exit 2 with the feedback, as today. Claude revises the plan |
| REJECTED, warn mode | removes its banner; exit 0 with the feedback, as today |
| Both attempts failed, or not retryable | **NOT REVIEWED**, below |

**How NOT REVIEWED reaches the user.** It must show even if Claude Code kills the hook:
1. **Banner first.** Before the first attempt, when the payload has a writable `planFilePath`, the
   hook prepends a banner line to that file:
   `> **NOT REVIEWED** — the Gemini plan review has not finished. If you can read this line, it did not complete.`
   - The line is removed on APPROVED or REJECTED.
   - If Claude Code cancels the hook at 300 s, the banner stays, and Claude Code re-reads the file
     (fact 6).
   - The original file is restored exactly on success: the hook keeps the original bytes in
     memory and checks the file was not changed meanwhile.
2. **On a final failure,** the hook rewrites the banner with the cause, `> **NOT REVIEWED** — Gemini
   plan review failed twice (<cause>). Approving this plan means approving it unreviewed.` Then it
   prints one JSON object on stdout and exits 0:
   ```json
   {"hookSpecificOutput": {"hookEventName": "PreToolUse",
     "permissionDecision": "ask",
     "permissionDecisionReason": "NOT REVIEWED: <cause>",
     "updatedInput": <the original tool_input, with plan = "<banner>\n\n<plan>">},
    "systemMessage": "NOT REVIEWED: the plan review failed (<cause>). Read the plan knowing it was not reviewed."}
   ```
   - `"ask"` makes Claude Code prompt the user even in modes that would otherwise approve
     automatically.
   - `updatedInput` carries the banner for payloads without a plan file. Per the docs it replaces
     the whole input, so it is built with jq as `.tool_input | .plan = $banner_plan`. Every
     original field is kept as it was, and **no field is added**: `planFilePath` appears only if
     the original input had it.
   - `systemMessage` is shown to the user.
3. **No `jq`:** the hook can't build JSON safely, so it prints a fixed JSON string (no
   interpolation) with `"ask"` and the reason "NOT REVIEWED: jq is not installed". Missing `jq` is
   also an installer error (Phase 6).

**No state file.** The retry happens within one hook run. The old "resubmit once, then ask the
owner" loop guard is gone: a failure no longer blocks, so there is no loop to guard.

**Unverified until tried live:** whether the approval dialog renders the rewritten plan file. The
docs promise the re-read but don't describe the dialog. Verification step V2 checks it in a real
session.

## Phase 6: Installer checks (finding 3) and docs

### File: `install.sh`
- **Always required:**
  - `timeout` or `gtimeout`. Recent macOS ships `/usr/bin/timeout`; older versions need
    `brew install coreutils`, and the message says so.
  - `perl`
  - `jq`

  If any is missing, everything missing is reported together. The installer then exits non-zero
  before touching hooks.
- **When the conf opts into Codex:**
  - `python3` must exist.
  - `codex --version` must work.
  - `codex login status` must say ChatGPT. If not, the installer prints `codex login` and still
    installs. The first commit then blocks with the same message (R3).
- **Helpers:** `cgw-codex-events.py`, `cgw-codex-limits.py`, `referenced-files.sh` and
  `review-pr` go into `<common-git-dir>/hooks/cgw/`.
- **PR review settings:** `PR_REVIEW_BASE`, `PR_REVIEW_PART_BYTES` and `PR_REVIEW_MAX_PART_BYTES` ship commented out in the example config.
- **Plan hook timeout:** 300 s, applied to existing entries too.

### Docs, in the same PR
- **`README.md`:** which reviewer runs when (table), installing Codex
  (`npm install -g @openai/codex`), `codex login`, the isolation flags and why, the fallback table,
  what happens at the Plus limit, docs-only skips, the PR review and how to estimate its cost, the
  R6 rule, deletions, outside-diff findings, arbiter escalation, NOT REVIEWED plans.
- **`workflow.config.example.sh`:** commented Codex block, `GEMINI_MODEL`, `DOCS_ONLY_PATTERNS`,
  `REVIEW_SENSITIVE_PATHS` example, `PR_REVIEW_PART_BYTES`, `PLAN_REVIEW_BUDGET_SECONDS`.
- **`templates/GEMINI.section.md`:** the R6 rule, `[in diff]`/`[outside diff]` tags, `NOTE:`
  bullets, the PR review role.
- **`templates/CLAUDE.section.md`:** the reviewer line no longer says Gemini is the only one. Plus
  R8, R9, running `review-pr` before hand-off, NOT REVIEWED plans, and never merging.
- **`templates/agents/gate-arbiter.template.md`:** the INVALID path (R9).
- **Every other mention of "Gemini is the reviewer":** a final grep over the repo.

---

## Build and verification (after Gemini approves)

- **Branch:** `feat/codex-reviewer` in this repo.
- **Commits:** through this repo's own gate.
- **Scope:** nothing is installed into any other project.

**Tests.** `tests/run.sh`, plain bash, run with macOS's `/bin/bash` 3.2 and with a newer bash if
present.
- Each test makes a throwaway git repo under `mktemp -d` and installs the kit into it.
- Stub `codex`, `gemini` and `gh` binaries go first on `PATH`. They replay canned outputs and log
  their arguments.

| # | Test |
|---|---|
| T1 | Gemini-only conf: Gemini called with today's arguments; `install.sh` upgrade adds no Codex key (finding 1) |
| T2 | Codex opted in: APPROVED passes; REJECTED blocks and Gemini is **not** called |
| T3 | Each non-limit failure blocks: timeout (stub sleeps past `CODEX_TIMEOUT_SECONDS`), unclear verdict, signed-out error, unknown model, tripwire event |
| T4 | Limit from preflight (canned payload at 100%) → Gemini reviews; then a Gemini error → blocked |
| T5 | Limit from error: both fixtures → Gemini; an unmatched error → blocked; a swapped model → Gemini |
| T6 | Tripwire ignores the `error` item and a diff containing the word `command_execution` (finding 4) |
| T7 | Codex argv never contains `--cloud` or `--env`; cwd is an empty temp dir, removed afterwards |
| T8 | Docs-only commit skipped with the message; reviewed instead when it touches `GEMINI.md`, a nested `pkg/CLAUDE.md`, `decisions.md`, `templates/`, or a non-doc file under `docs/` (e.g. `docs/openapi.json`) |
| T9 | Deletions listed; delete-only commit reviewed (finding 8); delete-only docs commit skipped |
| T10 | R6 text and sensitive-path hints in the prompt; `NOTE:` bullets don't block |
| T11 | An `[outside diff]` finding prints the check-first message |
| T12 | Helpers found beside the script (`review-pr` in `cgw/`), beside the hook, from a linked worktree (and `review-pr` runs there via the `--git-common-dir` line), and in a repo-tracked `scripts/hooks/` layout; a missing required helper blocks with its path (finding 2) |
| T13 | `review-pr`: a PR under 400 KB is one prompt; a 1 MB synthetic PR splits into parts with `login.ts` and `login.test.ts` in the same part, every part carrying the manifest and the part rubric, and no file split; one REJECTED part fails the PR; a failed part is retried once, then NOT REVIEWED; base resolution order, including no `origin/HEAD` and a repo with only a local `main`; without `--comment`, `gh` is never called |
| T14 | Plan gate: APPROVED and REJECTED as before, banner removed and file restored byte for byte; error then success; two timeouts → NOT REVIEWED JSON with `"ask"` and the banner in the file; total under the budget; missing reviewer → NOT REVIEWED with no retry; `updatedInput` equals the original input plus the banner, with no `planFilePath` when the original had none |
| T15 | Installer: missing `timeout`, `jq`, or (with Codex) `python3` reported; settings timeout updated from 60 to 300 |
| T16 | Optional live Codex smoke test (`CGW_LIVE=1`): one tiny diff through the real CLI. Skipped by default, so the suite never spends Plus usage unasked |

**Manual verification:**
- **V1:** the canary test re-run against the hook's exact Codex invocation.
- **V2:** in a real Claude Code session on a scratch repo, force a plan-review failure (stub
  reviewer). Confirm the approval dialog shows the NOT REVIEWED banner and the reason.

---

## Build report (28 Dec 2026)

Built on `feat/codex-reviewer`. 115 test checks pass on macOS's `/bin/bash` 3.2. No newer bash was
available on the build machine, so the suite has not been run on one. Each commit passed this
repo's own (Gemini) commit gate.

**Where the build differs from the plan, and why:**
- **Helper layout.** Helpers live in `hooks/cgw/` in the kit (`lib.sh`, `referenced-files.sh`,
  `codex-events.py`, `codex-limits.py`, `review-pr`) and install into `<common-git-dir>/hooks/cgw/`.
  The plan named `hooks/cgw-codex-*.py`. Same lookup rule.
- **Shared library.** The commit gate and the PR review share `hooks/cgw/lib.sh`: config defaults,
  exclusions, the rubric, both reviewer calls, the chain, and verdict rendering. The plan had
  `run_reviewer` inside `pre-commit`, but the PR review needs the same code.
- **Phase 0 not committed separately.** The port and the new features landed in one commit,
  because the port was restructured into the library rather than copied.
- **Plan-gate attempt 1.** Attempt 1 gets `min(PLAN_REVIEW_ATTEMPT_SECONDS, budget − minimum retry
  − margin)`. With the defaults (30 s and 10 s) that equals the plan's "budget − 40"; the two are
  settings so the tests run in seconds.
- **The PR review reads HEAD.** It refuses to run with staged changes, because referenced-file
  context is read from the index.
- **Who reviews what.** `PR_REVIEW_CMD` and `PLAN_REVIEW_CMD` default to `gemini` when Codex is in
  the chain, and to `REVIEWER_CMD` otherwise. A plan gate never runs Codex.
- **Model reroutes.** Detected from a `model_reroute` event, a `from_model` field, or the
  "model rerouted" / "Automatically switched to" text. All three appear in the Codex 0.180
  binary; none has been seen live.

**Not yet verified:**
- **V1, the canary test against the hook's own invocation.** The Codex flags are byte-identical to
  the trial's locked-down invocation, which passed the canary test twice, but V1 itself was not
  re-run, to spend no Plus usage after the owner's trial cap.
- **V2, the NOT REVIEWED banner in a real Claude Code approval dialog.** The hook side is tested
  (T14); the dialog rendering needs a live session.
- **A real Plus-limit error payload.** Matched by codes and text; not yet observed.

---

## Amendment R10: risk-based PR review (owner ruling, 28 Dec 2026)

Replaces "each PR gets one review" in R2.
- **Who decides.** `review-pr` reviews a PR only if it changes code matching a
  `REVIEW_SENSITIVE_PATHS` glob. Everything else gets `not required: no sensitive paths` and exits 0.
  The script makes the decision from the repo's list; the agent never does.
- **What doesn't count.** Changes only to tests (`REVIEW_TEST_PATTERNS`) or to docs
  (`DOCS_ONLY_PATTERNS`, minus the steering files) never make a PR sensitive.
- **Fail-safe.** If the list is missing or empty, every PR is reviewed.
- **Asking for a review.** The user can ask for a review of any PR; the agent then runs `--force`.
- **Re-runs.**
  - After a rejection, the next run reviews only the files changed since the rejected head, plus
    their tests (same-stem test files in the PR), with the earlier findings.
  - At most `PR_REVIEW_MAX_RERUNS` (2) re-runs, then the PR goes to the user. A third run is
    refused with exit 2.
  - State lives in `<git-dir>/claude-gemini-workflow/pr-review-state-<branch>.tsv`. It is cleared on
    approval, reset when the branch history is rewritten, or cleared by `--reset` (the user's call).
- **Unchanged:** commit reviews (Codex at medium, Gemini at the Codex limit), plan reviews and the
  NOT REVIEWED handling.
- **Known gap, accepted.** A docs-only change skips the commit review and never triggers a PR review,
  so it is not reviewed at all. Steering files never count as docs.
- **Tests:** T17 (13 checks). The suite has 128 checks.
