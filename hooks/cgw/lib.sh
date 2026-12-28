# claude-gemini-workflow shared library
# -------------------------------------
# Sourced (never executed) by hooks/pre-commit and hooks/cgw/review-pr. The
# caller sets ROOT before sourcing, sources the conf itself at top level (so
# arrays declared there stay global), then calls cgw_apply_defaults.
#
# Bash 3.2 compatible (macOS system bash) and safe under `set -euo pipefail`:
# every possibly-empty array is expanded with ${a[@]+"${a[@]}"}.

# --- output ------------------------------------------------------------------
cgw_setup_output() {
  # Color only when stderr is an interactive terminal; plain text when captured
  # (e.g. by the Claude agent) so no escape codes leak into logs.
  if [ -t 2 ]; then
    C_GREEN=$'\033[32m'; C_RED=$'\033[31m'; C_YELLOW=$'\033[33m'
    C_BOLD=$'\033[1m';   C_RESET=$'\033[0m'
  else
    C_GREEN=""; C_RED=""; C_YELLOW=""; C_BOLD=""; C_RESET=""
  fi
  RULE="────────────────────────────────────────────"
}
emit() { printf '%s\n' "$1" >&2; }

# Print a red box with a title and detail lines, then exit 1.
cgw_block() {
  local title="$1"; shift
  emit ""
  emit "${C_RED}${C_BOLD}${RULE}${C_RESET}"
  emit "${C_RED}${C_BOLD} ✗ ${title}${C_RESET}"
  emit "${C_RED}${C_BOLD}${RULE}${C_RESET}"
  local line
  for line in "$@"; do emit "${C_RED} ✗${C_RESET} ${line}"; done
  emit ""
  exit 1
}

# --- configuration ---------------------------------------------------------
# The conf is gitignored, so a linked worktree has none of its own: fall back to
# the main checkout's copy (the parent of the common git dir).
cgw_conf_path() {
  local conf="$ROOT/.claude-gemini-workflow.conf" main_root
  if [ ! -f "$conf" ]; then
    main_root="$(cd "$(git rev-parse --git-common-dir)/.." && pwd)"
    conf="$main_root/.claude-gemini-workflow.conf"
  fi
  printf '%s\n' "$conf"
}

cgw_apply_defaults() {
  REVIEWER_CMD="${REVIEWER_CMD:-gemini}"
  REVIEWER_MODEL="${REVIEWER_MODEL:-}"
  REVIEW_MODE="${REVIEW_MODE:-block}"
  # One reviewer unless the conf opts into a chain. A conf that only sets
  # REVIEWER_CMD behaves exactly as it did before chains existed.
  REVIEWER_CHAIN="${REVIEWER_CHAIN:-$REVIEWER_CMD}"
  GEMINI_MODEL="${GEMINI_MODEL:-$REVIEWER_MODEL}"
  CODEX_MODEL="${CODEX_MODEL:-gpt-6.1-terra}"
  CODEX_EFFORT="${CODEX_EFFORT:-medium}"
  CODEX_TIMEOUT_SECONDS="${CODEX_TIMEOUT_SECONDS:-120}"
  CODEX_LIMIT_PERCENT="${CODEX_LIMIT_PERCENT:-100}"
  REVIEW_TIMEOUT_SECONDS="${REVIEW_TIMEOUT_SECONDS:-1200}"
  REVIEW_CONTEXT_MAX_BYTES="${REVIEW_CONTEXT_MAX_BYTES:-60000}"
  REVIEW_CONTEXT_MAX_FILE_BYTES="${REVIEW_CONTEXT_MAX_FILE_BYTES:-30000}"
  REVIEW_REFERENCED_FILES="${REVIEW_REFERENCED_FILES:-1}"
  CGW_HAS_CODEX=0
  case " $REVIEWER_CHAIN " in *" codex "*) CGW_HAS_CODEX=1 ;; esac
  # Docs-only commits skip the commit review only when Codex is in the chain
  # (docs never trigger a PR review either). Gemini-only installs keep reviewing them.
  REVIEW_SKIP_DOCS_ONLY="${REVIEW_SKIP_DOCS_ONLY:-$CGW_HAS_CODEX}"
  if ! declare -p DOCS_ONLY_PATTERNS >/dev/null 2>&1; then
    # Extensions only, no whole-directory wildcard: code or a schema under docs/
    # is still reviewed.
    DOCS_ONLY_PATTERNS=( '*.md' '**/*.md' '*.mdx' '**/*.mdx' '*.txt' '**/*.txt'
                         '*.rst' '**/*.rst' 'LICENSE' )
  fi
  # Files that steer the reviewers and agents: never docs-only, at any depth.
  DOCS_NEVER_PATTERNS=( '**/GEMINI.md' '**/CLAUDE.md' '**/AGENTS.md' '**/decisions.md'
                        '**/.claude/**' '**/templates/**' )
  if ! declare -p REVIEW_SENSITIVE_PATHS >/dev/null 2>&1; then
    REVIEW_SENSITIVE_PATHS=()
  fi
  # Test files: changes only to these (or to docs) never make a PR sensitive.
  if ! declare -p REVIEW_TEST_PATTERNS >/dev/null 2>&1; then
    REVIEW_TEST_PATTERNS=( '**/*.test.*' '**/*.spec.*' '**/*_test.*' '**/__tests__/**'
                           '**/test/**' '**/tests/**' '**/e2e/**' )
  fi
}

