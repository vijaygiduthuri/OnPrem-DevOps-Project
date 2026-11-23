#!/usr/bin/env bash
# Smoke test for Mini Status Hub. Works against any base URL:
#   ./smoke-test.sh                          # local docker compose (http://localhost:8080)
#   SKIP_OPENBAO=1 ./smoke-test.sh http://<node-ip>:30080   # NodePort on RKE2 (phase 3, no OpenBao yet)
#   ./smoke-test.sh https://<domain>         # through Traefik (phase 10)
set -euo pipefail

BASE_URL="${1:-http://localhost:8080}"
BASE_URL="${BASE_URL%/}"
fail=0

check() {
  local name="$1" ok="$2" detail="$3"
  if [[ "$ok" == "true" ]]; then
    printf '  [PASS] %-34s %s\n' "$name" "$detail"
  else
    printf '  [FAIL] %-34s %s\n' "$name" "$detail"
    fail=1
  fi
}

command -v jq >/dev/null || { echo "jq is required (sudo apt install -y jq)"; exit 1; }
echo "Smoke testing $BASE_URL"

code=$(curl -s -o /dev/null -w '%{http_code}' "$BASE_URL/")
check "GET / (frontend page)" "$([[ $code == 200 ]] && echo true || echo false)" "HTTP $code"

code=$(curl -s -o /dev/null -w '%{http_code}' "$BASE_URL/api/healthz")
check "GET /api/healthz" "$([[ $code == 200 ]] && echo true || echo false)" "HTTP $code"

status=$(curl -s "$BASE_URL/api/status")
check "api -> stats reachable" "$(jq -r '.stats_reachable' <<<"$status")" \
  "api=$(jq -r '.api.hostname' <<<"$status") stats=$(jq -r '.stats.hostname // "-"' <<<"$status")"
check "stats -> PostgreSQL" "$(jq -r '.stats.database.status == "up"' <<<"$status")" \
  "visitors=$(jq -r '.stats.database.visitors' <<<"$status")"
if [[ "${SKIP_OPENBAO:-0}" == "1" ]]; then
  printf '  [SKIP] %-34s %s\n' "stats -> OpenBao secret" "SKIP_OPENBAO=1 (source=$(jq -r '.stats.config.source' <<<"$status"))"
else
  check "stats -> OpenBao secret" "$(jq -r '.stats.config.source | startswith("openbao")' <<<"$status")" \
    "source=$(jq -r '.stats.config.source' <<<"$status")"
fi

before=$(curl -s -X POST "$BASE_URL/api/visit" | jq -r '.visitors')
after=$(curl -s -X POST "$BASE_URL/api/visit" | jq -r '.visitors')
check "visitor counter increments" "$([[ $after == $((before + 1)) ]] && echo true || echo false)" "$before -> $after"

echo "Kubernetes: $(jq -c '.stats.kubernetes | if .available then {namespace, count} else {reason} end' <<<"$status")"

if [[ $fail -eq 0 ]]; then echo "RESULT: all checks passed"; else echo "RESULT: some checks FAILED"; exit 1; fi
