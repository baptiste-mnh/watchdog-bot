#!/usr/bin/env bash
# Free space per disk (one line per device), and Docker space to reclaim.
set -uo pipefail

. "$(cd "$(dirname "$0")/.." && pwd)/lib.sh"
DIR="$WATCHDOG_DIR"
WARN=85

echo "<b>💾 Disk</b>"
# One line per device, under its shortest mount point (/ rather than /home).
df -h --output=source,target,size,avail,pcent -x tmpfs -x devtmpfs -x overlay -x squashfs -x efivarfs \
  | tail -n +2 | awk '{print length($2), $0}' | sort -n | cut -d' ' -f2- \
  | awk '!seen[$1]++' | while read -r _ mount size avail pcent; do
    case "$mount" in /sys/*|/run/*) continue ;; esac
    flag=""
    if [ "${pcent%\%}" -ge "$WARN" ]; then
      flag=" ⚠️"; attention "💾 <code>$(esc "$mount")</code> is $pcent full"
    fi
    echo "• <code>$(esc "$mount")</code>  $pcent used · $avail free of $size$flag"
  done

has_docker || exit 0
docker system df --format '{{.Type}}\t{{.Reclaimable}}' | while IFS=$'\t' read -r type reclaim; do
  size=${reclaim%% *}
  case "$size" in 0B) continue ;; esac
  case "$type" in
    Images) echo "• Docker: $size in unused images" ;;
    "Local Volumes") echo "• Docker: $size in unused volumes" ;;
  esac
done