# --- withheld (generated / vendored) files -----------------------------------
# Patterns are git pathspec globs WITHOUT the `:(exclude,glob)` prefix, which is
# added here. REVIEW_EXCLUDE replaces the defaults; REVIEW_EXCLUDE_EXTRA adds.
#
# On `apps/*/migrations/**`: framework-generated migrations are noise. Do NOT
# generalize this to `**/migrations/**`: hand written schema migrations carry the
# constraints and invariants application code depends on, and are among the most
# important files a reviewer can see.
#
# `declare -p` rather than ${REVIEW_EXCLUDE+set}: bash 3.2 resolves ${arr+set}
# against element 0, so an explicitly empty REVIEW_EXCLUDE=() would read as
# unset and silently get the defaults back. Declared-but-empty means "review
# everything".
cgw_build_excludes() {
  local pattern
  REVIEW_EXCLUDE_DEFAULT=(
    '**/pnpm-lock.yaml'
    '**/package-lock.json'
    '**/yarn.lock'
    '**/bun.lockb'
    '**/node_modules/**'
    '**/.next/**'
    'apps/*/migrations/**'
  )
  if declare -p REVIEW_EXCLUDE >/dev/null 2>&1; then
    REVIEW_PATTERNS=( ${REVIEW_EXCLUDE[@]+"${REVIEW_EXCLUDE[@]}"} )
  else
    REVIEW_PATTERNS=( "${REVIEW_EXCLUDE_DEFAULT[@]}" )
  fi
  if declare -p REVIEW_EXCLUDE_EXTRA >/dev/null 2>&1; then
    REVIEW_PATTERNS+=( ${REVIEW_EXCLUDE_EXTRA[@]+"${REVIEW_EXCLUDE_EXTRA[@]}"} )
  fi
  EXCLUDES=()
  for pattern in ${REVIEW_PATTERNS[@]+"${REVIEW_PATTERNS[@]}"}; do
    EXCLUDES+=( ":(exclude,glob)$pattern" )
  done
}

# Print the paths on stdin that match any of the glob arguments. Same glob
# meaning as git's `:(glob)` pathspec: `*` and `?` stay inside one directory,
# `**/` matches any number of directories (including none), `/**` everything
# below.
cgw_match_globs() {
  perl -e '
    my @re;
    for my $g (@ARGV) {
      my $r = "";
      while (length $g) {
        if    ($g =~ s{^\*\*/}{}) { $r .= "(?:.*/)?" }
        elsif ($g =~ s{^\*\*}{})  { $r .= ".*" }
        elsif ($g =~ s{^\*}{})    { $r .= "[^/]*" }
        elsif ($g =~ s{^\?}{})    { $r .= "[^/]" }
        else  { $g =~ s{^(.)}{}s; $r .= quotemeta($1) }
      }
      push @re, qr{^$r$};
    }
    @ARGV = ();
    while (my $p = <STDIN>) {
      chomp $p;
      next if $p eq "";
      for my $re (@re) { if ($p =~ $re) { print "$p\n"; last } }
    }
  ' -- "$@"
}

