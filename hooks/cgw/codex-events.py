#!/usr/bin/env python3
"""claude-gemini-workflow: classify one `codex exec --json` run.

Usage: codex-events.py EVENTS_JSONL STDERR_FILE EXIT_CODE

Prints one line, "<result>\t<cause>", where result is one of:
  ok        the turn completed; read the verdict from the last-message file
  tripwire  Codex used a tool (it must have none): the review is void, block
  limit     the ChatGPT usage limit was reached, or Codex switched models
            because of it: the next reviewer in REVIEWER_CHAIN takes over
  error     anything else: block

The events file is parsed as JSON, one event per line. Nothing here greps the
raw text for tool names: the prompt is not in the events file, but the model's
own reply may well mention `command_execution` when the diff is about Codex.
"""
import json
import re
import sys

TOOL_ITEMS = {"command_execution", "mcp_tool_call", "file_change", "web_search"}
ITEM_EVENTS = {"item.started", "item.updated", "item.completed"}

# A usage limit, in any of the shapes seen in the Codex 0.180 binary or plain
# HTTP text. Matching one sends the review to the fallback reviewer, which
# still reviews: a false "limit" never lets a commit through unreviewed.
LIMIT_RE = re.compile(
    r"usageLimitExceeded|rateLimitExceeded|usage_limit_reached|\b429\b|quota"
    r"|usage limit|rate limit|limit reached",
    re.I,
)
# Codex can reroute a turn to another model when the limit is near. A model
# nobody configured must never approve a commit, so a reroute counts as a limit.
REROUTE_RE = re.compile(r"model rerouted|automatically switched to", re.I)


def main(argv):
    if len(argv) != 4:
        print("error\tcodex-events.py: bad arguments")
        return 0
    events_path, err_path, rc_text = argv[1], argv[2], argv[3]
    try:
        rc = int(rc_text)
    except ValueError:
        rc = 1
    try:
        with open(err_path, encoding="utf-8", errors="replace") as f:
            err_text = f.read()
    except OSError:
        err_text = ""

    failures = []
    reroute = None
    completed = False
    try:
        with open(events_path, encoding="utf-8", errors="replace") as f:
            lines = f.readlines()
    except OSError:
        lines = []

    for line in lines:
        line = line.strip()
        if not line:
            continue
        try:
            ev = json.loads(line)
        except ValueError:
            continue
        if not isinstance(ev, dict):
            continue
        etype = str(ev.get("type", ""))
        item = ev.get("item") if isinstance(ev.get("item"), dict) else None
        if etype in ITEM_EVENTS and item is not None:
            itype = str(item.get("type", ""))
            if itype in TOOL_ITEMS:
                print("tripwire\tCodex used a tool (%s); the review is void" % itype)
                return 0
            # item.type == "error" is the "code-mode host is disabled" warning
            # every locked-down run carries. It is not a failure.
            continue
        if "reroute" in etype or "from_model" in ev:
            reroute = "Codex rerouted the turn to another model (%s)" % (
                ev.get("to_model") or ev.get("model") or "unknown")
            continue
        if etype == "turn.failed" or etype == "error":
            failures.append(json.dumps(ev.get("error", ev), ensure_ascii=False))
            continue
        if etype == "turn.completed":
            completed = True

    if reroute or REROUTE_RE.search(err_text):
        print("limit\t%s" % (reroute or "Codex switched models because of usage limits"))
        return 0
    if failures or rc != 0:
        text = "\n".join(failures) + "\n" + err_text
        if LIMIT_RE.search(text):
            print("limit\tCodex usage limit reached")
            return 0
        if failures:
            first = failures[0]
        else:
            tail = err_text.strip().splitlines()
            first = tail[-1] if tail else "codex exited %d" % rc
        print("error\t%s" % first.replace("\t", " ").replace("\n", " ")[:300])
        return 0
    if not completed:
        print("error\tCodex finished without completing a turn")
        return 0
    print("ok\t")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
