#!/usr/bin/env python3
"""claude-gemini-workflow: is the Codex (ChatGPT plan) usage limit reached?

Usage: codex-limits.py LIMIT_PERCENT

Asks `codex app-server` for account/rateLimits/read over stdio JSON-RPC and
prints one line:
  limit\t<why>      the limit is reached (or at/above LIMIT_PERCENT)
  ok\t<5h%>/<week%> usage is below the limit
  unknown\t<why>    the limits could not be read; the caller tries Codex anyway

Read only. Gives up after 10 seconds.
"""
import json
import subprocess
import sys
import threading

TIMEOUT_SECONDS = 10


def main(argv):
    try:
        limit_percent = float(argv[1]) if len(argv) > 1 else 100.0
    except ValueError:
        limit_percent = 100.0
    try:
        proc = subprocess.Popen(
            ["codex", "app-server"],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL, text=True,
        )
    except OSError as exc:
        print("unknown\tcould not start codex app-server (%s)" % exc)
        return 0

    timer = threading.Timer(TIMEOUT_SECONDS, proc.kill)
    timer.start()
    try:
        def send(obj):
            proc.stdin.write(json.dumps(obj) + "\n")
            proc.stdin.flush()

        def wait_for(rid):
            for line in proc.stdout:
                try:
                    msg = json.loads(line)
                except ValueError:
                    continue
                if isinstance(msg, dict) and msg.get("id") == rid:
                    return msg
            return None

        send({"id": 1, "method": "initialize",
              "params": {"clientInfo": {"name": "claude-gemini-workflow", "version": "1"}}})
        if wait_for(1) is None:
            print("unknown\tcodex app-server did not initialise")
            return 0
        send({"method": "initialized"})
        send({"id": 2, "method": "account/rateLimits/read",
              "params": {"excludeResetCreditDetails": True}})
        res = wait_for(2)
    except (OSError, ValueError) as exc:
        print("unknown\t%s" % exc)
        return 0
    finally:
        timer.cancel()
        try:
            proc.kill()
        except OSError:
            pass

    if not res or "result" not in res:
        print("unknown\tno rate-limit answer from codex app-server")
        return 0
    result = res["result"] or {}
    limits = result.get("rateLimits") or {}
    reached = limits.get("rateLimitReachedType")
    if reached:
        print("limit\trate limit reached (%s)" % reached)
        return 0
    if result.get("ordinaryUsageAllowed") is False:
        print("limit\tordinary usage not allowed on this plan right now")
        return 0
    used = []
    for key, label in (("primary", "5h"), ("secondary", "weekly")):
        window = limits.get(key) or {}
        pct = window.get("usedPercent")
        if isinstance(pct, (int, float)):
            used.append("%s %g%%" % (label, pct))
            if pct >= limit_percent:
                print("limit\t%s window at %g%% (limit %g%%)" % (label, pct, limit_percent))
                return 0
    print("ok\t%s" % ", ".join(used))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
