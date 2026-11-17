#!/usr/bin/env bash
# Smoke-tests the deployed api-proxy function. See docs/api-proxy.md.
#
#   TRAVELINO_USER_TOKEN=<access token> tool/proxy_smoke.sh [--maps] [--gemini]
#
# Always (no Google cost): /health, the anon key alone is refused (401), a
# disallowed Place Details field is refused (400, before any charge), an
# unknown route (404), and one Unsplash photo (free; served from the server
# cache after the first run).
#   --maps    also one reverse geocode   (1 unit of the geocode bucket)
#   --gemini  also one tiny Gemini call  (1 unit of gemini_light, <= 16 output tokens)
#
# Env: TRAVELINO_USER_TOKEN (required) - a signed-in user's access token.
#      SUPABASE_URL, SUPABASE_ANON_KEY - default to the values in the repo's .env.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WITH_MAPS=0
WITH_GEMINI=0

die() { echo "error: $*" >&2; exit 2; }
usage() { sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'; }

while [ $# -gt 0 ]; do
  case "$1" in
    --maps) WITH_MAPS=1; shift ;;
    --gemini) WITH_GEMINI=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown option: $1 (see --help)" ;;
  esac
done

# Reads NAME from the repo .env without executing it.
from_dotenv() {
  [ -f "$ROOT/.env" ] || return 0
  grep -E "^$1=" "$ROOT/.env" | head -n1 | cut -d= -f2- | sed -e 's/^["'"'"']//' -e 's/["'"'"']$//' || true
}

command -v curl >/dev/null 2>&1 || die "curl not found"
SUPABASE_URL="${SUPABASE_URL:-$(from_dotenv SUPABASE_URL)}"
SUPABASE_ANON_KEY="${SUPABASE_ANON_KEY:-$(from_dotenv SUPABASE_ANON_KEY)}"
TOKEN="${TRAVELINO_USER_TOKEN:-}"
[ -n "$SUPABASE_URL" ] || die "SUPABASE_URL is not set (env or .env)"
[ -n "$SUPABASE_ANON_KEY" ] || die "SUPABASE_ANON_KEY is not set (env or .env)"
[ -n "$TOKEN" ] || die "TRAVELINO_USER_TOKEN is not set (see docs/api-proxy.md, 'Smoke test')"

BASE="${SUPABASE_URL%/}/functions/v1/api-proxy"
BODY="$(mktemp)"
trap 'rm -f "$BODY"' EXIT
FAILURES=0

# request METHOD PATH BEARER [JSON_BODY] -> prints the HTTP status; body in $BODY.
request() {
  local method="$1" path="$2" bearer="$3" data="${4:-}"
  local args=(-sS -o "$BODY" -w '%{http_code}' --max-time 60 -X "$method"
    -H "Authorization: Bearer $bearer" -H "apikey: $SUPABASE_ANON_KEY")
  if [ -n "$data" ]; then
    args+=(-H "Content-Type: application/json" --data "$data")
  fi
  # On a connection failure curl still prints 000 for the status.
  curl "${args[@]}" "$BASE$path" 2>/dev/null || true
}

# check NAME EXPECTED_STATUS ACTUAL_STATUS [BODY_SUBSTRING]
check() {
  local name="$1" want="$2" got="$3" needle="${4:-}"
  if [ "$got" = "$want" ] && { [ -z "$needle" ] || grep -q -- "$needle" "$BODY"; }; then
    echo "  ok    $name ($got)"
  else
    echo "  FAIL  $name: expected $want${needle:+ with '$needle'}, got $got"
    echo "        $(head -c 300 "$BODY" | tr '\n' ' ')"
    FAILURES=$((FAILURES + 1))
  fi
}

echo "api-proxy smoke test: $BASE"

check "health" 200 "$(request GET /health "$TOKEN")" '"ok":true'
check "anon key is not a user" 401 "$(request GET /health "$SUPABASE_ANON_KEY")"
check "disallowed detail field" 400 \
  "$(request GET '/maps/place/details/json?place_id=x&fields=editorial_summary' "$TOKEN")" \
  '"reason":"bad_request"'
check "unknown route" 404 "$(request GET /no-such-route "$TOKEN")" '"reason":"not_found"'
check "unsplash photo" 200 "$(request GET '/unsplash/random?query=mountains' "$TOKEN")" '"regular"'

if [ "$WITH_MAPS" -eq 1 ]; then
  check "reverse geocode" 200 \
    "$(request GET '/maps/geocode/json?latlng=48.8584,2.2945&result_type=country' "$TOKEN")" \
    '"status" *: *"OK"'
fi

if [ "$WITH_GEMINI" -eq 1 ]; then
  check "gemini budget" 200 "$(request POST '/gemini/v1beta/models/budget:generateContent' "$TOKEN" \
    '{"contents":[{"role":"user","parts":[{"text":"Reply with the single word: ok"}]}],"generationConfig":{"maxOutputTokens":16}}')" \
    '"candidates"'
fi

if [ "$FAILURES" -gt 0 ]; then
  echo "$FAILURES check(s) failed"
  exit 1
fi
echo "all checks passed"