# True when every path in the file is documentation and none steers a reviewer.
cgw_is_docs_only() {
  local paths_file="$1" total docs never
  total="$(grep -c . "$paths_file" || true)"
  [ "$total" -gt 0 ] || return 1
  never="$(cgw_match_globs "${DOCS_NEVER_PATTERNS[@]}" < "$paths_file" | grep -c . || true)"
  [ "$never" -eq 0 ] || return 1
  docs="$(cgw_match_globs ${DOCS_ONLY_PATTERNS[@]+"${DOCS_ONLY_PATTERNS[@]}"} < "$paths_file" | grep -c . || true)"
  [ "$docs" -eq "$total" ]
}

# Paths on stdin that are code in a sensitive area: printed as "area<TAB>path".
# Tests and docs never count (a steering file such as GEMINI.md is not "docs").
cgw_sensitive_code_paths() {
  local tmp entry area glob
  tmp="$(mktemp "${TMPDIR:-/tmp}/cgw-paths.XXXXXX")"
  cat > "$tmp"
  {
    cgw_match_globs ${REVIEW_TEST_PATTERNS[@]+"${REVIEW_TEST_PATTERNS[@]}"} < "$tmp"
    cgw_match_globs ${DOCS_ONLY_PATTERNS[@]+"${DOCS_ONLY_PATTERNS[@]}"} < "$tmp" \
      | grep -vxF -f <(cgw_match_globs "${DOCS_NEVER_PATTERNS[@]}" < "$tmp"; printf '%s\n' '/dev/null/none') || true
  } | sort -u > "$tmp.skip"
  grep -vxF -f <(cat "$tmp.skip"; printf '%s\n' '/dev/null/none') "$tmp" > "$tmp.code" || true
  for entry in ${REVIEW_SENSITIVE_PATHS[@]+"${REVIEW_SENSITIVE_PATHS[@]}"}; do
    area="${entry%%|*}"; glob="${entry#*|}"
    [ -n "$area" ] && [ -n "$glob" ] && [ "$area" != "$entry" ] || continue
    cgw_match_globs "$glob" < "$tmp.code" | sed "s|^|$area	|"
  done
  rm -f "$tmp" "$tmp.skip" "$tmp.code"
}

# --- prompt pieces -----------------------------------------------------------
# The reviewer CLI expands @-prefixed tokens into file paths BEFORE the model
# sees the prompt, so `@media` or `@scope/pkg` arrives corrupted and the review
# is of text that was never written. A word joiner after each @ stops the token
# matching and is invisible to the model.
neutralise_at() {
  perl -CSD -pe 's/@/@\x{2060}/g'
}

CGW_SENSITIVE_AREAS="sign-in and sign-up; permissions and tenancy; payments and seats; usage limits; saved data and migrations; account export and deletion; recordings; scoring"

# The verdict contract and rubric shared by the commit gate and the PR review.
cgw_rubric() {
  printf '%s\n' "Respond with EXACTLY one of these on the FIRST line:"
  printf '%s\n' "  STATUS: APPROVED"
  printf '%s\n' "  STATUS: REJECTED"
  printf '%s\n' "After the STATUS line, ALWAYS list -- as separate bulleted lines each starting with '- ' -- the specific things you verified (files, functions, migrations, behaviors); give 2-5 bullets. This applies to APPROVED as much as REJECTED. Never approve without listing what you verified."
  printf '%s\n' "Start every finding bullet with a tag: '[in diff]' when the claim rests only on lines shown in this prompt, or '[outside diff]' when it depends on code you cannot see here (a caller, a definition, another file). Be honest about which: the author will check [outside diff] claims before changing anything."
  printf '%s\n' "If REJECTED, each finding names the problem and ends with a concise, actionable, file-anchored fix. Reject only for: correctness regressions introduced by this change, security issues in the changed lines, broken contracts (signatures, callers/callees, schemas) visible in the diff, or missing tests in a sensitive area (below) -- never for style nitpicks."
  printf '%s\n' "Missing tests are grounds to REJECT only when the change affects a sensitive area: ${CGW_SENSITIVE_AREAS}. For any other untested change, add a bullet starting '- NOTE:' and do not reject for it. NOTE bullets never block."
}

