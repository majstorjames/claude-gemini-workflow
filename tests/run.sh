#!/usr/bin/env bash
#
# claude-gemini-workflow test suite.
#
#   bash tests/run.sh            # run everything with the bash on PATH
#   /bin/bash tests/run.sh       # macOS system bash 3.2
#   bash tests/run.sh T8 T13     # only some tests
#
# Each test makes a throwaway git repo under $TMPDIR, installs the kit into it,
# and puts stub codex, gemini and gh binaries (tests/stubs) first on PATH, so no
# test spends real reviewer usage. CGW_LIVE=1 adds one real Codex review (T16).
set -uo pipefail

KIT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
STUBS="$KIT/tests/stubs"
ORIG_PATH="$PATH"
export PATH="$STUBS:$PATH"
unset REVIEWER_CHAIN REVIEWER_CMD REVIEWER_MODEL GEMINI_MODEL 2>/dev/null || true

PASS=0; FAIL=0; FAILED=""
ONLY=" ${*:-} "
TROOTS=()

ok()  { PASS=$((PASS + 1)); printf '  ok    %s\n' "$1"; }
bad() {
  FAIL=$((FAIL + 1)); FAILED="$FAILED
  - $CUR: $1"
  printf '  FAIL  %s\n' "$1"
  if [ -n "${OUT:-}" ]; then printf '%s\n' "$OUT" | tail -25 | sed 's/^/        | /'; fi
}
# check "description" command... : pass when the command succeeds.
check() { local desc="$1"; shift; if "$@"; then ok "$desc"; else bad "$desc"; fi; }
# checke "description" 'compound shell expression' : the whole expression must hold.
checke() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }
has()   { printf '%s' "$1" | grep -qF -- "$2"; }
hasnt() { ! printf '%s' "$1" | grep -qF -- "$2"; }
filehas() { grep -qF -- "$2" "$1" 2>/dev/null; }
# Count stub calls; for codex, only reviews (`codex exec`), not limit checks.
calls() {
  local pat="^$1 " n
  [ "$1" = codex ] && pat="^codex exec "
  n="$(grep -c "$pat" "$STUB_DIR/calls.log" 2>/dev/null)"; printf '%s' "${n:-0}"
}
want() { case "$ONLY" in "  ") return 0 ;; *" $1 "*) return 0 ;; *) return 1 ;; esac; }
begin() { CUR="$1"; printf '%s %s\n' "$1" "$2"; }

cleanup() {
  local t
  cd /
  for t in ${TROOTS[@]+"${TROOTS[@]}"}; do rm -rf "$t"; done
}
trap cleanup EXIT

