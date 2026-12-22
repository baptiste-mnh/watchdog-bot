#!/usr/bin/env bash
# Watch Dog daily alert: new CRITICAL CVEs in running images and in the
# host's OS packages (Trivy, same on every distro).
# The other severities are scanned too and kept in the state without being
# reported, so a CVE rated up to CRITICAL is reported as "now critical", and
# one rated down (to HIGH, MEDIUM...) as "downgraded", not as resolved.
# Each finding is tracked in state/findings.json (open / resolved, with
# first_seen, last_seen and resolved_at). A message is sent only when a finding
# is new, comes back, becomes fixable (a fix was published), or is resolved
# (no longer found at the 07:07 run).
# Dots: 🔴 critical, 🟠 high, 🟡 below high, 🟢 resolved.
# A CVE found in several packages of a container is one line (findings.py).
# Resolved findings are forgotten after 7 days. The weekly report lists the
# open ones (checks/16-critical-open.sh).
# Usage: alert.sh [--dry-run]   (prints the message it would send, sends
#                                nothing, leaves the state untouched)
set -uo pipefail

. "$(cd "$(dirname "$0")" && pwd)/lib.sh"
STATE="$WATCHDOG_DIR/state/findings.json"
mkdir -p "$(dirname "$STATE")"

SEVERITIES=CRITICAL,HIGH,MEDIUM,LOW,UNKNOWN

# findings: "<key><TAB><severity><TAB><html line>", one per finding
findings=""

# Scans that fail are listed: their findings are kept as they were (not
# "resolved"), and if nothing could be scanned at all the state is left alone
# and a warning is sent instead of "nothing new".
failed="" scanned=0
trivy_prepare
while IFS=$'\t' read -r ref names; do
  json=$(trivy_scan "$ref" "$SEVERITIES") || { failed="$failed
image|$ref|"; continue; }
  scanned=$((scanned + 1))
  findings="$findings
$(echo "$json" | NAMES="$names" REF="$ref" python3 -c '
import html, json, os, sys
seen = set()
vulns = [v for r in json.load(sys.stdin).get("Results") or [] for v in r.get("Vulnerabilities") or []]
# Highest severity first: the one kept when a CVE is listed twice for a package
rank = {"CRITICAL": 0, "HIGH": 1}
for v in sorted(vulns, key=lambda v: rank.get(v.get("Severity", "CRITICAL"), 2)):
    key = "image|%s|%s|%s" % (os.environ["REF"], v["VulnerabilityID"], v.get("PkgName"))
    if key in seen: continue
    seen.add(key)
    fix = v.get("FixedVersion")
    sev = v.get("Severity", "CRITICAL")
    print("%s\t%s\t%s <b>%s</b> · %s in <code>%s</code> %s" % (
        key, sev, {"CRITICAL": "🔴", "HIGH": "🟠"}.get(sev, "🟡"), html.escape(os.environ["NAMES"]), v["VulnerabilityID"],
        html.escape(v.get("PkgName", "?")),
        "(fixed in %s)" % html.escape(fix) if fix else "<i>(no fix yet)</i>"))
')"
done < <(running_images)

# CVEs in the host's OS packages (lib.sh: os_vulns, any distro)
if vulns=$(os_vulns "$SEVERITIES"); then
  scanned=$((scanned + 1))
  findings="$findings
$(echo "$vulns" | grep . | while IFS=$'\t' read -r sev cve pkg fixed; do
    if [ -n "$fixed" ]; then note="(fixed in $(esc "$fixed"))"; else note="<i>(no fix yet)</i>"; fi
    case "$sev" in CRITICAL) dot=🔴 ;; HIGH) dot=🟠 ;; *) dot=🟡 ;; esac
    printf 'os|%s|%s\t%s\t%s <b>OS</b> · %s in <code>%s</code> %s\n' "$cve" "$pkg" "$sev" "$dot" "$cve" "$(esc "$pkg")" "$note"
  done)"
else
  failed="$failed
os|"
fi

findings=$(echo "$findings" | grep . | sort -u)

if [ "$scanned" -eq 0 ]; then
  msg="⚠️ <b>$(esc "$(server_label)") · CVE alert failed</b>