# "Files in sensitive areas" section for the paths in $1 (one per line).
cgw_sensitive_hints() {
  local paths_file="$1" entry area glob hits any=0
  for entry in ${REVIEW_SENSITIVE_PATHS[@]+"${REVIEW_SENSITIVE_PATHS[@]}"}; do
    area="${entry%%|*}"; glob="${entry#*|}"
    [ -n "$area" ] && [ -n "$glob" ] && [ "$area" != "$entry" ] || continue
    hits="$(cgw_match_globs "$glob" < "$paths_file" || true)"
    [ -n "$hits" ] || continue
    if [ "$any" = 0 ]; then
      printf '%s\n' "=== FILES IN SENSITIVE AREAS (from the project's REVIEW_SENSITIVE_PATHS) ==="
      printf '%s\n' "These changed files are in areas where missing tests ARE grounds to reject. Files not listed may still be sensitive; judge from their content."
      any=1
    fi
    printf '%s\n' "$hits" | sed "s|^|  - [$area] |"
  done
  [ "$any" = 1 ] && printf '\n'
  return 0
}

cgw_withheld_section() {
  local file="$1"
  [ -s "$file" ] || return 0
  printf '%s\n' "=== FILES WITHHELD FROM THE DIFF BELOW ==="
  printf '%s\n' "The files listed here ARE part of this change, but their contents were deliberately withheld because they are generated or vendored rather than hand written: lockfiles, dependency trees, build output, and generated migration files."
  printf '%s\n' "Do NOT treat their absence as an omission by the author, do NOT ask to see them, and do NOT reject the change because they are missing. If a hand written change below implies one of them should have changed too, you may say so in a bullet, but judge only the hand written changes."
  printf '\n'
  sed 's/^/  - /' "$file" | neutralise_at
  printf '\n'
}

cgw_deleted_section() {
  local file="$1"
  [ -s "$file" ] || return 0
  printf '%s\n' "=== FILES DELETED BY THIS CHANGE ==="
  printf '%s\n' "These files no longer exist after this change. Code and tests that expect them gone are consistent with the change; do not report them as missing or still present."
  printf '\n'
  sed 's/^/  - /' "$file" | neutralise_at
  printf '\n'
}

# --- reviewers ---------------------------------------------------------------
cgw_find_timeout() {
  TIMEOUT_BIN="$(command -v timeout || command -v gtimeout || true)"
  [ -n "$TIMEOUT_BIN" ]
}

# The Gemini reviewer gets NO tools: it reviews only what is piped to it. This
# settings file is loaded only for the review call, as the system settings layer,
# which overrides user and workspace settings: an allowlist naming no real tool,
# every built-in tool excluded as a second guard, and no MCP server allowed.
cgw_write_gemini_settings() {
  cat > "$1" <<'JSON'
{
  "tools": {
    "core": ["__no_tools_for_the_reviewer__"],
    "exclude": ["run_shell_command", "read_file", "read_many_files", "list_directory", "glob",
                "search_file_content", "grep_search", "write_file", "replace", "web_fetch",
                "google_web_search", "save_memory", "write_todos", "codebase_investigator",
                "activate_skill"]
  },
  "mcp": { "allowed": ["__none__"] }
}
JSON
}

# cgw_run_cli CMD MODEL PROMPT OUT ERR SECONDS -> exit code of the reviewer
# (124/137 = timed out). Any stdin-prompt CLI works; gemini is the default.
cgw_run_cli() {
  local cmd="$1" model="$2" prompt="$3" out="$4" err="$5" secs="$6" rc=0
  local margs=()
  [ -n "$model" ] && margs=(-m "$model")
  GEMINI_CLI_SYSTEM_SETTINGS_PATH="$CGW_GEMINI_SETTINGS" \
    "$TIMEOUT_BIN" -k 15 "$secs" "$cmd" ${margs[@]+"${margs[@]}"} \
    < "$prompt" > "$out" 2> "$err" || rc=$?
  return "$rc"
}

