#!/usr/bin/env bash
# Watch Dog health check, every minute: containers stopped, unhealthy or
# crash-looping (Docker Swarm services included), sites that don't answer or answer 5xx, disks almost full.
# A problem is sent once it has lasted 5 minutes without a break (a deploy or a
# restart is not reported), a site with an unexpected status at once, and "Resolved" once everything has been fine for 5
# minutes without a break, with how long it lasted. Nothing is sent while
# nothing changes, and the changes of a run go in one message.
# State: state/health.json.
# Usage: health.sh [--dry-run]   (prints the current problems and the message
#                                 it would send, leaves the state untouched)
set -uo pipefail

. "$(cd "$(dirname "$0")" && pwd)/lib.sh"
STATE="$WATCHDOG_DIR/state/health.json"
DISK_WARN="${HEALTH_DISK_WARN:-90}"
# Minutes a problem (or its fix) must last before a message. The cron runs
# every minute, so the delay is accurate to the minute.
HEALTH_DELAY_MIN="${HEALTH_DELAY_MIN:-5}"
# Sites (SITES) that don't answer as expected: sent at once by default.
HEALTH_SITE_DELAY_MIN="${HEALTH_SITE_DELAY_MIN:-0}"

# One run at a time: a slow site check must not overlap the next run.
exec 9>"$WATCHDOG_DIR/state/health.lock"
flock -n 9 || exit 0

