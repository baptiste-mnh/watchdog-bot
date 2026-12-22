#!/usr/bin/env bash
# OS security, the same way on every distro:
#   - critical / high CVEs in the installed OS packages (lib.sh: os_vulns,
#     Trivy, or dnf advisories on Fedora)
#   - security updates the package manager can install now (dnf or apt)
#   - whether a reboot is needed
set -uo pipefail

. "$(cd "$(dirname "$0")/.." && pwd)/lib.sh"

os=$(. /etc/os-release 2>/dev/null && echo "${NAME%% *} ${VERSION_ID:-}")
echo "<b>🛡️ OS security</b>${os:+ · $(esc "$os")}"

# 1. CVEs in OS packages
if vulns=$(os_vulns CRITICAL,HIGH); then
  echo "$vulns" | python3 -c '
import html, sys
rows = [l.split("\t") for l in sys.stdin.read().splitlines() if l]
crit = [r for r in rows if r[0] == "CRITICAL"]
high = [r for r in rows if r[0] == "HIGH"]
fix = sum(bool(r[3]) for r in rows)
if not rows:
    print("✅ no critical or high CVE in OS packages"); sys.exit()
crit_nofix = sum(not r[3] for r in crit)
print("🔴 %d critical · 🟠 %d high <i>(%d fixable)</i>" % (len(crit), len(high), fix))
if crit:
    print("<i>%s</i>" % ("all %d critical have no fix yet" % len(crit) if crit_nofix == len(crit)
                         else "%d of %d critical have no fix yet" % (crit_nofix, len(crit)) if crit_nofix
                         else "all critical have a fix: install the updates"))
by_pkg = {}
for sev, cve, pkg, fixed in crit:
    by_pkg.setdefault(pkg, []).append(cve + ("" if fixed else " (no fix)"))
if by_pkg:
    print("<blockquote expandable>Critical:\n" + "\n".join(
        "%s: %s" % (html.escape(p), ", ".join(c)) for p, c in sorted(by_pkg.items())) + "</blockquote>")
if crit:
    # Needs attention only when something can be done: all without fix stays in the details
    if crit_nofix < len(crit):
        print("#ATTN 🔴 %d fixable critical CVE(s) in OS packages" % (len(crit) - crit_nofix))
'
else
  echo "<i>Could not scan OS packages</i>"
fi

# 2. Security updates available now, and 3. reboot needed
if command -v dnf >/dev/null; then
  n=$(timeout 300 dnf -q --assumeno advisory list --security --json </dev/null 2>/dev/null \
      | python3 -c 'import json,sys
try: print(len({a["name"] for a in json.load(sys.stdin)}))
except ValueError: print(0)')
  if [ "$n" -gt 0 ]; then
    echo "📦 $n security update(s) available · <i>sudo dnf upgrade --security</i>"
    attention "📦 $n OS security update(s) to install"
  fi
  if ! timeout 120 dnf -q --assumeno needs-restarting -r </dev/null >/dev/null 2>&1; then
    echo "🔁 <b>Reboot required</b> to apply installed updates"
    attention "🔁 Reboot required"
  fi
elif command -v apt-get >/dev/null; then
  n=$(apt-get -s upgrade 2>/dev/null | awk '/^Inst / && /[Ss]ecurity/ {print $2}' | sort -u | grep -c .)
  if [ "$n" -gt 0 ]; then
    echo "📦 $n security update(s) available · <i>sudo apt update &amp;&amp; sudo apt upgrade</i>"
    attention "📦 $n OS security update(s) to install"
  fi
  # apt only knows what the last `apt update` fetched
  lists=0
  for f in /var/lib/apt/lists/*Release; do
    [ -f "$f" ] && [ "$(stat -c %Y "$f")" -gt "$lists" ] && lists=$(stat -c %Y "$f")
  done
  age=$(( ($(date +%s) - lists) / 86400 ))
  [ "$age" -gt 2 ] && echo "<i>⚠️ apt package lists are $age days old: run apt update</i>"
  if [ -f /var/run/reboot-required ]; then
    echo "🔁 <b>Reboot required</b> to apply installed updates"
    attention "🔁 Reboot required"
  fi
fi
exit 0
