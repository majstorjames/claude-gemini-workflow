#!/usr/bin/env bash
#
# Installer for the claude-gemini-workflow kit.
#
# Run from inside the target git repository:
#     bash ~/tools/claude-gemini-workflow/install.sh [--dry-run]
#
# Non-destructive: it NEVER overwrites your CLAUDE.md / GEMINI.md content. It only
# adds/refreshes the block between the marker comments, backs up anything it
# touches, and skips files that already exist (config, plan templates, hook).
#
set -euo pipefail

DRY_RUN=0
ASSUME_YES=0
for arg in "$@"; do
  case "$arg" in
    --dry-run)   DRY_RUN=1 ;;
    --yes|-y)    ASSUME_YES=1 ;;
    *) echo "Unknown option: $arg (supported: --dry-run, --yes)" >&2; exit 2 ;;
  esac
done

SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" || {
  echo "Error: not inside a git repository. cd into your repo and re-run." >&2
  exit 1
}

# Opt-out sentinel: a repo that retired the workflow marks it with this file
# (first line = the repo's stated reason, ideally a pointer to a decision doc).
# Checked before anything is touched so a habitual re-run can't quietly revert a
# documented retirement decision. Applies to --dry-run too.
DISABLE_SENTINEL="$ROOT/.claude-gemini-workflow.disabled"
if [ -f "$DISABLE_SENTINEL" ]; then
  IFS= read -r reason < "$DISABLE_SENTINEL" || true
  [ -n "$reason" ] && printf '%s\n' "$reason"
  echo "workflow disabled in this repo — nothing installed. Delete .claude-gemini-workflow.disabled to re-enable."
  exit 0
fi

# 0) hard prerequisites, checked before anything is touched. The hooks fail
#    closed without them, so installing them anyway would only block commits.
MISSING_TOOLS=""
command -v timeout >/dev/null 2>&1 || command -v gtimeout >/dev/null 2>&1 \
  || MISSING_TOOLS="$MISSING_TOOLS timeout(1) (older macOS: brew install coreutils, which provides gtimeout)"
command -v perl >/dev/null 2>&1 || MISSING_TOOLS="$MISSING_TOOLS; perl"
command -v jq >/dev/null 2>&1 || MISSING_TOOLS="$MISSING_TOOLS; jq (macOS: brew install jq)"
MISSING_TOOLS="${MISSING_TOOLS#; }"; MISSING_TOOLS="${MISSING_TOOLS# }"
if [ -n "$MISSING_TOOLS" ]; then
  echo "Error: missing required tools: $MISSING_TOOLS" >&2
  if [ "$DRY_RUN" = 1 ]; then
    echo "(dry run continues so you can see what would change; a real install stops here)" >&2
  else
    echo "Install them and re-run. Nothing was changed." >&2
    exit 1
  fi
fi

START_MARK="<!-- claude-gemini-workflow:start -->"
END_MARK="<!-- claude-gemini-workflow:end -->"

# Inject a marked section into a target markdown file without disturbing the
# rest of the file. Replaces the block if the markers exist, appends it if they
# don't, creates the file if it's absent.
inject_section() {
  local target="$1" section="$2"
  local tmp; tmp="$(mktemp)"

  if [ ! -f "$target" ]; then
    cat "$section" > "$tmp"
  elif grep -qF "$START_MARK" "$target"; then
    awk -v start="$START_MARK" -v end="$END_MARK" -v blockfile="$section" '
      index($0, start) && !done {
        while ((getline line < blockfile) > 0) print line
        close(blockfile); done=1; inblock=1; next
      }
      inblock && index($0, end) { inblock=0; next }
      inblock { next }
      { print }
    ' "$target" > "$tmp"
  else
    cat "$target" > "$tmp"
    printf '\n' >> "$tmp"
    cat "$section" >> "$tmp"
  fi

  if [ "$DRY_RUN" = 1 ]; then
    echo "=== $target ==="
    if [ -f "$target" ]; then
      diff -u "$target" "$tmp" || true
    else
      echo "(would create new file)"
      cat "$tmp"
    fi
    rm -f "$tmp"
  else
    [ -f "$target" ] && cp "$target" "$target.bak"
    mv "$tmp" "$target"
    echo "  updated $target${target:+ (backup: $target.bak)}"
  fi
}

echo "Installing claude-gemini-workflow into: $ROOT"
[ "$DRY_RUN" = 1 ] && echo "(dry run — no files will be written)"

