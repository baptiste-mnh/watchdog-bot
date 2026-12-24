#!/usr/bin/env bash
# Containers that are unhealthy, restarting, crashed, or that restarted a lot.
# Docker Swarm (e.g. Dokploy) keeps old exited tasks after each deploy: a task
# is reported only when its service has no running task, under the service name.
set -uo pipefail

. "$(cd "$(dirname "$0")/.." && pwd)/lib.sh"
has_docker || exit 0

# Swarm services with at least one running task
running_services=$(docker ps --filter label=com.docker.swarm.service.name \
  --format '{{.Label "com.docker.swarm.service.name"}}' | sort -u)

problems="" old=0 reported=""
while IFS=$'\t' read -r name state status service; do
  if [ -n "$service" ]; then
    # old task of a service that runs fine, or a service already reported
    [ "$state" != running ] && echo "$running_services" | grep -qxF "$service" && continue
    case " $reported " in *" $service "*) continue ;; esac
    label="$service"
  else
    label="$name"
  fi
  case "$state:$status" in
    running:*unhealthy*) problems="$problems
⚠️ <b>$(esc "$label")</b> unhealthy" ;;
    restarting:*) problems="$problems
⚠️ <b>$(esc "$label")</b> restarting" ;;
    exited:*"Exited (0)"*) continue ;;
    exited:*)
      finished=$(date -d "$(docker inspect -f '{{.State.FinishedAt}}' "$name")" +%s)
      if [ $(( $(date +%s) - finished )) -lt $((7 * 86400)) ]; then
        problems="$problems
⚠️ <b>$(esc "$label")</b> $(esc "$status")"
        reported="$reported $service"
      else
        old=$((old + 1))
      fi
      continue ;;
  esac
  restarts=$(docker inspect -f '{{.RestartCount}}' "$name")
  [ "$restarts" -gt 3 ] && problems="$problems
⚠️ <b>$(esc "$label")</b> restarted $restarts times"
done < <(docker ps -a --format '{{.Names}}	{{.State}}	{{.Status}}	{{.Label "com.docker.swarm.service.name"}}')

running=$(docker ps -q | wc -l)
if [ -z "$problems" ]; then
  echo "<b>📦 Containers</b> ✅ $running running"
else
  echo "<b>📦 Containers</b> · $running running$problems"
  attention "📦 $(echo "$problems" | grep -c .) container issue(s)"
fi
[ "$old" -gt 0 ] && echo "<i>$old stopped for over a week</i>"
exit 0