Trivy could not scan anything$(r=$(trivy_error); [ -n "$r" ] && printf ': <code>%s</code>' "$(esc "$r")")
<i>Details: state/trivy-error.log</i>"
  if [ "${1:-}" = "--dry-run" ]; then echo "$msg"; else echo "$(date '+%F %T') all scans failed"; echo "$msg" | send_telegram; fi
  exit 1
fi

# Update the state and build the message (empty: nothing to report).
message=$(echo "$findings" | STATE="$STATE" TODAY="$(date +%F)" FAILED="$failed" \
  DRY_RUN="$([ "${1:-}" = "--dry-run" ] && echo 1)" PYTHONPATH="$WATCHDOG_DIR" python3 -B -c '
import json, os, sys, datetime
from findings import count, group
path, today = os.environ["STATE"], os.environ["TODAY"]
try:
    state = json.load(open(path))
except (OSError, ValueError):
    state = {}

current = {}
for row in sys.stdin.read().splitlines():
    if row.count("\t") >= 2:
        key, sev, line = row.split("\t", 2)
        current[key] = (sev, line)

# Only CRITICAL findings are reported; the others are tracked silently.
# Entries written before severities were tracked are all critical.
crit = lambda f: f.get("severity", "CRITICAL") == "CRITICAL"
new, back, resolved, fixable, upgraded, downgraded = [], [], [], [], [], []
for key, (sev, line) in current.items():
    f = state.get(key)
    if f is None:
        state[key] = {"line": line, "severity": sev, "status": "open",
                      "first_seen": today, "last_seen": today, "resolved_at": None}
        if sev == "CRITICAL":
            new.append(line)
    else:
        was = crit(f) and f["status"] == "open"
        if sev == "CRITICAL" and not crit(f):
            upgraded.append(line)   # rated up since the last run
        elif sev != "CRITICAL" and was:
            downgraded.append(line) # rated down: still there, no longer critical
        elif sev == "CRITICAL" and f["status"] == "resolved":
            back.append(line)
        elif sev == "CRITICAL" and "(no fix yet)" in f["line"] and "(no fix yet)" not in line:
            fixable.append(line)    # a fix was published since the last run
        f.update(line=line, severity=sev, status="open", last_seen=today, resolved_at=None)
failed = [p for p in os.environ.get("FAILED", "").splitlines() if p]
for key, f in state.items():
    if any(key.startswith(p) for p in failed):
        continue                    # not scanned this time: unknown, keep as is
    if key not in current and f["status"] == "open":
        f.update(status="resolved", resolved_at=today)
        if crit(f):
            resolved.append("🟢" + f["line"][1:])   # in place of its severity dot

# Forget findings resolved more than 7 days ago (the weekly report has listed them).
limit = (datetime.date.fromisoformat(today) - datetime.timedelta(days=7)).isoformat()
state = {k: f for k, f in state.items()
         if not (f["status"] == "resolved" and f["resolved_at"] < limit)}

if not os.environ.get("DRY_RUN"):
    tmp = path + ".tmp"
    json.dump(state, open(tmp, "w"), indent=2, ensure_ascii=False, sort_keys=True)
    os.replace(tmp, path)

parts = []
for title, lines in (("⬆️ Now critical", upgraded), ("🛠️ Now fixable", fixable), ("🆕 New", new),
                     ("↩️ Reappeared", back), ("⬇️ Downgraded", downgraded), ("✅ Resolved", resolved)):
    if lines:
        parts.append("<b>%s (%d)</b>\n%s" % (title, count(lines), "\n".join(group(lines))))
opened = count(f["line"] for f in state.values() if f["status"] == "open" and crit(f))
if parts:
    print("\n\n".join(parts) + "\n\n<i>%d critical CVE(s) open</i>" % opened)
')

nfailed=$(echo "$failed" | grep -c .)
if [ -z "$message" ]; then
  echo "$(date '+%F %T') nothing new · $scanned scanned, $nfailed failed$([ "$nfailed" -gt 0 ] && echo " ($(trivy_error))")"
  exit 0
fi

[ "$nfailed" -gt 0 ] && message="$message
<i>$nfailed scan(s) failed: their findings are kept as they were</i>"
message="<b>🚨 $(esc "$(server_label)") · critical CVEs</b>

$message"

if [ "${1:-}" = "--dry-run" ]; then
  echo "$message"
else
  echo "$message" | send_telegram
fi
