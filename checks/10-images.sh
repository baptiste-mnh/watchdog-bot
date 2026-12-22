#!/usr/bin/env bash
# Running containers whose tag points to a newer image in its registry.
set -uo pipefail

. "$(cd "$(dirname "$0")/.." && pwd)/lib.sh"
DIR="$WATCHDOG_DIR"
if ! command -v regctl >/dev/null; then
  mkdir -p "$DIR/bin"
  curl -fsSL -o "$DIR/bin/regctl" \
    https://github.com/regclient/regclient/releases/latest/download/regctl-linux-amd64
  chmod +x "$DIR/bin/regctl"
  export PATH="$DIR/bin:$PATH"
fi

clean() { [ "$1" = "<no value>" ] && echo "" || echo "$1"; }

updates="" skipped="" count=0
for cid in $(docker ps -q); do
  name=$(docker inspect -f '{{index .Config.Labels "com.docker.swarm.service.name"}}' "$cid")
  [ -z "$name" ] || [ "$name" = "<no value>" ] && name=$(docker inspect -f '{{.Name}}' "$cid" | sed 's#^/##')
  ref=$(docker inspect -f '{{.Config.Image}}' "$cid")
  image_id=$(docker inspect -f '{{.Image}}' "$cid")

  case "$ref" in *@sha256:*) continue ;; esac               # pinned by digest
  digests=$(docker image inspect -f '{{range .RepoDigests}}{{.}} {{end}}' "$image_id")
  [ -z "$digests" ] && continue                              # built locally

  if ! remote=$(regctl image digest "$ref" 2>/dev/null); then
    skipped="$skipped, $name"
    continue
  fi
  case " $digests" in *"@$remote "*) continue ;; esac        # up to date

  cur=$(clean "$(docker image inspect -f '{{index .Config.Labels "org.opencontainers.image.version"}}' "$image_id")")
  new=$(clean "$(regctl image config "$ref" --format '{{index .Config.Labels "org.opencontainers.image.version"}}' 2>/dev/null)")
  if [ -z "$cur" ] || [ -z "$new" ]; then                    # no version label: show digests
    cur=$(echo "$digests" | grep -o 'sha256:[0-9a-f]*' | head -1 | cut -c8-14)
    new=$(echo "$remote" | cut -c8-14)
  fi
  updates="$updates
• <b>$(esc "$name")</b>  <code>$(esc "$cur") → $(esc "$new")</code>"
  count=$((count + 1))
done

if [ "$count" -eq 0 ]; then
  echo "<b>🐳 Images</b> ✅ all up to date"
else
  echo "<b>🐳 Images</b> · $count update(s)$updates"
  attention "🐳 $count image update(s) available"
fi
[ -n "$skipped" ] && echo "<i>Not checked (registry unreachable): $(esc "${skipped#, }")</i>"
exit 0
