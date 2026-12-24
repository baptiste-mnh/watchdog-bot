# Helpers shared by report.sh and the checks. Checks print Telegram HTML.

# esc: escape text for Telegram HTML
esc() { printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'; }

# load_env: export the KEY=value lines of .env (values may be quoted).
# Read line by line rather than sourced, so it can't clash with
# read-only bash variables such as UID.
load_env() {
  local file="$WATCHDOG_DIR/.env" key value
  [ -f "$file" ] || return 0
  while IFS='=' read -r key value; do
    case "$key" in ''|\#*) continue ;; esac
    value=${value%\"}; value=${value#\"}; value=${value%\'}; value=${value#\'}
    export "$key=$value"
  done <"$file"
}

WATCHDOG_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export WATCHDOG_DIR
mkdir -p "$WATCHDOG_DIR/state"
load_env

# has_docker: Docker is optional. Without it, the image and container checks are
# skipped, and Trivy runs as a plain binary to scan the OS packages.
has_docker() { command -v docker >/dev/null; }

# cpu_arch: amd64 or arm64, to pick the right download (empty: not supported)
cpu_arch() {
  case "$(uname -m)" in x86_64) echo amd64 ;; aarch64|arm64) echo arm64 ;; esac
}

# running_images: one line per image of a running container:
#   "<image ref><TAB><names, comma separated>"
# A Docker Swarm task (e.g. Dokploy) is named after its service.
running_images() {
  has_docker || return 0
  docker ps --format '{{.Image}}	{{.Names}}	{{.Label "com.docker.swarm.service.name"}}' \
    | awk -F'\t' '{ print $1 "\t" ($3 != "" ? $3 : $2) }' | sort -u | awk -F'\t' '
    $1 != prev { if (prev != "") print prev "\t" names; prev = $1; names = $2; next }
    { names = names ", " $2 }
    END { if (prev != "") print prev "\t" names }'
}

# retry COMMAND...: run COMMAND until it succeeds, 4 times at most, with an
# exponential wait in between (15, 30, 60 s). The first wait must stay above
# 10 s: systemd-resolved caches a failed DNS answer (SERVFAIL) for that long,
# so a faster retry would only read the same error again.
retry() {
  local delay="${RETRY_DELAY:-15}" try
  for try in 1 2 3 4; do
    "$@" && return 0
    [ "$try" -lt 4 ] && sleep "$delay"
    delay=$((delay * 2))
  done
  return 1
}

# Trivy 0.77.0, pinned by digest: it gets the Docker socket, so a compromised
# release must not be pulled on its own. To update, change the version and digest.
TRIVY_IMAGE="aquasec/trivy:0.77.0@sha256:6c905f47039ccead7e05e9c452b9a880e02d5a410d7eb6b70fa71fd9f7f54a36"
# Same version as a binary, for servers without Docker: saved in bin/, pinned by
# the checksum of its archive. Change these with the image above.
TRIVY_VERSION=0.77.0
TRIVY_SHA256_amd64=c9504e6ff8184b91e8e7266c84ad8538f76347f1e5488e07cb083855883cd9a6
TRIVY_SHA256_arm64=fd74c0251b136a68532f1cdbe38c3a52c2da1b4f11b0b81f643babfbc36ca595
TRIVY_BIN="$WATCHDOG_DIR/bin/trivy-$TRIVY_VERSION"

