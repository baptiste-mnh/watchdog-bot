#!/usr/bin/env bash
# Running containers whose tag points to a newer image in its registry.
set -uo pipefail

. "$(cd "$(dirname "$0")/.." && pwd)/lib.sh"
DIR="$WATCHDOG_DIR"
has_docker || exit 0

# regctl, pinned: bin/regctl is downloaded when missing or when it is not this
# exact file. A regctl installed on the system is used when bin/ has none.
# To update, change the version and the checksums.
REGCTL_VERSION=v0.12.0
ARCH=$(cpu_arch)
case "$ARCH" in
  amd64) REGCTL_SHA256=5d29de7d03b04b50e03d7504bf57430d0d0cb434ffa126989b09960f1b0180e4 ;;
  arm64) REGCTL_SHA256=e9fff169d2e659241f04d385306d1c2bf057d2e0de607367c9f7506c9787014d ;;
  *) echo "regctl: no pinned binary for $(uname -m)"; exit 1 ;;
esac
regctl_ok() { echo "$REGCTL_SHA256  $1" | sha256sum -c - >/dev/null 2>&1; }
if [ -e "$DIR/bin/regctl" ] || ! command -v regctl >/dev/null; then
  if ! regctl_ok "$DIR/bin/regctl"; then
    mkdir -p "$DIR/bin"
    tmp="$DIR/bin/regctl.tmp"
    curl -fsSL -o "$tmp" \
      "https://github.com/regclient/regclient/releases/download/$REGCTL_VERSION/regctl-linux-$ARCH" \
      || { rm -f "$tmp"; echo "regctl $REGCTL_VERSION: download failed"; exit 1; }
    regctl_ok "$tmp" || { rm -f "$tmp"; echo "regctl $REGCTL_VERSION: wrong checksum, not installed"; exit 1; }
    chmod +x "$tmp" && mv "$tmp" "$DIR/bin/regctl"
  fi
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
