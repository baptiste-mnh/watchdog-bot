#!/usr/bin/env bash
# Critical findings tracked by the daily alert (state/findings.json): the open
# ones with the date first seen, and how many were resolved in the last 7 days.
set -uo pipefail

. "$(cd "$(dirname "$0")/.." && pwd)/lib.sh"
STATE="$WATCHDOG_DIR/state/findings.json"
[ -s "$STATE" ] || exit 0

PYTHONPATH="$WATCHDOG_DIR" python3 -B - "$STATE" <<'PY'
import json, sys, datetime
from findings import count, group
# Other severities are tracked too (to catch rating changes): only critical ones here
state = {k: f for k, f in json.load(open(sys.argv[1])).items()
         if f.get("severity", "CRITICAL") == "CRITICAL"}
week_ago = (datetime.date.today() - datetime.timedelta(days=7)).isoformat()
open_ = sorted((f for f in state.values() if f["status"] == "open"), key=lambda f: f["first_seen"])
resolved = [f for f in state.values() if f["status"] == "resolved" and f["resolved_at"] >= week_ago]
if not open_ and not resolved:
    sys.exit()
if open_:
    nofix = count(f["line"] for f in open_ if "no fix" in f["line"])
    print("<b>🚨 Open critical findings</b> · %d (from the daily alert)%s" % (count(f["line"] for f in open_),
          " · %d without fix" % nofix if nofix else ""))
    # Oldest first
    rows = sorted(group("%s · since %s" % (f["line"], f["first_seen"]) for f in open_), key=lambda l: l[-10:])
    lines = "\n".join(rows)
    print(lines if len(rows) <= 5 else "<blockquote expandable>%s</blockquote>" % lines)
else:
    print("<b>🚨 Open critical findings</b> ✅ none")
if resolved:
    print("✅ %d resolved this week" % count(f["line"] for f in resolved))
PY