# trivy_prepare: everything Trivy needs from the network, once per run, before
# the scans: its image, or its binary without Docker (fetched only when missing),
# and its CVE DB (refreshed when older than 24h). Fails when the DB is not ready.
# trivy_scan REF SEVERITIES: Trivy JSON report of image REF on stdout.
# trivy_host SEVERITIES: same for the host's OS packages (dpkg, rpm, apk...),
# whatever the distro: Trivy rates each CVE (Debian has no severity of its own).
# Scans take a lock, so runs that overlap (alert and report) don't fight over
# the DB. Errors are added to state/trivy-error.log (last 200 lines kept).
_trivy_log() {   # _trivy_log TITLE, error output on stdin
  local log="$WATCHDOG_DIR/state/trivy-error.log"
  { tail -n 180 "$log" 2>/dev/null; date '+%F %T'; echo "trivy $1"; tail -n 18; } > "$log.tmp"
  mv "$log.tmp" "$log"
}
_trivy() {
  local err="$WATCHDOG_DIR/state/trivy-error.tmp" rc cmd
  if has_docker; then
    cmd=(docker run --rm --pull missing
      -v /var/run/docker.sock:/var/run/docker.sock:ro
      -v trivy-cache:/root/.cache/trivy)
  else
    # Not /tmp: it is often in RAM, too small for the CVE DB on a Raspberry Pi
    mkdir -p "$WATCHDOG_DIR/state/tmp"
    cmd=(env TMPDIR="$WATCHDOG_DIR/state/tmp" "$TRIVY_BIN")
  fi
  flock "$WATCHDOG_DIR/state/trivy.lock" "${cmd[@]}" "$@" 2>"$err"
  rc=$?
  [ "$rc" -ne 0 ] && _trivy_log "$*" < "$err"
  rm -f "$err"
  return "$rc"
}
_trivy_pull() {
  local out
  docker image inspect "$TRIVY_IMAGE" >/dev/null 2>&1 && return 0
  out=$(docker pull -q "$TRIVY_IMAGE" 2>&1) || { echo "$out" | _trivy_log "pull"; return 1; }
}
# The archive is checked before it is unpacked, and older versions are removed.
_trivy_install() {
  local arch name sum tmp="$WATCHDOG_DIR/bin/trivy.tmp"
  [ -x "$TRIVY_BIN" ] && return 0
  arch=$(cpu_arch)
  case "$arch" in
    amd64) name=Linux-64bit sum=$TRIVY_SHA256_amd64 ;;
    arm64) name=Linux-ARM64 sum=$TRIVY_SHA256_arm64 ;;
    *) echo "error: no Trivy binary for $(uname -m)" | _trivy_log "install"; return 1 ;;
  esac
  rm -rf "$tmp"; mkdir -p "$tmp"
  if curl -fsSL -m 600 -o "$tmp/trivy.tar.gz" \
      "https://github.com/aquasecurity/trivy/releases/download/v$TRIVY_VERSION/trivy_${TRIVY_VERSION}_$name.tar.gz" \
    && echo "$sum  $tmp/trivy.tar.gz" | sha256sum -c - >/dev/null 2>&1 \
    && tar -xzf "$tmp/trivy.tar.gz" -C "$tmp" trivy; then
    rm -f "$WATCHDOG_DIR"/bin/trivy-*
    mv "$tmp/trivy" "$TRIVY_BIN"
  fi
  rm -rf "$tmp"
  [ -x "$TRIVY_BIN" ] && return 0
  echo "error: Trivy $TRIVY_VERSION download failed or wrong checksum" | _trivy_log "install"
  return 1
}
trivy_prepare() {
  if has_docker; then
    retry _trivy_pull
    retry _trivy "$TRIVY_IMAGE" image --download-db-only --quiet >/dev/null
  else
    retry _trivy_install && retry _trivy image --download-db-only --quiet >/dev/null
  fi
}
# trivy_error: one line, the last Trivy error (for messages)
trivy_error() {
  grep -v '^[0-9-]* [0-9:]*$\|^trivy ' "$WATCHDOG_DIR/state/trivy-error.log" 2>/dev/null \
    | grep -i 'error\|fatal\|denied\|toomany\|timeout' | tail -n 1 | cut -c1-200
}
trivy_scan() {
  _trivy "$TRIVY_IMAGE" image --quiet --scanners vuln \
    --severity "$2" --format json "$1"
}
trivy_host() {
  local root="" dir skip="" run=()
  if has_docker; then
    root=/host
    run=(-v /:/host:ro --security-opt label=disable "$TRIVY_IMAGE")
  fi
  for dir in proc sys dev run tmp var/lib/docker var/lib/containerd mnt home srv opt; do
    skip="$skip,$root/$dir"
  done
  _trivy "${run[@]}" rootfs --quiet --scanners vuln \
    --pkg-types os --skip-dirs "${skip#,}" \
    --severity "$1" --format json "${root:-/}"
}

