#!/usr/bin/env bash
# Watch Dog: weekly server report, sent to Telegram as HTML.
# Runs every check in checks/ (in name order) and joins their output, with
# the lines checks mark for attention (see lib.sh: attention) gathered on top.
# Usage: report.sh [--dry-run]   (--dry-run prints instead of sending)
set -uo pipefail

# shellcheck source=lib.sh
. "$(cd "$(dirname "$0")" && pwd)/lib.sh"
export PATH="$WATCHDOG_DIR/bin:$PATH"

body="" attn=""
for check in "$WATCHDOG_DIR"/checks/*.sh; do
  out=$(bash "$check" 2>&1) || out="<b>⚠️ $(basename "$check") failed</b>
<pre>$(esc "$out")</pre>
#ATTN ⚠️ $(basename "$check" .sh) failed"
  # "#ATTN ..." lines go to the summary at the top, the rest is the section
  attn="$attn$(echo "$out" | sed -n 's/^#ATTN /• /p')
"
  section=$(echo "$out" | grep -v '^#ATTN ')
  [ -n "$section" ] && body="$body

$section"
done

attn=$(echo "$attn" | grep .)
if [ -n "$attn" ]; then
  summary="<b>⚠️ Needs attention</b>
$attn"
else
  summary="<b>✅ All good</b>"
fi

report="<b>🐕 $(esc "$(server_label)") · $(LC_ALL=C date '+%a %d %b %Y')</b>

$summary$body"

if [ "${1:-}" = "--dry-run" ]; then
  echo "$report"
  exit 0
fi

echo "$report" | send_telegram
