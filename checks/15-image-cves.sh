#!/usr/bin/env bash
# Critical and high CVEs in the images of running containers (Trivy,
# https://trivy.dev), as a table sorted by severity. The CVE DB is refreshed
# on each run.
set -uo pipefail

. "$(cd "$(dirname "$0")/.." && pwd)/lib.sh"
MAX_ROWS=8

rows="" clean=0 failed="" tcrit=0 thigh=0 tcnf=0
trivy_prepare   # also used by 30-security.sh
has_docker || exit 0
while IFS=$'\t' read -r ref names; do
  if ! json=$(trivy_scan "$ref" CRITICAL,HIGH); then
    failed="$failed, $names"; continue
  fi

  read -r crit high fix cnf < <(echo "$json" | python3 -c '
import json, sys
seen, c, h, fix, cnf = set(), 0, 0, 0, 0
for r in json.load(sys.stdin).get("Results") or []:
    for v in r.get("Vulnerabilities") or []:
        key = (v["VulnerabilityID"], v.get("PkgName"))
        if key in seen: continue
        seen.add(key)
        c += v["Severity"] == "CRITICAL"; h += v["Severity"] == "HIGH"
        fix += bool(v.get("FixedVersion"))
        cnf += v["Severity"] == "CRITICAL" and not v.get("FixedVersion")
print(c, h, fix, cnf)')
  if [ "$((crit + high))" -eq 0 ]; then
    clean=$((clean + 1)); continue
  fi
  tcrit=$((tcrit + crit)); thigh=$((thigh + high)); tcnf=$((tcnf + cnf))
  rows="$rows
$crit	$high	$fix	$names"
done < <(running_images)

if [ -z "$rows" ]; then
  echo "<b>🔍 Image CVEs</b> ✅ no critical or high CVE"
else
  echo "<b>🔍 Image CVEs</b> · 🔴 $tcrit critical · 🟠 $thigh high"
  [ "$tcnf" -gt 0 ] && echo "<i>$tcnf of $tcrit critical have no fix yet</i>"
  sorted=$(echo "$rows" | grep . | sort -t$'\t' -k1,1nr -k2,2nr)
  # Monospace table; names cut to fit a phone screen
  echo "<pre>$(echo "$sorted" | head -n "$MAX_ROWS" | python3 -c '
import html, sys
print("CRIT HIGH  FIX  CONTAINER")
for line in sys.stdin.read().splitlines():
    c, h, f, name = line.split("\t", 3)
    name = name if len(name) <= 24 else name[:23] + "…"
    print("%4s %4s %4s  %s" % (c, h, f, html.escape(name)))
')</pre>"
  more=$(echo "$sorted" | tail -n +"$((MAX_ROWS + 1))")
  if [ -n "$more" ]; then
    echo "<blockquote expandable>+ $(echo "$more" | grep -c .) more: $(esc "$(echo "$more" | awk -F'\t' '{printf "%s%s (%s/%s)", sep, $4, $1, $2; sep=", "}')")</blockquote>"
  fi
  echo "<i>FIX: CVEs with a fixed package version · $clean image(s) clean</i>"
  # Needs attention only when something can be done: all without fix stays in the details
  if [ "$tcrit" -gt "$tcnf" ]; then
    attention "🔴 $((tcrit - tcnf)) fixable critical CVE(s) in images"
  fi
fi
[ -n "$failed" ] && echo "<blockquote expandable>Not scanned: $(esc "${failed#, }")</blockquote>"
exit 0
