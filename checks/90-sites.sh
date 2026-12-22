#!/usr/bin/env bash
# Sites listed in SITES (.env, JSON): do they answer the expected status code,
# and when does their TLS certificate expire. No SITES: skipped.
set -uo pipefail

. "$(cd "$(dirname "$0")/.." && pwd)/lib.sh"

CERT_WARN_DAYS=21

list=$(site_list) || exit 0
[ -z "$list" ] && exit 0

problems="" min_days="" now=$(date +%s) total=0
while IFS=$'\t' read -r url expected name; do
  total=$((total + 1))
  if ! code=$(site_status "$url" "$expected"); then
    if [ "$code" = 000 ]; then
      problems="$problems
⚠️ $(site_label "$url" "$name") no answer"
    else
      problems="$problems
⚠️ $(site_label "$url" "$name") HTTP $code${expected:+ (expected ${expected//,/ or })}"
    fi
  fi

  case "$url" in https://*) ;; *) continue ;; esac
  host=${url#https://}; host=${host%%/*}; port=443
  case "$host" in *:*) port=${host##*:}; host=${host%:*} ;; esac
  end=$(echo | openssl s_client -connect "$host:$port" -servername "$host" 2>/dev/null \
        | openssl x509 -noout -enddate 2>/dev/null | cut -d= -f2)
  [ -z "$end" ] && continue
  days=$(( ($(date -d "$end" +%s) - now) / 86400 ))
  { [ -z "$min_days" ] || [ "$days" -lt "$min_days" ]; } && min_days=$days
  [ "$days" -lt "$CERT_WARN_DAYS" ] && problems="$problems
⚠️ $(site_label "$host" "$name") certificate expires in $days days"
done <<<"$list"

if [ -z "$problems" ]; then
  echo "<b>🌐 Sites</b> ✅ $total/$total as expected · certificates valid ${min_days:-?}+ days"
else
  echo "<b>🌐 Sites</b> · $total checked$problems"
  attention "🌐 $(echo "$problems" | grep -c .) site issue(s)"
fi
