#!/bin/sh
# Usage: probe.sh URL
# Prints {"code": "...", "location": "...", "hsts": "...", "body": "..."} for
# the external data source. Retries on connection errors and 5xx while the
# edge is still picking up the new distribution or content.
set -eu

url=$1
body_file=$(mktemp)
trap 'rm -f "$body_file"' EXIT

i=0
while :; do
  out=$(curl -s -o "$body_file" --max-time 10 \
    -w '%{http_code}\t%header{location}\t%header{strict-transport-security}' "$url" || true)
  code=$(printf '%s' "$out" | cut -f1)
  case $code in 000 | 5??) ;; *) break ;; esac
  i=$((i + 1))
  if [ "$i" -ge 20 ]; then break; fi
  sleep 15
done

# Escape for JSON: drop control characters, then escape backslashes and quotes.
json() { printf '%s' "$1" | tr -d '\000-\037' | sed 's/\\/\\\\/g; s/"/\\"/g'; }

location=$(printf '%s' "$out" | cut -f2)
hsts=$(printf '%s' "$out" | cut -f3)
body=$(head -c 300 "$body_file")
printf '{"code":"%s","location":"%s","hsts":"%s","body":"%s"}\n' \
  "$(json "$code")" "$(json "$location")" "$(json "$hsts")" "$(json "$body")"