# A fresh repo with the kit installed (Gemini-only conf, as a new user gets).
setup_repo() {
  TROOT="$(mktemp -d "${TMPDIR:-/tmp}/cgw-test.XXXXXX")"; TROOT="$(cd "$TROOT" && pwd -P)"
  TROOTS+=("$TROOT")
  export STUB_DIR="$TROOT/stub"; mkdir -p "$STUB_DIR"
  REPO="$TROOT/repo"; mkdir -p "$REPO"; cd "$REPO" || exit 1
  git init -q -b main
  git config user.email test@example.com; git config user.name test; git config commit.gpgsign false
  printf 'base\n' > base.txt; git add base.txt; git commit -q --no-verify -m init
  if ! bash "$KIT/install.sh" --yes > "$TROOT/install.log" 2>&1; then
    echo "install.sh failed:"; cat "$TROOT/install.log"; exit 1
  fi
  reset_stubs
}
reset_stubs() {
  rm -f "$STUB_DIR"/*.count "$STUB_DIR"/gemini.[0-9]* "$STUB_DIR"/codex.[0-9]*.json \
        "$STUB_DIR"/gemini-prompt-* "$STUB_DIR"/codex-prompt-* "$STUB_DIR/codex-cwd.json"
  : > "$STUB_DIR/calls.log"
}
conf_add() { printf '%s\n' "$@" >> "$REPO/.claude-gemini-workflow.conf"; }
optin() { conf_add 'REVIEWER_CHAIN="codex gemini"'; }
gemini_reply() {   # name rc sleep text
  printf '%s %s\n%s\n' "$2" "$3" "$4" > "$STUB_DIR/gemini.$1"
}
codex_spec() { printf '%s' "$2" > "$STUB_DIR/codex.$1.json"; }
try_commit() {     # path content -> OUT, RC
  local path="$1" content="$2"
  mkdir -p "$(dirname "$path")"
  printf '%s\n' "$content" > "$path"
  git add -- "$path"
  try_commit_staged "update $path"
}
try_commit_staged() {
  RC=0; OUT="$(git commit -q -m "$1" 2>&1)" || RC=$?
}
last_prompt() { ls -t "$STUB_DIR"/"$1"-prompt-*.txt 2>/dev/null | head -1; }

# PATH holding only the named tools (for "tool missing" tests).
restricted_path() {
  local dir="$TROOT/rbin" c p
  rm -rf "$dir"; mkdir -p "$dir"
  for c in "$@"; do
    p="$(PATH="$ORIG_PATH" command -v "$c" 2>/dev/null)" && ln -sf "$p" "$dir/$c"
  done
  printf '%s\n' "$dir"
}
BASE_TOOLS="bash sh env git cat cp mv rm mkdir chmod mktemp sed awk grep perl sort comm head tail tr wc
  dirname basename cut diff cmp printf sleep date ls touch uname find xargs readlink timeout gtimeout id"

# ---------------------------------------------------------------------------------
if want T1; then begin T1 "Gemini-only install behaves as before"
  setup_repo
  try_commit src/a.js "export const a = 1;"
  check "a code commit is reviewed and passes" [ "$RC" = 0 ]
  check "Gemini called once, with the configured model" [ "$(calls gemini)" = 1 ]
  check "…with -m gemini-3.8-flash" filehas "$STUB_DIR/calls.log" "gemini -m gemini-3.8-flash"
  check "Codex never called" [ "$(calls codex)" = 0 ]
  reset_stubs
  try_commit README.md "# docs"
  check "docs-only commits are still reviewed without Codex" [ "$(calls gemini)" = 1 ]
  # Upgrade path: drop a key so install.sh appends, and make sure nothing Codex
  # comes along with it.
  grep -v '^PLAN_REVIEW_MODE=' .claude-gemini-workflow.conf > c.tmp && mv c.tmp .claude-gemini-workflow.conf
  bash "$KIT/install.sh" --yes > "$TROOT/upgrade.log" 2>&1
  check "upgrade re-added the missing key" grep -q '^PLAN_REVIEW_MODE=' .claude-gemini-workflow.conf
  check "upgrade added no active Codex or chain key"  bash -c "! grep -qE '^(export[[:space:]]+)?(REVIEWER_CHAIN|CODEX_[A-Z_]+|GEMINI_MODEL)=' .claude-gemini-workflow.conf"
  printf 'REVIEWER_CMD="gemini"\nexport GEMINI_CLI_TRUST_WORKSPACE=true\n' > .claude-gemini-workflow.conf
  reset_stubs
  try_commit src/b.js "export const b = 2;"
  if [ "$RC" = 0 ] && [ "$(calls gemini)" = 1 ]; then ok "a minimal legacy conf (REVIEWER_CMD only) still reviews with Gemini"; else bad "a minimal legacy conf (REVIEWER_CMD only) still reviews with Gemini"; fi
  OUT=""
fi

if want T2; then begin T2 "Codex opted in: verdicts"
  setup_repo; optin
  try_commit src/a.js "export const a = 1;"
  check "APPROVED by Codex passes" [ "$RC" = 0 ]
  if [ "$(calls codex)" = 1 ] && [ "$(calls gemini)" = 0 ]; then ok "…Codex reviewed, Gemini not called"; else bad "…Codex reviewed, Gemini not called"; fi
  check "…the banner names Codex" has "$OUT" "Codex (gpt-6.1-terra)"
  check "…model and effort passed" filehas "$STUB_DIR/calls.log" "-m gpt-6.1-terra --effort medium"
  reset_stubs
  codex_spec default '{"last": "STATUS: REJECTED\n- [in diff] src/b.js: null deref. Fix: guard it.\n"}'
  try_commit src/b.js "export const b = null.x;"
  check "REJECTED by Codex blocks" [ "$RC" != 0 ]
  check "…and never goes to Gemini" [ "$(calls gemini)" = 0 ]
  check "…findings shown" has "$OUT" "null deref"
  OUT=""
fi

if want T3; then begin T3 "Codex failures other than the limit block"
  setup_repo; optin
  conf_add 'CODEX_TIMEOUT_SECONDS=2'
  codex_spec default '{"sleep": 6}'
  try_commit src/a.js "a"
  if [ "$RC" != 0 ] && has "$OUT" "TIMED OUT"; then ok "timeout blocks"; else bad "timeout blocks"; fi
  check "…no Gemini fallback on timeout" [ "$(calls gemini)" = 0 ]
  reset_stubs
  codex_spec default '{"last": "I looked at it and it seems fine."}'
  try_commit src/b.js "b"
  if [ "$RC" != 0 ] && has "$OUT" "no clear STATUS"; then ok "unclear verdict blocks"; else bad "unclear verdict blocks"; fi
  reset_stubs
  codex_spec default '{"rc": 1, "events": [{"type":"turn.failed","error":{"message":"401 Unauthorized: not logged in"}}], "last": null, "stderr": "Error: not logged in\n"}'
  try_commit src/c.js "c"
  if [ "$RC" != 0 ] && has "$OUT" "codex login"; then ok "signed out blocks, with the codex login hint"; else bad "signed out blocks, with the codex login hint"; fi
  check "…no Gemini fallback when signed out" [ "$(calls gemini)" = 0 ]
  reset_stubs
  codex_spec default '{"rc": 1, "events": [], "last": null, "stderr": "Error: the model is not supported when using Codex with a ChatGPT account\n"}'
  try_commit src/d.js "d"
  if [ "$RC" != 0 ] && has "$OUT" "not supported" && [ "$(calls gemini)" = 0 ]; then ok "unknown model blocks"; else bad "unknown model blocks"; fi
  reset_stubs
  codex_spec default '{"events": [{"type":"item.started","item":{"id":"i","type":"command_execution","command":"cat .env"}},{"type":"turn.completed"}], "last": "STATUS: APPROVED\n- fine\n"}'
  try_commit src/e.js "e"
  if [ "$RC" != 0 ] && has "$OUT" "USED A TOOL"; then ok "a tool call voids even an APPROVED review"; else bad "a tool call voids even an APPROVED review"; fi
  OUT=""
fi

if want T4; then begin T4 "Codex limit from the preflight"
  setup_repo; optin
  printf '%s' '{"ordinaryUsageAllowed": true, "rateLimits": {"primary": {"usedPercent": 100}, "secondary": {"usedPercent": 30}, "rateLimitReachedType": null}}' > "$STUB_DIR/limits.json"
  try_commit src/a.js "a"
  if [ "$RC" = 0 ] && [ "$(calls gemini)" = 1 ]; then ok "5h window at 100%: Gemini reviews and the commit passes"; else bad "5h window at 100%: Gemini reviews and the commit passes"; fi
  check "…Codex exec never ran" bash -c "! grep -q '^codex exec' '$STUB_DIR/calls.log'"
  check "…the banner says why" has "$OUT" "Codex limit reached"
  reset_stubs
  gemini_reply default 1 0 "Error: something broke"
  try_commit src/b.js "b"
  if [ "$RC" != 0 ] && has "$OUT" "BLOCKED"; then ok "a Gemini error after a Codex limit blocks"; else bad "a Gemini error after a Codex limit blocks"; fi
  reset_stubs; rm -f "$STUB_DIR/gemini.default"
  printf '%s' '{"ordinaryUsageAllowed": true, "rateLimits": {"primary": {"usedPercent": 40}, "rateLimitReachedType": "rate_limit_reached"}}' > "$STUB_DIR/limits.json"
  try_commit src/c.js "c"
  if [ "$RC" = 0 ] && [ "$(calls gemini)" = 1 ]; then ok "rateLimitReachedType set: Gemini reviews"; else bad "rateLimitReachedType set: Gemini reviews"; fi
  rm -f "$STUB_DIR/limits.json"
  conf_add 'CODEX_LIMIT_PERCENT=5'
  reset_stubs
  try_commit src/d.js "d"
  check "CODEX_LIMIT_PERCENT below the reading: Gemini reviews" [ "$(calls gemini)" = 1 ]
  OUT=""
fi

if want T5; then begin T5 "Codex limit from the run's error, and model reroutes"
  setup_repo; optin
  codex_spec default '{"rc": 1, "events": [{"type":"turn.failed","error":{"message":"usageLimitExceeded: You have hit your usage limit."}}], "last": null}'
  try_commit src/a.js "a"
  if [ "$RC" = 0 ] && [ "$(calls gemini)" = 1 ]; then ok "usage-limit code in the event stream: Gemini reviews"; else bad "usage-limit code in the event stream: Gemini reviews"; fi
  reset_stubs
  codex_spec default '{"rc": 1, "events": [], "last": null, "stderr": "ERROR: unexpected status 429 Too Many Requests\n"}'
  try_commit src/b.js "b"
  if [ "$RC" = 0 ] && [ "$(calls gemini)" = 1 ]; then ok "HTTP 429 text on stderr: Gemini reviews"; else bad "HTTP 429 text on stderr: Gemini reviews"; fi
  reset_stubs
  codex_spec default '{"rc": 1, "events": [{"type":"turn.failed","error":{"message":"stream disconnected"}}], "last": null}'
  try_commit src/c.js "c"
  if [ "$RC" != 0 ] && [ "$(calls gemini)" = 0 ]; then ok "an unrecognised error blocks"; else bad "an unrecognised error blocks"; fi
  reset_stubs
  codex_spec default '{"events": [{"type":"model_reroute","from_model":"gpt-6.1-terra","to_model":"gpt-mini"},{"type":"turn.completed"}], "last": "STATUS: APPROVED\n- ok\n"}'
  try_commit src/d.js "d"
  if [ "$(calls gemini)" = 1 ] && has "$OUT" "rerouted"; then ok "a rerouted model never approves: Gemini reviews"; else bad "a rerouted model never approves: Gemini reviews"; fi
  OUT=""
fi

if want T6; then begin T6 "Tripwire reads events, not text"
  setup_repo; optin
  codex_spec default '{"last": "STATUS: APPROVED\n- [in diff] the diff mentions command_execution and mcp_tool_call as strings only\n"}'
  try_commit src/tools.js 'const kinds = ["command_execution", "mcp_tool_call", "web_search"];'
  check "tool names in the diff and the reply do not trip it" [ "$RC" = 0 ]
  check "the code-mode warning item is ignored (default stub events carry it)" has "$OUT" "REVIEW PASSED"
  OUT=""
fi

if want T7; then begin T7 "Codex isolation: local, empty folder"
  setup_repo; optin
  try_commit src/a.js "a"
  check "argv has no --cloud or --env" bash -c "! grep -E '^codex exec.*(--cloud|--env)' '$STUB_DIR/calls.log'"
  check "argv disables the shell and code-mode tools" filehas "$STUB_DIR/calls.log" "--disable shell_tool --disable code_mode_host"
  check "argv ignores user config, read-only sandbox" filehas "$STUB_DIR/calls.log" "--ignore-user-config"
  CWD="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["cwd"])' "$STUB_DIR/codex-cwd.json")"
  ENTRIES="$(python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1]))["entries"]))' "$STUB_DIR/codex-cwd.json")"
  check "Codex ran in an empty folder" [ "$ENTRIES" = 0 ]
  check "…outside the repo" bash -c "case '$CWD' in '$REPO'*) exit 1;; *) exit 0;; esac"
  check "…removed afterwards" [ ! -e "$CWD" ]
  OUT=""
fi

if want T8; then begin T8 "Docs-only commits"
  setup_repo; optin
  try_commit docs/guide.md "# Guide"
  if [ "$RC" = 0 ] && has "$OUT" "docs-only commit" && [ "$(calls codex)" = 0 ]; then ok "a docs-only commit is skipped, saying so"; else bad "a docs-only commit is skipped, saying so"; fi
  for p in GEMINI.md pkg/CLAUDE.md decisions.md templates/x.md .claude/agents/a.md docs/openapi.json docs/package.json; do
    reset_stubs
    try_commit "$p" "content for $p"
    check "…but $p is reviewed" [ "$(calls codex)" = 1 ]
  done
  reset_stubs
  printf 'one\n' > notes.txt; printf 'x = 1\n' > app.py; git add notes.txt app.py
  try_commit_staged "mixed"
  check "a commit mixing docs and code is reviewed" [ "$(calls codex)" = 1 ]
  OUT=""
fi

if want T9; then begin T9 "Deleted files"
  setup_repo
  mkdir -p src; printf 'export function gone() {}\n' > src/gone.js
  printf 'keep\n' > src/keep.js; git add src; git commit -q --no-verify -m seed
  reset_stubs
  git rm -q src/gone.js; printf 'keep 2\n' > src/keep.js; git add src/keep.js
  try_commit_staged "delete and change"
  P="$(last_prompt gemini)"
  check "the prompt lists the deletion" filehas "$P" "=== FILES DELETED BY THIS CHANGE ==="
  check "…by name" filehas "$P" "  - src/gone.js"
  reset_stubs
  git rm -q src/keep.js
  try_commit_staged "delete only"
  P="$(last_prompt gemini)"
  check "a delete-only commit is reviewed" [ "$(calls gemini)" = 1 ]
  if filehas "$P" "this commit only deletes files" && filehas "$P" "-keep 2"; then ok "…on the removed content"; else bad "…on the removed content"; fi
  optin
  printf '# n\n' > NOTES.md; git add NOTES.md; git commit -q --no-verify -m notes
  reset_stubs
  git rm -q NOTES.md
  try_commit_staged "delete docs"
  if [ "$RC" = 0 ] && [ "$(calls codex)" = 0 ]; then ok "a delete-only docs commit follows the docs-only rule"; else bad "a delete-only docs commit follows the docs-only rule"; fi
  OUT=""
fi

if want T10; then begin T10 "Missing-tests rule, sensitive paths, NOTE bullets"
  setup_repo
  conf_add "REVIEW_SENSITIVE_PATHS=( 'sign-in|src/auth/**' 'payments|src/billing/**' )"
  try_commit src/auth/login.js "export const login = () => true;"
  P="$(last_prompt gemini)"
  check "the rubric limits test rejections to sensitive areas" filehas "$P" "Missing tests are grounds to REJECT only when the change affects a sensitive area"
  check "…and asks for NOTE bullets elsewhere" filehas "$P" "add a bullet starting '- NOTE:'"
  check "…and for [in diff]/[outside diff] tags" filehas "$P" "[outside diff]"
  check "the staged file is named under its area" filehas "$P" "[sign-in] src/auth/login.js"
  check "an area with no staged files is not listed" bash -c "! grep -qF '[payments]' '$P'"
  reset_stubs
  gemini_reply default 0 0 "STATUS: APPROVED
- [in diff] src/util.js: pure function, verified.
- NOTE: no test covers trim(); consider one."
  try_commit src/util.js "export const trim = (s) => s.trim();"
  check "an APPROVED reply with a NOTE passes" [ "$RC" = 0 ]
  check "…and shows the NOTE" has "$OUT" "• NOTE: no test covers trim()"
  OUT=""
fi

if want T11; then begin T11 "Findings about code outside the diff"
  setup_repo
  gemini_reply default 0 0 "STATUS: REJECTED
- [outside diff] src/a.js calls helper() which may not exist. Fix: define helper()."
  try_commit src/a.js "helper();"
  check "blocked" [ "$RC" != 0 ]
  check "…with the check-first message" has "$OUT" "A finding is about code outside the diff"
  check "…and --no-verify only on the user's word" has "$OUT" "only when the user says so"
  reset_stubs
  gemini_reply default 0 0 "STATUS: REJECTED
- [in diff] src/b.js divides by zero. Fix: guard."
  try_commit src/b.js "1/0"
  check "an [in diff] rejection has no check-first message" hasnt "$OUT" "outside the diff"
  OUT=""
fi

if want T12; then begin T12 "Helper locations"
  setup_repo
  for h in lib.sh referenced-files.sh codex-events.py codex-limits.py review-pr; do
    check "installed .git/hooks/cgw/$h" [ -f .git/hooks/cgw/$h ]
  done
  check "review-pr is executable" [ -x .git/hooks/cgw/review-pr ]
  git worktree add -q "$TROOT/wt" -b wt 2>/dev/null
  cd "$TROOT/wt" || exit 1
  printf 'export const w = 1;\n' > w.js; git add w.js
  try_commit_staged "from a worktree"
  if [ "$RC" = 0 ] && [ "$(calls gemini)" = 1 ]; then ok "a linked worktree commit is reviewed (shared hook, main conf)"; else bad "a linked worktree commit is reviewed (shared hook, main conf)"; fi
  RP="$(git rev-parse --git-common-dir)/hooks/cgw/review-pr"
  check "the documented review-pr path resolves in a worktree" [ -f "$RP" ]
  cd "$REPO" || exit 1
  # Repo-tracked layout: helpers in scripts/hooks, none beside the hook.
  mkdir -p scripts/hooks; cp .git/hooks/cgw/lib.sh .git/hooks/cgw/referenced-files.sh scripts/hooks/
  rm -rf .git/hooks/cgw
  reset_stubs
  try_commit src/s.js "export const s = 1;"
  if [ "$RC" = 0 ] && [ "$(calls gemini)" = 1 ]; then ok "helpers found in scripts/hooks"; else bad "helpers found in scripts/hooks"; fi
  rm scripts/hooks/referenced-files.sh
  reset_stubs
  try_commit src/t.js "export const t = 1;"
  if [ "$RC" != 0 ] && has "$OUT" "referenced-files.sh not found"; then ok "a missing required helper blocks, naming where it looked"; else bad "a missing required helper blocks, naming where it looked"; fi
  OUT=""
fi

if want T13; then begin T13 "PR review"
  setup_repo
  RPR="$(git rev-parse --git-common-dir)/hooks/cgw/review-pr"
  git switch -q -c feature
  printf 'export const x = 1;\n' > small.js; git add small.js; git commit -q --no-verify -m small
  reset_stubs
  RC=0; OUT="$(bash "$RPR" 2>&1)" || RC=$?
  if [ "$RC" = 0 ] && [ "$(calls gemini)" = 1 ]; then ok "a small PR passes in one prompt"; else bad "a small PR passes in one prompt"; fi
  check "…base resolved to local main without any remote" has "$OUT" "against \`main\`"
  check "…no part header for a single part" bash -c "! grep -q 'THIS IS PART' '$(last_prompt gemini)'"
  check "…gh not called without --comment" [ "$(calls gh)" = 0 ]
  # A PR over the part size: login.ts with its test, another file, one big file.
  conf_add 'PR_REVIEW_PART_BYTES=3000'
  mkdir -p src/auth tests/auth
  perl -e 'print "export const l$_ = $_;\n" for 1..80' > src/auth/login.ts
  perl -e 'print "it(\"t$_\", () => {});\n" for 1..20' > tests/auth/login.test.ts
  perl -e 'print "export const o$_ = $_;\n" for 1..90' > src/other.ts
  perl -e 'print "export const big$_ = $_;\n" for 1..150' > src/big.ts
  git add src tests; git commit -q --no-verify -m big
  reset_stubs
  RC=0; OUT="$(bash "$RPR" 2>&1)" || RC=$?
  N="$(calls gemini)"
  check "a large PR is split into parts ($N)" [ "$N" -ge 3 ]
  LOGIN_PART="$(grep -l '^+++ b/src/auth/login.ts' "$STUB_DIR"/gemini-prompt-*.txt | head -1)"
  check "login.ts and its test share a part" grep -q '^+++ b/tests/auth/login.test.ts' "$LOGIN_PART"
  check "every part carries the full manifest" bash -c "for f in '$STUB_DIR'/gemini-prompt-*.txt; do grep -q 'src/big.ts (' \"\$f\" || exit 1; done"
  check "every part carries the part rubric" bash -c "for f in '$STUB_DIR'/gemini-prompt-*.txt; do grep -q 'Do not reject for a missing test, caller or definition that the manifest shows' \"\$f\" || exit 1; done"
  if [ "$(grep -l '^+++ b/src/big.ts' "$STUB_DIR"/gemini-prompt-*.txt | wc -l | tr -d ' ')" = 1 ] && grep -q 'big150 = 150' "$(grep -l '^+++ b/src/big.ts' "$STUB_DIR"/gemini-prompt-*.txt)"; then ok "big.ts is never split"; else bad "big.ts is never split"; fi
  check "all parts approved: the PR passes" [ "$RC" = 0 ]
  reset_stubs
  gemini_reply 2 0 0 "STATUS: REJECTED
- [in diff] src/other.ts: wrong. Fix: right."
  RC=0; OUT="$(bash "$RPR" 2>&1)" || RC=$?
  check "one rejected part fails the PR (exit 1)" [ "$RC" = 1 ]
  reset_stubs
  gemini_reply 1 1 0 "boom"
  RC=0; OUT="$(bash "$RPR" --reset 2>&1)" || RC=$?
  if [ "$RC" = 0 ] && has "$OUT" "attempt 2"; then ok "a failed part is retried once and then passes"; else bad "a failed part is retried once and then passes"; fi
  reset_stubs
  gemini_reply 1 1 0 "boom"; gemini_reply 2 1 0 "boom again"
  RC=0; OUT="$(bash "$RPR" 2>&1)" || RC=$?
  if [ "$RC" = 2 ] && has "$OUT" "NOT REVIEWED"; then ok "two failures: that part is NOT REVIEWED and the PR does not pass (exit 2)"; else bad "two failures: that part is NOT REVIEWED and the PR does not pass (exit 2)"; fi
  reset_stubs
  RC=0; OUT="$(bash "$RPR" --comment 2>&1)" || RC=$?
  check "--comment posts with gh" [ "$(calls gh)" = 1 ]
  RC=0; OUT="$(bash "$RPR" --base no-such-branch 2>&1)" || RC=$?
  check "an unresolvable --base is an error (exit 2)" [ "$RC" = 2 ]
  printf 'staged\n' > staged.txt; git add staged.txt
  RC=0; OUT="$(bash "$RPR" 2>&1)" || RC=$?
  if [ "$RC" = 2 ] && has "$OUT" "staged changes"; then ok "staged changes: refuses, the review reads HEAD"; else bad "staged changes: refuses, the review reads HEAD"; fi
  git reset -q staged.txt
  OUT=""
fi

if want T14; then begin T14 "Plan gate"
  setup_repo
  HOOK="$REPO/.claude/hooks/plan-review"
  PLAN_FILE="$TROOT/plan.md"
  printf '# Plan\n\nDo the thing.\n' > "$PLAN_FILE"; cp "$PLAN_FILE" "$TROOT/plan.orig"
  payload() { python3 -c 'import json,sys; print(json.dumps({"tool_name":"ExitPlanMode","tool_input":{"plan":open(sys.argv[1]).read(),"planFilePath":sys.argv[1]}}))' "$PLAN_FILE"; }
  run_hook() { RC=0; STDOUT="$(payload | bash "$HOOK" 2>"$TROOT/hook.err")" || RC=$?; OUT="$(cat "$TROOT/hook.err")"; }
  run_hook
  if [ "$RC" = 0 ] && [ -z "$STDOUT" ]; then ok "APPROVED: exit 0, nothing on stdout"; else bad "APPROVED: exit 0, nothing on stdout"; fi
  check "…plan file restored byte for byte" cmp -s "$PLAN_FILE" "$TROOT/plan.orig"
  reset_stubs
  gemini_reply default 0 0 "STATUS: REJECTED
- the plan misses X. Fix: add X."
  run_hook
  if [ "$RC" = 2 ] && has "$OUT" "misses X"; then ok "REJECTED: exit 2 with feedback"; else bad "REJECTED: exit 2 with feedback"; fi
  check "…plan file restored" cmp -s "$PLAN_FILE" "$TROOT/plan.orig"
  reset_stubs; rm -f "$STUB_DIR/gemini.default"
  gemini_reply 1 1 0 "Error: transient"
  run_hook
  if [ "$RC" = 0 ] && [ "$(calls gemini)" = 2 ]; then ok "error then success: approved on the retry"; else bad "error then success: approved on the retry"; fi
  reset_stubs
  conf_add 'PLAN_REVIEW_BUDGET_SECONDS=8' 'PLAN_REVIEW_ATTEMPT_SECONDS=2' 'PLAN_REVIEW_MIN_RETRY_SECONDS=2' 'PLAN_REVIEW_MARGIN_SECONDS=1'
  gemini_reply default 0 30 "STATUS: APPROVED"
  T0="$(date +%s)"; run_hook; T1="$(date +%s)"
  if [ "$RC" = 0 ] && [ "$(calls gemini)" = 2 ]; then ok "two timeouts: exit 0 (never blocks)"; else bad "two timeouts: exit 0 (never blocks)"; fi
  check "…within the budget ($((T1 - T0))s)" [ $((T1 - T0)) -le 10 ]
  DEC="$(printf '%s' "$STDOUT" | jq -r '.hookSpecificOutput.permissionDecision' 2>/dev/null)"
  check "…asks the user (permissionDecision ask)" [ "$DEC" = ask ]
  check "…reason says NOT REVIEWED" [ "$(printf '%s' "$STDOUT" | jq -r '.hookSpecificOutput.permissionDecisionReason' | cut -c1-12)" = "NOT REVIEWED" ]
  check "…updatedInput.plan opens with the banner" bash -c "printf '%s' '$(printf '%s' "$STDOUT" | jq -r '.hookSpecificOutput.updatedInput.plan' | head -1)' | grep -q '^> \*\*NOT REVIEWED\*\*'"
  check "…updatedInput keeps planFilePath" [ "$(printf '%s' "$STDOUT" | jq -r '.hookSpecificOutput.updatedInput.planFilePath')" = "$PLAN_FILE" ]
  check "…systemMessage set" [ -n "$(printf '%s' "$STDOUT" | jq -r '.systemMessage // empty')" ]
  check "…the plan file now opens with NOT REVIEWED and the cause" bash -c "head -1 '$PLAN_FILE' | grep -q 'NOT REVIEWED.*timed out'"
  check "…the rest of the plan is intact" bash -c "tail -n +3 '$PLAN_FILE' | cmp -s - '$TROOT/plan.orig'"
  cp "$TROOT/plan.orig" "$PLAN_FILE"
  # Claude Code cancelling the hook mid-review leaves the pending banner on top.
  reset_stubs
  gemini_reply default 0 30 "STATUS: APPROVED"
  payload > "$TROOT/payload.json"
  bash "$HOOK" < "$TROOT/payload.json" > /dev/null 2>&1 & HPID=$!
  sleep 1; kill -9 "$HPID" 2>/dev/null; wait "$HPID" 2>/dev/null
  check "a hook killed mid-review leaves NOT REVIEWED in the plan file" bash -c "head -1 '$PLAN_FILE' | grep -q 'NOT REVIEWED.*has not finished'"
  cp "$TROOT/plan.orig" "$PLAN_FILE"
  pkill -f "$STUB_DIR" 2>/dev/null || true
  reset_stubs; rm -f "$STUB_DIR/gemini.default"
  conf_add 'PLAN_REVIEW_CMD=no-such-reviewer'
  RC=0; STDOUT="$(printf '%s' '{"tool_input":{"plan":"# Inline plan"}}' | bash "$HOOK" 2>/dev/null)" || RC=$?
  if [ "$RC" = 0 ] && [ "$(calls gemini)" = 0 ] && [ "$(printf '%s' "$STDOUT" | jq -r '.hookSpecificOutput.permissionDecision')" = ask ]; then ok "missing reviewer: NOT REVIEWED at once, no retry"; else bad "missing reviewer: NOT REVIEWED at once, no retry"; fi
  check "…no planFilePath invented for an inline plan" [ "$(printf '%s' "$STDOUT" | jq -c '.hookSpecificOutput.updatedInput | keys')" = '["plan"]' ]
  RP="$(restricted_path $BASE_TOOLS)"
  RC=0; STDOUT="$(printf '%s' '{"tool_input":{"plan":"x"}}' | PATH="$RP" bash "$HOOK" 2>/dev/null)" || RC=$?
  if [ "$RC" = 0 ] && [ "$(printf '%s' "$STDOUT" | jq -r '.hookSpecificOutput.permissionDecision')" = ask ]; then ok "no jq: a fixed NOT REVIEWED JSON, still valid"; else bad "no jq: a fixed NOT REVIEWED JSON, still valid"; fi
  OUT=""
fi

if want T15; then begin T15 "Installer checks"
  setup_repo
  RP="$(restricted_path $BASE_TOOLS)"
  T2="$TROOT/fresh"; mkdir -p "$T2"; cd "$T2" && git init -q -b main
  RC=0; OUT="$(PATH="$RP" bash "$KIT/install.sh" --yes 2>&1)" || RC=$?
  if [ "$RC" != 0 ] && has "$OUT" "jq"; then ok "missing jq: install stops, naming it"; else bad "missing jq: install stops, naming it"; fi
  if [ ! -e "$T2/.git/hooks/pre-commit" ] && [ ! -e "$T2/CLAUDE.md" ]; then ok "…and changes nothing"; else bad "…and changes nothing"; fi
  cd "$REPO" || exit 1
  jq '.hooks.PreToolUse[0].hooks[0].timeout = 60' .claude/settings.local.json > s.tmp && mv s.tmp .claude/settings.local.json
  bash "$KIT/install.sh" --yes > /dev/null 2>&1
  check "re-install updates an old 60 s plan-hook timeout to 300"  [ "$(jq '[.hooks.PreToolUse[] | select(.matcher=="ExitPlanMode") | .hooks[].timeout] | tostring' .claude/settings.local.json)" = '"[300]"' ]
  optin
  RP2="$(restricted_path $BASE_TOOLS jq)"
  ln -sf "$STUBS/gemini" "$RP2/gemini"
  RC=0; OUT="$(PATH="$RP2" bash "$KIT/install.sh" --yes 2>&1)" || RC=$?
  check "Codex opted in without python3: warned" has "$OUT" "python3 NOT found"
  check "…and without codex: install instructions" has "$OUT" "npm install -g @openai/codex"
  printf 'Not logged in\n' > "$STUB_DIR/login.txt"
  RC=0; OUT="$(bash "$KIT/install.sh" --yes 2>&1)" || RC=$?
  check "Codex not signed in: tells you to run codex login" has "$OUT" "Run: codex login"
  OUT=""
fi

if want T17; then begin T17 "PR review is risk-based, re-runs are scoped and limited"
  setup_repo
  conf_add "REVIEW_SENSITIVE_PATHS=( 'sign-in|src/auth/**' 'hooks|scripts/hooks/**' )"
  RPR="$(git rev-parse --git-common-dir)/hooks/cgw/review-pr"
  git switch -q -c plain
  mkdir -p src/ui; printf 'export const b = 1;\n' > src/ui/button.ts; git add src; git commit -q --no-verify -m ui
  reset_stubs
  RC=0; OUT="$(bash "$RPR" 2>&1)" || RC=$?
  checke "no sensitive path: not required, passes, no reviewer call" '[ "$RC" = 0 ] && has "$OUT" "not required: no sensitive paths" && [ "$(calls gemini)" = 0 ]'
  reset_stubs
  RC=0; OUT="$(bash "$RPR" --force 2>&1)" || RC=$?
  checke "--force reviews it anyway" '[ "$RC" = 0 ] && [ "$(calls gemini)" = 1 ] && has "$OUT" "because --force"'
  git switch -q main; git switch -q -c tests-only
  mkdir -p src/auth; printf 'it("x", () => {});\n' > src/auth/login.test.ts; printf '# auth\n' > src/auth/README.md
  git add src; git commit -q --no-verify -m tests
  reset_stubs
  RC=0; OUT="$(bash "$RPR" 2>&1)" || RC=$?
  checke "tests and docs under a sensitive path don't count" '[ "$RC" = 0 ] && has "$OUT" "not required" && [ "$(calls gemini)" = 0 ]'
  git switch -q main; git switch -q -c sensitive
  mkdir -p src/auth; printf 'export const login = 1;\n' > src/auth/login.ts; printf 'it("l", () => {});\n' > src/auth/login.test.ts
  printf 'export const other = 1;\n' > other.ts
  git add src other.ts; git commit -q --no-verify -m auth
  reset_stubs
  gemini_reply default 0 0 "STATUS: REJECTED
- [in diff] src/auth/login.ts: no rate limit. Fix: add one."
  RC=0; OUT="$(bash "$RPR" 2>&1)" || RC=$?
  checke "a sensitive file: reviewed, and the rejection fails it" '[ "$RC" = 1 ] && has "$OUT" "required: 1 sensitive file" && [ "$(calls gemini)" = 1 ]'
  reset_stubs
  RC=0; OUT="$(bash "$RPR" 2>&1)" || RC=$?
  checke "no new commits since the rejection: still rejected, no reviewer call" '[ "$RC" = 1 ] && [ "$(calls gemini)" = 0 ]'
  printf 'export const login = 2;\n' > src/auth/login.ts; git add src; git commit -q --no-verify -m fix1
  reset_stubs
  RC=0; OUT="$(bash "$RPR" 2>&1)" || RC=$?
  P="$(last_prompt gemini)"
  checke "re-run 1 reviews only the changed file and its test" 'grep -q "^+++ b/src/auth/login.ts" "$P" && grep -q "^+++ b/src/auth/login.test.ts" "$P" && ! grep -q "^+++ b/other.ts" "$P"'
  check "…with the earlier findings" filehas "$P" "no rate limit"
  check "…and says it is re-run 1 of 2" filehas "$P" "RE-RUN 1 OF 2"
  printf 'export const login = 3;\n' > src/auth/login.ts; git add src; git commit -q --no-verify -m fix2
  reset_stubs
  RC=0; OUT="$(bash "$RPR" 2>&1)" || RC=$?
  checke "re-run 2 rejected: the summary sends it to the user" '[ "$RC" = 1 ] && has "$OUT" "Re-run limit reached: this goes to the user"'
  printf 'export const login = 4;\n' > src/auth/login.ts; git add src; git commit -q --no-verify -m fix3
  reset_stubs
  RC=0; OUT="$(bash "$RPR" 2>&1)" || RC=$?
  checke "a third re-run is refused (exit 2), no reviewer call" '[ "$RC" = 2 ] && has "$OUT" "re-run limit" && [ "$(calls gemini)" = 0 ]'
  reset_stubs; rm -f "$STUB_DIR/gemini.default"
  RC=0; OUT="$(bash "$RPR" --reset 2>&1)" || RC=$?
  checke "--reset (the user's call) reviews the whole PR again" '[ "$RC" = 0 ] && grep -q "^+++ b/other.ts" "$(last_prompt gemini)"'
  reset_stubs
  printf 'export const login = 5;\n' > src/auth/login.ts; git add src; git commit -q --no-verify -m more
  RC=0; OUT="$(bash "$RPR" 2>&1)" || RC=$?
  checke "after an approval the next run is a fresh full review" 'grep -q "^+++ b/other.ts" "$(last_prompt gemini)" && hasnt "$OUT" "Re-run"'
  grep -v '^REVIEW_SENSITIVE_PATHS=' .claude-gemini-workflow.conf > c.tmp && mv c.tmp .claude-gemini-workflow.conf
  conf_add 'REVIEW_SENSITIVE_PATHS=()'
  git switch -q plain; reset_stubs
  RC=0; OUT="$(bash "$RPR" 2>&1)" || RC=$?
  checke "an empty list reviews every PR" '[ "$(calls gemini)" = 1 ] && has "$OUT" "every PR is reviewed"'
  OUT=""
fi

if want T16 && [ "${CGW_LIVE:-0}" = 1 ]; then begin T16 "Live Codex smoke test (spends Plus usage)"
  setup_repo; optin
  PATH="$ORIG_PATH"; export PATH="$STUBS-none:$ORIG_PATH"
  try_commit src/live.js "export const add = (a, b) => a + b;"
  check "a real Codex review returns a verdict" bash -c "printf '%s' \"\$1\" | grep -qE 'REVIEW PASSED|REVIEW FAILED'" _ "$OUT"
  export PATH="$STUBS:$ORIG_PATH"
  OUT=""
fi

echo ""
echo "bash $BASH_VERSION: $PASS passed, $FAIL failed"
if [ "$FAIL" -gt 0 ]; then printf 'Failed:%s\n' "$FAILED"; exit 1; fi
exit 0