# 1) CLAUDE.md / GEMINI.md scaffolds
inject_section "$ROOT/CLAUDE.md" "$SRC_DIR/templates/CLAUDE.section.md"
inject_section "$ROOT/GEMINI.md" "$SRC_DIR/templates/GEMINI.section.md"

# 2) docs/plans templates (create-if-missing)
if [ "$DRY_RUN" != 1 ]; then
  mkdir -p "$ROOT/docs/plans"
fi
for f in CLAUDE_PLAN.template.md GEMINI_FEEDBACK.template.md; do
  dest="$ROOT/docs/plans/$f"
  if [ -f "$dest" ]; then
    echo "  skip docs/plans/$f (exists)"
  elif [ "$DRY_RUN" = 1 ]; then
    echo "  would create docs/plans/$f"
  else
    cp "$SRC_DIR/templates/docs/plans/$f" "$dest"
    echo "  created docs/plans/$f"
  fi
done

# 2b) gate-arbiter agent (create-if-missing). Same policy as the plan templates:
#     an existing arbiter is NEVER overwritten — it holds the repo's hand-written
#     undismissable-concerns list, which a refresh would silently destroy. Nothing
#     is backed up because nothing existing is touched.
ARBITER_SRC="$SRC_DIR/templates/agents/gate-arbiter.template.md"
ARBITER_DEST="$ROOT/.claude/agents/gate-arbiter.md"
ARBITER_CREATED=0
if [ -f "$ARBITER_DEST" ]; then
  echo "  skip .claude/agents/gate-arbiter.md (exists)"
elif [ "$DRY_RUN" = 1 ]; then
  echo "  would create .claude/agents/gate-arbiter.md"
  ARBITER_CREATED=1
else
  mkdir -p "$ROOT/.claude/agents"
  cp "$ARBITER_SRC" "$ARBITER_DEST"
  echo "  created .claude/agents/gate-arbiter.md"
  ARBITER_CREATED=1
fi

# 2b') builder + scout agents (create-if-missing). Same never-overwrite policy:
#      a repo may have tuned its own implementer (scope rules, test commands).
for AGENT in implementer scout; do
  AGENT_SRC="$SRC_DIR/templates/agents/$AGENT.template.md"
  AGENT_DEST="$ROOT/.claude/agents/$AGENT.md"
  if [ -f "$AGENT_DEST" ]; then
    echo "  skip .claude/agents/$AGENT.md (exists)"
  elif [ "$DRY_RUN" = 1 ]; then
    echo "  would create .claude/agents/$AGENT.md"
  else
    mkdir -p "$ROOT/.claude/agents"
    cp "$AGENT_SRC" "$AGENT_DEST"
    echo "  created .claude/agents/$AGENT.md"
  fi
done

# 2c) escalation ledger (create-if-missing). The arbiter template instructs the
#     arbiter to read decisions.md before ruling, so ship the file it expects
#     instead of leaving a dangling reference. Never overwritten — it accumulates
#     the user's rulings, exactly what a refresh must not discard.
LEDGER="$ROOT/decisions.md"
if [ -f "$LEDGER" ]; then
  echo "  skip decisions.md (exists)"
elif [ "$DRY_RUN" = 1 ]; then
  echo "  would create decisions.md"
else
  printf '%s\n' "# Escalation ledger: gate dispute rulings. One line per ruling. Read by gate-arbiter before ruling." > "$LEDGER"
  echo "  created decisions.md"
fi

# 3) pre-commit hook and its helpers. Installed into the COMMON git dir, so
#    every linked worktree uses the same hook and finds the helpers beside it
#    (in hooks/cgw/): lib.sh, referenced-files.sh, the Codex helpers and the PR
#    review script.
GIT_COMMON_DIR="$(cd "$(git rev-parse --git-common-dir)" && pwd)"
HOOK="$GIT_COMMON_DIR/hooks/pre-commit"
CGW_DIR="$GIT_COMMON_DIR/hooks/cgw"
if [ "$DRY_RUN" = 1 ]; then
  echo "  would install .git/hooks/pre-commit and its helpers in .git/hooks/cgw/"
else
  mkdir -p "$GIT_COMMON_DIR/hooks" "$CGW_DIR"
  for helper in lib.sh referenced-files.sh codex-events.py codex-limits.py review-pr; do
    cp "$SRC_DIR/hooks/cgw/$helper" "$CGW_DIR/$helper"
  done
  chmod +x "$CGW_DIR/referenced-files.sh" "$CGW_DIR/codex-events.py" "$CGW_DIR/codex-limits.py" "$CGW_DIR/review-pr"
  echo "  installed .git/hooks/cgw/ (lib.sh, referenced-files.sh, codex-events.py, codex-limits.py, review-pr)"
  if [ -f "$HOOK" ]; then
    cp "$HOOK" "$HOOK.bak"
    echo "  backed up existing pre-commit hook -> pre-commit.bak"
  fi
  cp "$SRC_DIR/hooks/pre-commit" "$HOOK"
  chmod +x "$HOOK"
  echo "  installed .git/hooks/pre-commit"