# Hints for a failed Gemini-style CLI call, from its stderr.
cgw_cli_error_hints() {
  local err_text="$1"
  if printf '%s' "$err_text" | grep -qiE 'API_KEY_INVALID|API key not valid'; then
    emit "${C_YELLOW}[cgw] The reviewer's API key was rejected. Check GEMINI_API_KEY. (Keys with the"
    emit "      newer 'AQ.' prefix are valid; a fresh key can take a few minutes to work.)${C_RESET}"
  elif printf '%s' "$err_text" | grep -qiE 'UNAUTHENTICATED|ACCESS_TOKEN_TYPE_UNSUPPORTED'; then
    emit "${C_YELLOW}[cgw] The reviewer is not authenticated or sent a stale credential. Run the"
    emit "      reviewer CLI interactively and re-select the auth method.${C_RESET}"
  elif printf '%s' "$err_text" | grep -qiE 'RESOURCE_EXHAUSTED|Payment Required|credits are depleted|"code": *(402|429)'; then
    emit "${C_YELLOW}[cgw] The reviewer's API refused for quota or billing (402/429). Top up or wait.${C_RESET}"
  else
    emit "${C_YELLOW}[cgw] Common cause: Gemini needs to trust this folder. Add"
    emit "      'export GEMINI_CLI_TRUST_WORKSPACE=true' to .claude-gemini-workflow.conf, or run"
    emit "      'gemini' here once to trust it.${C_RESET}"
  fi
}

# Codex usage preflight: prints "limit<TAB>why", "ok<TAB>..." or "unknown<TAB>why".
cgw_codex_preflight() {
  local out
  out="$("$TIMEOUT_BIN" -k 2 15 python3 "$CGW_CODEX_LIMITS" "$CODEX_LIMIT_PERCENT" 2>/dev/null || true)"
  [ -n "$out" ] || out="unknown	the limit check did not answer"
  printf '%s\n' "$out"
}

# cgw_run_codex PROMPT LAST_MSG EVENTS ERR
# Sets CGW_CODEX_RESULT (ok|limit|error|timeout|tripwire) and CGW_CODEX_CAUSE.
#
# Isolation: Codex runs from a fresh empty folder, with the shell and code-mode
# tools disabled and no user config loaded. The read-only sandbox alone does NOT
# keep it out of files: with tools on, it read a file outside its folder. Local
# only: no --cloud / --env, ever.
cgw_run_codex() {
  local prompt="$1" last="$2" events="$3" err="$4" rc=0 line
  # Normalised absolute path: Codex refuses paths with `..` or `//` in them.
  CGW_CODEX_EMPTY="$(mktemp -d "${TMPDIR:-/tmp}/cgw-codex.XXXXXX")"
  CGW_CODEX_EMPTY="$(cd "$CGW_CODEX_EMPTY" && pwd -P)"
  : > "$last"
  ( cd "$CGW_CODEX_EMPTY" && "$TIMEOUT_BIN" -k 10 "$CODEX_TIMEOUT_SECONDS" codex exec \
      --ephemeral --ignore-user-config --ignore-rules --skip-git-repo-check \
      -s read-only -c 'approval_policy="never"' --web-search disabled --no-subagents \
      --disable shell_tool --disable code_mode_host --disable plugins --disable apps \
      --disable browser_use --disable browser_use_external --disable computer_use \
      --disable image_generation --disable multi_agent --disable goals \
      -m "$CODEX_MODEL" --effort "$CODEX_EFFORT" --json -C "$CGW_CODEX_EMPTY" \
      -o "$last" - < "$prompt" > "$events" 2> "$err" ) || rc=$?
  rm -rf "$CGW_CODEX_EMPTY"; CGW_CODEX_EMPTY=""
  if [ "$rc" -eq 124 ] || [ "$rc" -eq 137 ]; then
    CGW_CODEX_RESULT="timeout"; CGW_CODEX_CAUSE="no answer within ${CODEX_TIMEOUT_SECONDS}s"
    return 0
  fi
  line="$(python3 "$CGW_CODEX_EVENTS" "$events" "$err" "$rc" 2>/dev/null || true)"
  [ -n "$line" ] || line="error	could not read the Codex event stream"
  CGW_CODEX_RESULT="${line%%	*}"
  CGW_CODEX_CAUSE="${line#*	}"
}