# send_telegram: send stdin (Telegram HTML) to TELEGRAM_CHAT_ID, split in
# messages under Telegram's 4096-character cap, between paragraphs.
send_telegram() {
  python3 -c '
import sys, os, urllib.request, urllib.parse, urllib.error
text, chunks, cur = sys.stdin.read(), [], ""
for part in text.split("\n\n"):
    if cur and len(cur) + len(part) > 3900:
        chunks.append(cur); cur = ""
    cur = cur + "\n\n" + part if cur else part
chunks.append(cur)
url = "https://api.telegram.org/bot%s/sendMessage" % os.environ["TELEGRAM_BOT_TOKEN"]
for c in chunks:
    data = urllib.parse.urlencode({
        "chat_id": os.environ["TELEGRAM_CHAT_ID"], "text": c,
        "parse_mode": "HTML", "disable_web_page_preview": "true"}).encode()
    try:
        urllib.request.urlopen(url, data, timeout=30).read()
    except urllib.error.HTTPError as e:
        sys.exit("Telegram error: %s" % e.read().decode())
print("sent %d message(s)" % len(chunks))
'
}

# server_label: "<SERVER_NAME or hostname> · <distro> <version>", e.g.
# "my-server · Debian 12", for message headers.
server_label() {
  local os=""
  if [ -r /etc/os-release ]; then
    # NAME="Debian GNU/Linux", VERSION_ID="12" -> "Debian 12"
    os=$(. /etc/os-release && echo "${NAME%% *} ${VERSION_ID:-}")
  fi
  echo "${SERVER_NAME:-$(hostname)}${os:+ · $os}"
}

# os_vulns SEVERITIES: CVEs in the host's OS packages, one per line:
#   "<SEVERITY><TAB><CVE id><TAB><package><TAB><fixed version or empty>"
# SEVERITIES: comma list among CRITICAL,HIGH,MEDIUM,LOW,UNKNOWN.
# Trivy rates them on most distros (Debian, Ubuntu, Alpine, RHEL...). Trivy
# has no Fedora data, so on Fedora the dnf advisories are used instead, with
# their severity mapped: Critical -> CRITICAL, Important -> HIGH, Moderate ->
# MEDIUM, Low -> LOW. Fails (non-zero) when nothing could be scanned.
os_vulns() {
  local wanted=$1 id
  id=$(. /etc/os-release 2>/dev/null && echo "${ID:-}")
  if [ "$id" = fedora ] && command -v dnf >/dev/null; then
    timeout 300 dnf -q --assumeno advisory info --security </dev/null 2>/dev/null \
      | WANTED="$wanted" python3 -c '
import os, re, sys
wanted = set(os.environ["WANTED"].split(","))
sev_map = {"Critical": "CRITICAL", "Important": "HIGH", "Moderate": "MEDIUM", "Low": "LOW"}
advisories, cur = [], None
for line in sys.stdin:
    m = re.match(r"^Name\s*:\s*(\S+)", line)
    if m:
        cur = {"name": m.group(1), "title": "", "severity": "", "cves": []}
        advisories.append(cur); continue
    if cur is None: continue
    m = re.match(r"^(Title|Severity)\s*:\s*(.*)", line)
    if m: cur[m.group(1).lower()] = m.group(2).strip()
    for cve in re.findall(r"CVE-\d{4}-\d+", line):
        if cve not in cur["cves"]: cur["cves"].append(cve)
for a in advisories:
    sev = sev_map.get(a["severity"], "LOW")
    if sev not in wanted: continue
    parts = a["title"].rsplit("-", 2)   # "expat-2.11.0-1.fc45" -> expat, 2.11.0
    pkg, ver = (parts[0], parts[1]) if len(parts) == 3 else (a["title"], "")
    for cve in a["cves"] or [a["name"]]:
        print("\t".join((sev, cve, pkg, ver)))
'
  else
    local json
    json=$(trivy_host "$wanted") || return 1
    echo "$json" | python3 -c '
import json, sys
seen = set()
for r in json.load(sys.stdin).get("Results") or []:
    for v in r.get("Vulnerabilities") or []:
        key = (v["VulnerabilityID"], v["PkgName"])
        if key in seen: continue
        seen.add(key)
        print("\t".join((v["Severity"], v["VulnerabilityID"], v["PkgName"], v.get("FixedVersion") or "")))
'
  fi
}