fi

# 3b) Claude Code plan-review hook (ExitPlanMode) + settings registration.
#     The plan-mode analogue of the pre-commit gate: a PreToolUse hook that runs
#     the reviewer over the plan Claude submits. The script is copied into the
#     repo (self-contained, like the git hook); the registration goes into the
#     git-ignored `.claude/settings.local.json` so it never clobbers a
#     team-shared `.claude/settings.json`. $CLAUDE_PROJECT_DIR is expanded by
#     Claude Code at hook time, keeping the command path relocatable.
CC_HOOK_DIR="$ROOT/.claude/hooks"
CC_HOOK="$CC_HOOK_DIR/plan-review"
CC_SETTINGS="$ROOT/.claude/settings.local.json"
CC_CMD='$CLAUDE_PROJECT_DIR/.claude/hooks/plan-review'

if [ "$DRY_RUN" = 1 ]; then
  echo "  would install .claude/hooks/plan-review"
  echo "  would register PreToolUse/ExitPlanMode hook in .claude/settings.local.json"
else
  mkdir -p "$CC_HOOK_DIR"
  cp "$SRC_DIR/hooks/plan-review" "$CC_HOOK"
  chmod +x "$CC_HOOK"
  echo "  installed .claude/hooks/plan-review"

  if command -v jq >/dev/null 2>&1; then
    tmp="$(mktemp)"
    if [ -f "$CC_SETTINGS" ]; then
      cp "$CC_SETTINGS" "$CC_SETTINGS.bak"
      # Idempotent: drop any prior ExitPlanMode entry pointing at our command,
      # then append a fresh one — re-running never duplicates the hook, and an
      # older entry's 60 s timeout becomes 300 s. (Claude Code lets a hook that
      # times out pass the plan, so the hook's own 270 s budget must finish first.)
      if jq --arg cmd "$CC_CMD" '
            .hooks //= {} | .hooks.PreToolUse //= [] |
            .hooks.PreToolUse |= map(select(
              ((.matcher == "ExitPlanMode") and (any((.hooks // [])[]; .command == $cmd))) | not
            )) |
            .hooks.PreToolUse += [ { matcher: "ExitPlanMode", hooks: [ { type: "command", command: $cmd, timeout: 300 } ] } ]
          ' "$CC_SETTINGS" > "$tmp"; then
        mv "$tmp" "$CC_SETTINGS"
        echo "  updated .claude/settings.local.json (backup: .claude/settings.local.json.bak)"
      else
        rm -f "$tmp"
        echo "  ⚠ could not parse existing .claude/settings.local.json — left unchanged. Register the hook manually."
      fi
    else
      jq -n --arg cmd "$CC_CMD" '
        { hooks: { PreToolUse: [ { matcher: "ExitPlanMode", hooks: [ { type: "command", command: $cmd, timeout: 300 } ] } ] } }
      ' > "$tmp" && mv "$tmp" "$CC_SETTINGS"
      echo "  created .claude/settings.local.json"
    fi
  else
    echo "  ⚠ 'jq' not found — cannot safely merge .claude/settings.local.json. Add this manually:"
    echo '      {"hooks":{"PreToolUse":[{"matcher":"ExitPlanMode","hooks":[{"type":"command","command":"$CLAUDE_PROJECT_DIR/.claude/hooks/plan-review","timeout":300}]}]}}'
  fi
fi

# 4) config file (create-if-missing; on update, append any NEW keys the example
#    has gained without touching the user's existing values). This lets a kit
#    upgrade surface new knobs (e.g. PLAN_REVIEW_MODE) in an existing .conf.
CONF="$ROOT/.claude-gemini-workflow.conf"
EXAMPLE="$SRC_DIR/workflow.config.example.sh"
if [ ! -f "$CONF" ]; then
  if [ "$DRY_RUN" = 1 ]; then
    echo "  would create .claude-gemini-workflow.conf"
  else
    cp "$EXAMPLE" "$CONF"
    echo "  created .claude-gemini-workflow.conf"
  fi
else
  # Existing conf: find keys the example defines but this conf lacks. A
  # commented-out assignment counts as "present" so we never resurrect a key the
  # user deliberately opted out of (e.g. a commented trust flag).
  MISSING=""
  for k in $(grep -oE '^(export[[:space:]]+)?[A-Z_][A-Z0-9_]*=' "$EXAMPLE" | sed -E 's/^export[[:space:]]+//; s/=$//'); do
    grep -qE "^[[:space:]]*#?[[:space:]]*(export[[:space:]]+)?$k=" "$CONF" || MISSING="$MISSING $k"
  done
  MISSING="${MISSING# }"

  if [ -z "$MISSING" ]; then
    echo "  skip .claude-gemini-workflow.conf (up to date)"
  elif [ "$DRY_RUN" = 1 ]; then
    echo "  would add missing config keys to .claude-gemini-workflow.conf: $MISSING"
  else
    cp "$CONF" "$CONF.bak"
    {
      printf '\n# --- added by claude-gemini-workflow upgrade (edit values as needed) ---\n'
      for k in $MISSING; do
        # Print the key's whole group (comment block + assignment) from the
        # example. Paragraph mode (RS='') works because the example separates
        # one key group per blank-line-delimited block.
        awk -v RS='' -v key="$k" '$0 ~ "(^|\n)(export[[:space:]]+)?" key "=" { print; print "" }' "$EXAMPLE"
      done
    } >> "$CONF"
    echo "  updated .claude-gemini-workflow.conf (added: $MISSING; backup: .claude-gemini-workflow.conf.bak)"
  fi
fi

# 5) scratch dir (under .git, so it's never committed)
# (the per-worktree git dir: in a linked worktree .git is a file, not a directory)
[ "$DRY_RUN" != 1 ] && mkdir -p "$(git rev-parse --absolute-git-dir)/claude-gemini-workflow"

# 6) ignore local-only install artifacts (idempotent, marker-guarded)
#    Skipped when the kit is installed into its OWN repo (dogfooding): there the
#    .gitignore is a TRACKED kit file, so appending to it leaves a local
#    modification that makes the next `git pull` to upgrade the kit abort.
GITIGNORE="$ROOT/.gitignore"
GI_MARKER="# claude-gemini-workflow"
SELF_INSTALL=0
if [ -f "$ROOT/workflow.config.example.sh" ] && [ -f "$ROOT/hooks/pre-commit" ]; then
  SELF_INSTALL=1
fi
if [ "$SELF_INSTALL" = 1 ]; then
  echo "  skip .gitignore (kit's own repo — its .gitignore is tracked; editing it would break 'git pull' upgrades)"
elif [ -f "$GITIGNORE" ] && grep -qF "$GI_MARKER" "$GITIGNORE"; then
  echo "  skip .gitignore (already has claude-gemini-workflow block)"
elif [ "$DRY_RUN" = 1 ]; then
  echo "  would add .gitignore block: .claude-gemini-workflow.conf*, CLAUDE.md.bak, GEMINI.md.bak, .claude/settings.local.json*, .claude/hooks/plan-review"
else
  {
    printf '\n%s (local install artifacts)\n' "$GI_MARKER"
    printf '%s\n' ".claude-gemini-workflow.conf"
    printf '%s\n' ".claude-gemini-workflow.conf.bak"
    printf '%s\n' "CLAUDE.md.bak"
    printf '%s\n' "GEMINI.md.bak"
    printf '%s\n' ".claude/settings.local.json"
    printf '%s\n' ".claude/settings.local.json.bak"
    printf '%s\n' ".claude/hooks/plan-review"
  } >> "$GITIGNORE"
  echo "  updated .gitignore"
fi

# 7) reviewer CLI prerequisite check
#    The hook invokes this at commit time. NOTE: `claude` is deliberately NOT
#    checked — no script here invokes it; it's how you DRIVE the workflow (the
#    planner), not a runtime dependency of the gate.
REVIEWER_CMD="gemini"
REVIEWER_CHAIN=""
if [ -f "$CONF" ]; then
  REVIEWER_CMD="$( . "$CONF" >/dev/null 2>&1; printf '%s' "${REVIEWER_CMD:-gemini}" )"
  REVIEWER_CHAIN="$( . "$CONF" >/dev/null 2>&1; printf '%s' "${REVIEWER_CHAIN:-}" )"
fi

echo ""
# Codex is an explicit opt-in (REVIEWER_CHAIN="codex gemini" in the conf). When
# it is on, check what it needs; it never blocks the install, but the first
# commit will block with the same message until it is fixed.
case " $REVIEWER_CHAIN " in
  *" codex "*)
    echo "  Codex is opted in (REVIEWER_CHAIN=\"$REVIEWER_CHAIN\"):"
    if command -v python3 >/dev/null 2>&1; then echo "    ✓ python3 found"; else echo "    ⚠ python3 NOT found: the Codex reviewer needs it. Commits will be blocked until it is installed."; fi
    if command -v codex >/dev/null 2>&1 && CODEX_VERSION="$(codex --version 2>/dev/null)"; then
      echo "    ✓ codex found ($CODEX_VERSION)"
      if codex login status 2>&1 | grep -qi 'chatgpt'; then
        echo "    ✓ codex is signed in with ChatGPT"
      else
        echo "    ⚠ codex is not signed in with ChatGPT. Run: codex login   (commits block until you do)"
      fi
    else
      echo "    ⚠ codex NOT found. Install: npm install -g @openai/codex   then: codex login"
    fi
    # Gemini is still needed: it is the fallback at the Codex limit, the PR
    # reviewer and the plan reviewer.
    REVIEWER_CMD="gemini"
    ;;
esac
if command -v "$REVIEWER_CMD" >/dev/null 2>&1; then
  echo "  ✓ reviewer '$REVIEWER_CMD' found on PATH"
else
  echo "  ⚠ reviewer '$REVIEWER_CMD' NOT found on PATH — the commit gate BLOCKS commits until it's installed."
  if [ "$REVIEWER_CMD" = "gemini" ]; then
    if ! command -v npm >/dev/null 2>&1; then
      echo "    To install: first install Node.js (https://nodejs.org), then run:"
      echo "        npm install -g @google/gemini-cli"
    elif [ "$DRY_RUN" = 1 ]; then
      echo "    (dry run) would offer to install it via: npm install -g @google/gemini-cli"
    else
      do_install=0
      if [ "$ASSUME_YES" = 1 ]; then
        do_install=1
      elif [ -t 0 ]; then
        printf "    Install the Gemini CLI now (npm install -g @google/gemini-cli)? [y/N] "
        read -r reply || reply=""
        case "$reply" in [Yy]*) do_install=1 ;; esac
      fi
      if [ "$do_install" = 1 ]; then
        echo "    Installing @google/gemini-cli globally via npm..."
        if npm install -g @google/gemini-cli; then
          echo "    ✓ Gemini CLI installed."
        else
          echo "    ✗ npm install failed — install it manually: npm install -g @google/gemini-cli" >&2
        fi
      else
        echo "    Skipped. Install later with: npm install -g @google/gemini-cli   (or run without installing: npx @google/gemini-cli)"
      fi
    fi
  else
    echo "    Install '$REVIEWER_CMD' and ensure it's authenticated (see its own docs)."
  fi
fi

echo ""
echo "Done."
echo "Next steps:"
echo "  - Review the block added to CLAUDE.md / GEMINI.md (originals saved as *.bak)."
echo "  - Edit .claude-gemini-workflow.conf to set the reviewer CLI / model / mode."
echo "  - Authenticate the reviewer CLI on this machine (e.g. run 'gemini' once and sign in)."
echo "  - Gemini must TRUST this folder or reviews silently no-op. The seeded config exports"
echo "    GEMINI_CLI_TRUST_WORKSPACE=true to handle this; or run 'gemini' here once to trust it."
echo "  - The commit review runs on 'git commit'. --no-verify only when you decide so for"
echo "    a specific commit."
echo "  - Codex is OFF unless you opt in: uncomment REVIEWER_CHAIN=\"codex gemini\" in"
echo "    .claude-gemini-workflow.conf, then: npm install -g @openai/codex && codex login"
echo "  - Before merging a branch, run the PR review (reviews only PRs that touch"
echo "    REVIEW_SENSITIVE_PATHS; an empty list means every PR):"
echo "    bash \"\$(git rev-parse --git-common-dir)/hooks/cgw/review-pr\""
if [ "$ARBITER_CREATED" = 1 ]; then
  echo "  - IMPORTANT: edit .claude/agents/gate-arbiter.md and fill in the UNDISMISSABLE CONCERNS"
  echo "    section with THIS repo's critical domains (data integrity, auth, money, migrations,"
  echo "    public contracts, ...). Until you do, the arbiter has no domains it must never dismiss."
fi
echo "  - The PLAN review runs when Claude submits a plan (ExitPlanMode hook). Set"
echo "    PLAN_REVIEW_MODE=warn in .claude-gemini-workflow.conf for review-only, or remove"
echo "    the ExitPlanMode entry from .claude/settings.local.json to disable it."
echo "  - Undo file edits by restoring the .bak files."