cgw_cleanup() {
  if [ -n "${CGW_CODEX_EMPTY:-}" ]; then rm -rf "$CGW_CODEX_EMPTY"; fi
  return 0
}

# Run REVIEWER_CHAIN over PROMPT. Each backend after the first is used ONLY when
# the one before it reached its usage limit; every other failure blocks.
# On success sets CGW_VERDICT_FILE and CGW_REVIEWER (a display name).
# $1 = prompt file, $2 = scratch dir, $3 = what is being reviewed ("commit"/"PR part").
cgw_review_chain() {
  local prompt="$1" scratch="$2" what="$3" backend pre rc err_text model_note
  CGW_VERDICT_FILE=""; CGW_REVIEWER=""; CGW_LIMIT_NOTE=""
  for backend in $REVIEWER_CHAIN; do
    case "$backend" in
      codex)
        command -v codex >/dev/null 2>&1 || cgw_block "CODEX NOT FOUND, ${what} BLOCKED" \
          "REVIEWER_CHAIN names codex, but it is not on PATH." \
          "Install it: npm install -g @openai/codex, then: codex login (choose ChatGPT)."
        command -v python3 >/dev/null 2>&1 || cgw_block "PYTHON3 NOT FOUND, ${what} BLOCKED" \
          "The Codex reviewer needs python3 to read its event stream and usage limits."
        pre="$(cgw_codex_preflight)"
        if [ "${pre%%	*}" = "limit" ]; then
          CGW_LIMIT_NOTE="Codex limit reached (${pre#*	})"
          emit "${C_YELLOW}[cgw] ${CGW_LIMIT_NOTE}; reviewing with the next reviewer in REVIEWER_CHAIN.${C_RESET}"
          continue
        fi
        emit "[cgw] Reviewing ${what} with Codex ($CODEX_MODEL, $CODEX_EFFORT effort)...${CGW_REVIEW_NOTE:-}"
        cgw_run_codex "$prompt" "$scratch/codex-last.txt" "$scratch/codex.jsonl" "$scratch/codex.err"
        case "$CGW_CODEX_RESULT" in
          ok)
            CGW_VERDICT_FILE="$scratch/codex-last.txt"; CGW_REVIEWER="Codex ($CODEX_MODEL)"
            return 0 ;;
          limit)
            CGW_LIMIT_NOTE="Codex limit reached ($CGW_CODEX_CAUSE)"
            emit "${C_YELLOW}[cgw] ${CGW_LIMIT_NOTE}; reviewing with the next reviewer in REVIEWER_CHAIN.${C_RESET}"
            continue ;;
          timeout)
            cgw_block "CODEX REVIEW TIMED OUT, ${what} BLOCKED" \
              "Codex gave no answer within ${CODEX_TIMEOUT_SECONDS}s (CODEX_TIMEOUT_SECONDS)." \
              "A timeout is not a usage limit, so it does not fall back. Retry." ;;
          tripwire)
            cgw_block "CODEX USED A TOOL, review void, ${what} BLOCKED" \
              "$CGW_CODEX_CAUSE." \
              "Codex must review with no tools. A Codex update may have re-enabled one: check its feature flags." ;;
          *)
            if printf '%s' "$CGW_CODEX_CAUSE" | grep -qiE 'log ?in|auth|401|unauthori|token'; then
              cgw_block "CODEX REVIEW FAILED, ${what} BLOCKED" "$CGW_CODEX_CAUSE" \
                "Codex looks signed out. Run: codex login (choose ChatGPT), then retry."
            fi
            cgw_block "CODEX REVIEW FAILED, ${what} BLOCKED" "$CGW_CODEX_CAUSE" \
              "Only a usage limit falls back to the next reviewer; every other Codex failure blocks. Retry." ;;
        esac
        ;;
      *)
        command -v "$backend" >/dev/null 2>&1 || cgw_block "REVIEWER NOT FOUND, ${what} BLOCKED" \
          "Reviewer '$backend' is not on PATH, so the change cannot be reviewed."
        model_note="CLI default model"; [ -n "$GEMINI_MODEL" ] && model_note="$GEMINI_MODEL"
        emit "[cgw] Reviewing ${what} with $backend ($model_note)...${CGW_REVIEW_NOTE:-}"
        rc=0
        cgw_run_cli "$backend" "$GEMINI_MODEL" "$prompt" "$scratch/review.out" "$scratch/review.err" \
          "$REVIEW_TIMEOUT_SECONDS" || rc=$?
        if [ "$rc" -eq 124 ] || [ "$rc" -eq 137 ]; then
          cgw_block "REVIEW TIMED OUT after ${REVIEW_TIMEOUT_SECONDS}s, ${what} BLOCKED" \
            "The reviewer did not answer in time, so this ${what} was not reviewed." \
            "Retry, or shrink the diff (generated files can go in REVIEW_EXCLUDE_EXTRA)."
        fi
        if [ "$rc" -ne 0 ]; then
          err_text="$(cat "$scratch/review.err" 2>/dev/null || true)"
          emit ""
          emit "${C_RED}${C_BOLD}${RULE}${C_RESET}"
          emit "${C_RED}${C_BOLD} ✗ REVIEW DID NOT RUN, ${what} BLOCKED (fail closed)${C_RESET}"
          emit "${C_RED}${C_BOLD}${RULE}${C_RESET}"
          [ -s "$scratch/review.out" ] && emit "$(cat "$scratch/review.out")"
          emit "$err_text"
          emit ""
          cgw_cli_error_hints "$err_text"
          emit "${C_RED}[cgw] A reviewer error never lets a change through unreviewed. Retry once the reviewer works.${C_RESET}"
          emit ""
          exit 1
        fi
        CGW_VERDICT_FILE="$scratch/review.out"; CGW_REVIEWER="$backend ($model_note)"
        return 0
        ;;
    esac
  done
  cgw_block "NO REVIEWER AVAILABLE, ${what} BLOCKED" \
    "${CGW_LIMIT_NOTE:-Every reviewer in REVIEWER_CHAIN was unavailable}." \
    "REVIEWER_CHAIN=\"$REVIEWER_CHAIN\" has no reviewer left to fall back to."
}

