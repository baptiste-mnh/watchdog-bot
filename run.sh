#!/usr/bin/env bash
# Cron entry point: run report.sh, alert.sh, health.sh or boot.sh with its output in a dated log
# (logs/<name>-YYYY-MM-DD.log), and delete logs older than LOG_RETENTION_DAYS.
# Usage: run.sh report|alert|health|boot
set -uo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
NAME="${1:?usage: run.sh report|alert|health|boot}"
. "$DIR/lib.sh"   # loads .env (LOG_RETENTION_DAYS)
RETENTION="${LOG_RETENTION_DAYS:-30}"

mkdir -p "$DIR/logs"
find "$DIR/logs" -name '*.log' -type f -mtime +"$RETENTION" -delete

exec "$DIR/$NAME.sh" >>"$DIR/logs/$NAME-$(date +%F).log" 2>&1
