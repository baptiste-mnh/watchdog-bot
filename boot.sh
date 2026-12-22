#!/usr/bin/env bash
# Telegram message when the server has started: boot time, and how long it was
# down (from the previous boot's last journal entry, when the journal keeps it).
# Run by cron at boot (@reboot, see install.sh). The full report follows 5 min later.
# Usage: boot.sh [--dry-run]
set -uo pipefail
export LC_ALL=C   # English dates, like the other messages

. "$(cd "$(dirname "$0")" && pwd)/lib.sh"

boot=$(uptime -s)
msg="🟢 <b>$(esc "$(server_label)") · Started</b>
• Booted at $(date -d "$boot" '+%a %d %b %H:%M')"

# Previous boot: last journal entry = when the server went down
prev=$(journalctl --list-boots -q 2>/dev/null | awk 'NF && $1 == "-1"' | tail -1)
if [ -n "$prev" ]; then
  end=$(echo "$prev" | awk '{print $(NF-3), $(NF-2), $(NF-1)}')
  down=$(( $(date -d "$boot" +%s) - $(date -d "$end" +%s) ))
  if [ "$down" -ge 0 ]; then
    if [ "$down" -lt 3600 ]; then d="$((down / 60)) min"; else d="$((down / 3600)) h $((down % 3600 / 60)) min"; fi
    msg="$msg
• Down since $(date -d "$end" '+%a %d %b %H:%M') ($d)"
  fi
fi
msg="$msg
<i>Full report in 5 minutes</i>"

if [ "${1:-}" = "--dry-run" ]; then echo "$msg"; exit 0; fi

# The network may not be up yet: retry for up to 5 minutes
for _ in $(seq 1 30); do
  echo "$msg" | send_telegram && exit 0
  sleep 10
done
exit 1