# --- verdicts ----------------------------------------------------------------
# Prints APPROVED, REJECTED or UNCLEAR. A REJECTED anywhere wins.
cgw_verdict() {
  if grep -qiE 'STATUS:[[:space:]]*REJECTED' "$1" 2>/dev/null; then echo REJECTED
  elif grep -qiE 'STATUS:[[:space:]]*APPROVED' "$1" 2>/dev/null; then echo APPROVED
  else echo UNCLEAR
  fi
}

# Render the reviewer's bullets. $1 = APPROVED|REJECTED, $2 = verdict file.
# NOTE bullets are shown in yellow and never block.
cgw_render_bullets() {
  local kind="$1" file="$2" mark color detail line clean
  if [ "$kind" = APPROVED ]; then mark="✓"; color="$C_GREEN"; else mark="✗"; color="$C_RED"; fi
  detail="$(grep -viE '^[[:space:]]*STATUS:' "$file" | grep -v '^[[:space:]]*$' || true)"
  if [ -z "$detail" ]; then emit "${color} ${mark}${C_RESET} (no detail provided)"; return 0; fi
  printf '%s\n' "$detail" | while IFS= read -r line; do
    clean="$(printf '%s' "$line" | sed -E 's/^[[:space:]]*[-*][[:space:]]*//')"
    if printf '%s' "$clean" | grep -qiE '^(\[[a-z ]+\][[:space:]]*)?NOTE:'; then
      emit "${C_YELLOW} •${C_RESET} ${clean}"
    else
      emit "${color} ${mark}${C_RESET} ${clean}"
    fi
  done
}

# True when a finding is tagged [outside diff].
cgw_has_outside_diff() {
  grep -qiE '\[outside[ -]diff\]' "$1" 2>/dev/null
}

cgw_outside_diff_message() {
  emit "${C_YELLOW}[cgw] A finding is about code outside the diff. Before changing anything, open that"
  emit "      code and check the claim. If it is wrong, do not change code to satisfy it: take it"
  emit "      to the gate-arbiter.${C_RESET}"
}