# problems: "<key><TAB><html line>", one per problem
problems() {
  local code d
  # Containers, from docker inspect. A crash loop is a container that crashed
  # in the last 3 minutes and was started again: true on every run while it
  # loops, so it is reported after HEALTH_DELAY_MIN like any other problem.
  # Docker Swarm (Dokploy) replaces a crashing task with a new container and
  # keeps only a couple of old ones: the loop is seen on the service.
  ids=""
  has_docker && ids=$(docker ps -aq)
  [ -n "$ids" ] && docker inspect $ids | python3 -c '
import html, json, sys, time, calendar
RECENT = 180                              # a crash in the last 3 minutes
now = time.time()
def ts(s):
    return calendar.timegm(time.strptime(s[:19], "%Y-%m-%dT%H:%M:%S")) if s and s[0] != "0" else 0
def out(key, label, text):
    print("%s\t📦 <b>%s</b> %s" % (key, html.escape(label), text))
def crashed(st):  # exited on its own: 0 = finished job, 143 = docker stop
    return not st["Running"] and st["Status"] != "created" and st["ExitCode"] not in (0, 143)

services = {}
for c in json.load(sys.stdin):
    st, name = c["State"], c["Name"].lstrip("/")
    service = (c["Config"].get("Labels") or {}).get("com.docker.swarm.service.name")
    if service:
        services.setdefault(service, []).append(st)
        continue
    if st["Restarting"] or (c["RestartCount"] > 0 and now - ts(st["FinishedAt"]) < RECENT):
        out("container|%s|loop" % name, name, "keeps crashing (%d restarts)" % c["RestartCount"])
    elif st["Running"] and (st.get("Health") or {}).get("Status") == "unhealthy":
        out("container|%s|unhealthy" % name, name, "unhealthy")
    elif crashed(st) and now - ts(st["FinishedAt"]) < 86400:
        out("container|%s|exited" % name, name, "stopped (exit code %d)" % st["ExitCode"])

for service, tasks in services.items():
    running = [t for t in tasks if t["Running"]]
    crashes = sorted((t for t in tasks if crashed(t)), key=lambda t: t["FinishedAt"])
    last = crashes[-1] if crashes else None
    if last and now - ts(last["FinishedAt"]) < RECENT:
        out("service|%s|loop" % service, service, "keeps crashing (exit code %d)" % last["ExitCode"])
    elif not running and last and now - ts(last["FinishedAt"]) < 86400:
        out("service|%s|down" % service, service, "not running (exit code %d)" % last["ExitCode"])
    elif any((t.get("Health") or {}).get("Status") == "unhealthy" for t in running):
        out("service|%s|unhealthy" % service, service, "unhealthy")
'

  while IFS=$'\t' read -r url expected name; do
    if ! code=$(site_status "$url" "$expected"); then
      if [ "$code" = 000 ]; then
        echo "site|$url	🌐 $(site_label "$url" "$name") no answer"
      else
        echo "site|$url	🌐 $(site_label "$url" "$name") HTTP $code${expected:+ (expected ${expected//,/ or })}"
      fi
    fi
  done < <(site_list SITES local)   # public ones: checked by the peer (PEER_SITES)

  # Cross-monitoring: the public sites of another server (PEER_SITES), seen
  # from here. Tells when that server, or its Internet access, is down: it
  # can't report that itself.
  local peer="${PEER_NAME:-peer}"
  while IFS=$'\t' read -r url expected name; do
    if ! code=$(site_status "$url" "$expected"); then
      if [ "$code" = 000 ]; then what="no answer"; else what="HTTP $code${expected:+ (expected ${expected//,/ or })}"; fi
      echo "peer|$url	🛰️ <b>$(esc "$peer")</b> · $(site_label "$url" "$name") $what"
    fi
  done < <(site_list PEER_SITES public)

  df --output=target,pcent -x tmpfs -x devtmpfs -x overlay -x squashfs -x efivarfs | tail -n +2 |
    while read -r mount pcent; do
      case "$mount" in /sys/*|/run/*|/var/lib/docker/*) continue ;; esac
      [ "${pcent%\%}" -ge "$DISK_WARN" ] &&
        echo "disk|$mount	💾 <code>$(esc "$mount")</code> is $pcent full"
    done
}

current=$(problems | sort -u -t$'\t' -k1,1)
[ "${1:-}" = "--dry-run" ] && { echo "Current problems:"; echo "${current:-none}" | cut -f2; }

message=$(echo "$current" | STATE="$STATE" NOW="$(date +%s)" DELAY=$((HEALTH_DELAY_MIN * 60)) SITE_DELAY=$((HEALTH_SITE_DELAY_MIN * 60)) \
  LABEL="$(esc "$(server_label)")" \
  DRY_RUN="$([ "${1:-}" = "--dry-run" ] && echo 1)" python3 -c '
import json, os, sys, time
path, now = os.environ["STATE"], int(os.environ["NOW"])
try:
    state = json.load(open(path))
except (OSError, ValueError):
    state = {}

def duration(seconds):
    m = max(1, round(seconds / 60))
    return "%d min" % m if m < 60 else "%dh%02d" % divmod(m, 60) if m < 1440 else "%d days" % (m // 1440)

def clock(t):
    return time.strftime("%H:%M", time.localtime(t))

current = dict(l.split("\t", 1) for l in sys.stdin.read().splitlines() if "\t" in l)
down, back = [], []
# A problem is sent after DELAY seconds of failing without a break, and
# resolved after DELAY seconds of working without a break: a service that
# flaps for a while gives one message each way, not one per run.
delay, site_delay = int(os.environ["DELAY"]), int(os.environ["SITE_DELAY"])
for key, line in current.items():
    s = state.setdefault(key, {"since": now, "alerted": False})
    s["line"] = line
    s.pop("ok_since", None)         # failing again: the healthy streak restarts
    # a site with an unexpected status is sent at once, other problems after DELAY
    if not s["alerted"] and now - s["since"] >= (site_delay if key.startswith(("site|", "peer|")) else delay):
        s["alerted"] = True
        down.append("• %s <i>since %s</i>" % (line, clock(s["since"])))
for key in [k for k in state if k not in current]:
    s = state[key]
    if not s["alerted"]:
        del state[key]              # failed less than DELAY: never sent
        continue
    s.setdefault("ok_since", now)
    if now - s["ok_since"] >= delay:
        del state[key]
        back.append("• %s · <i>lasted %s</i>" % (s["line"], duration(s["ok_since"] - s["since"])))

# The server is in each title, so the notification preview says where.
server = os.environ["LABEL"]
parts = []
if down: parts.append("🔴 <b>%s · Down</b>\n" % server + "\n".join(down))
if back:
    # Reminder of what is still down, sent earlier (not repeated in a Down part above)
    sent_now = {l for l in down}
    still = ["• %s <i>since %s</i>" % (state[k]["line"], clock(state[k]["since"]))
             for k in current if state.get(k, {}).get("alerted")]
    still = [l for l in still if l not in sent_now]
    msg = "✅ <b>%s · Resolved</b>\n" % server + "\n".join(back)
    if still:
        msg += "\n\n<i>Still down:</i>\n" + "\n".join(still)
    parts.append(msg)
print("\n\n".join(parts))
if not os.environ.get("DRY_RUN"):
    json.dump(state, open(path + ".tmp", "w"), indent=1)
    os.replace(path + ".tmp", path)
')

[ -z "$message" ] && exit 0
if [ "${1:-}" = "--dry-run" ]; then
  echo; echo "Message:"; echo "$message"
else
  date '+%F %T'; echo "$message"
  echo "$message" | send_telegram
fi
