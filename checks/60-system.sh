#!/usr/bin/env bash
# Uptime, load, memory, kernel, and failed systemd units.
set -uo pipefail

. "$(cd "$(dirname "$0")/.." && pwd)/lib.sh"
DIR="$WATCHDOG_DIR"

secs=$(cut -d. -f1 /proc/uptime)
uptime="$((secs / 86400))d $((secs % 86400 / 3600))h"
load=$(cut -d' ' -f1 /proc/loadavg)
ram=$(free -h | awk '/^Mem:/ {print $7 " free of " $2}')

echo "<b>🖥️ System</b>"
echo "• Up $uptime · load $load · RAM $ram"
os=$(. /etc/os-release 2>/dev/null && echo "${PRETTY_NAME:-}")
echo "• ${os:+$(esc "$os") · }kernel <code>$(esc "$(uname -r)")</code>"

failed=$(systemctl --failed --no-legend --plain | awk '{print $1}')
if [ -n "$failed" ]; then
  echo "⚠️ Failed units: <code>$(esc "$(echo $failed)")</code>"
fi
exit 0