# site_list: the URLs to check, from SITES in .env (JSON), one per line:
#   "<url><TAB><expected status codes, comma separated, or empty for any < 500><TAB><name>"
# SITES maps each URL to the status code it should answer (a code, a list of
# codes, or null for any code below 500), or to an object with a name:
#   SITES='{"https://example.com": 200,
#           "http://192.168.1.10:8123": {"name": "Home Assistant", "status": 200}}'
# Any URL works, local addresses included (http://IP:port for a service that
# is not exposed). The name, when set, is shown with the URL.
# PEER_SITES has the same format: another server's sites, checked from here
# (cross-monitoring). The health check splits the work: each server checks its
# own local URLs, and the public URLs of the other server (PEER_SITES), so a
# public site is checked from outside and alerted once. The weekly report
# checks all of SITES (codes and certificates).
site_list() {
  # site_list [VAR] [public|local]: VAR (default SITES) holds the JSON; with
  # "public" or "local", only those URLs (local: localhost, private IPs, *.local).
  local var="${1:-SITES}" json
  json="${!var:-}"
  [ -n "$json" ] || return 0
  python3 -c '
import ipaddress, json, sys
from urllib.parse import urlsplit
try:
    sites = json.loads(sys.argv[1])
except ValueError as e:
    sys.exit("%s in .env is not valid JSON: %s" % (sys.argv[3], e))
only = sys.argv[2]                           # "public", "local" or "" (all)
def local(url):
    host = urlsplit(url).hostname or ""
    if host == "localhost" or host.endswith(".local"):
        return True
    try:
        ip = ipaddress.ip_address(host)
        return ip.is_private or ip.is_loopback or ip.is_link_local
    except ValueError:
        return False
if isinstance(sites, list):                  # a plain list of URLs: any code < 500
    sites = {u: None for u in sites}
for url, spec in sites.items():
    if (only == "public" and local(url)) or (only == "local" and not local(url)):
        continue
    name = ""
    if isinstance(spec, dict):
        name, spec = spec.get("name", ""), spec.get("status")
    codes = [] if spec is None else spec if isinstance(spec, list) else [spec]
    print("%s\t%s\t%s" % (url, ",".join(str(c) for c in codes), name))
' "$json" "${2:-}" "$var"
}

# site_label URL NAME: "<b>NAME</b> <code>URL</code>", or the URL alone
site_label() {
  if [ -n "$2" ]; then echo "<b>$(esc "$2")</b> <code>$(esc "$1")</code>"; else echo "<code>$(esc "$1")</code>"; fi
}

# site_status URL EXPECTED: prints the HTTP status code of URL, and returns 0
# when it is one of EXPECTED (comma separated), or < 500 when EXPECTED is empty.
# 000 = no answer (DNS, connection, TLS or timeout).
site_status() {
  local code
  code=$(curl -s -o /dev/null -m 10 -w '%{http_code}' "$1")
  echo "$code"
  [ "$code" != 000 ] || return 1
  if [ -n "$2" ]; then
    case ",$2," in *",$code,"*) return 0 ;; *) return 1 ;; esac
  fi
  [ "$code" -lt 500 ]
}

# attention TEXT: a line for the "Needs attention" summary at the top of the
# weekly report (report.sh moves these lines out of the section).
attention() { echo "#ATTN $1"; }
