#!/usr/bin/env bash
# Install Watch Dog's cron jobs for the current user:
#   report.sh  weekly report        (default: Sunday 12:00)
#   alert.sh   new critical CVEs    (default: every day 07:07)
#   health.sh  containers, sites, disks (default: every minute)
#   boot.sh    "server started" message at each boot
#   report.sh  again 5 minutes after each boot (containers are up by then)
# Usage: ./install.sh [REPORT_SCHEDULE] [ALERT_SCHEDULE] [HEALTH_SCHEDULE]
# Logs: logs/<report|alert|health>-YYYY-MM-DD.log, kept 30 days (see run.sh).
# Safe to run again: it replaces its own lines, never adds a second copy.
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
REPORT="${1:-0 12 * * 0} $DIR/run.sh report # watchdog-bot"
ALERT="${2:-7 7 * * *} $DIR/run.sh alert # watchdog-bot"
HEALTH="${3:-* * * * *} $DIR/run.sh health # watchdog-bot"
STARTED="@reboot $DIR/run.sh boot # watchdog-bot"
BOOT="@reboot sleep 300 && $DIR/run.sh report # watchdog-bot"

[ -f "$DIR/.env" ] || { echo "Create $DIR/.env first (see .env.example)"; exit 1; }
mkdir -p "$DIR/logs"

{ crontab -l 2>/dev/null | grep -v '# watchdog-bot$' || true; echo "$REPORT"; echo "$ALERT"; echo "$HEALTH"; echo "$STARTED"; echo "$BOOT"; } | crontab -
echo "Cron installed:"
echo "  $REPORT"
echo "  $ALERT"
echo "  $HEALTH"
echo "  $STARTED"
echo "  $BOOT"
echo "Test with: $DIR/report.sh --dry-run  $DIR/alert.sh --dry-run  $DIR/health.sh --dry-run"
