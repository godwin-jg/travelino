#!/usr/bin/env bash
# Live end-to-end check of the deployed api-proxy, run by the project owner.
#
#   bash tool/proxy_live_check.sh
#
# Needs the Supabase CLI logged in and linked (it reads the service-role key
# with `supabase projects api-keys`, in memory only). It creates a temporary,
# already-confirmed user through the admin API (no email is sent), runs
# tool/proxy_smoke.sh --maps --gemini plus one Places Autocomplete call, shows
# the quota units recorded for that user, then deletes the account through
# the app's own delete_user RPC (with an admin delete as a fallback).
# Cost: about 1 Unsplash call, 1 geocode, 1 autocomplete and 1 tiny Gemini call.
# Never prints keys, tokens or passwords.
set -u
cd "$(dirname "$0")/.." || exit 2
REF=$(cat supabase/.temp/project-ref)
U=$(grep -E '^SUPABASE_URL=' .env | cut -d= -f2-)
A=$(grep -E '^SUPABASE_ANON_KEY=' .env | cut -d= -f2-)
SR=$(supabase projects api-keys --project-ref "$REF" -o json 2>/dev/null |
  python3 -c 'import json,sys; print(next(k["api_key"] for k in json.load(sys.stdin) if k.get("name")=="service_role"))')
[ -n "$SR" ] || { echo "no service role key"; exit 2; }
J=$(mktemp -d)
EMAIL="travelino-proxy-smoke-$(date +%s)@example.com"
PW=$(python3 -c 'import secrets; print(secrets.token_urlsafe(24))')
UID_=""

cleanup() {
  if [ -n "$UID_" ]; then
    code=$(curl -s -o /dev/null -w '%{http_code}' -H "apikey: $SR" -H "Authorization: Bearer $SR" "$U/auth/v1/admin/users/$UID_")
    if [ "$code" = "200" ]; then
      dc=$(curl -s -o /dev/null -w '%{http_code}' -X DELETE -H "apikey: $SR" -H "Authorization: Bearer $SR" "$U/auth/v1/admin/users/$UID_")
      echo "cleanup: admin delete of the test user -> HTTP $dc"
    else
      echo "cleanup: test user already gone (HTTP $code)"
    fi
  fi
  rm -rf "$J"
}
trap cleanup EXIT

echo "== create temporary user"
python3 - "$EMAIL" "$PW" > "$J/create.json" <<'EOF'
import json, sys
print(json.dumps({"email": sys.argv[1], "password": sys.argv[2], "email_confirm": True}))
EOF
code=$(curl -s -o "$J/user.json" -w '%{http_code}' -X POST -H "apikey: $SR" -H "Authorization: Bearer $SR" \
  -H "Content-Type: application/json" --data @"$J/create.json" "$U/auth/v1/admin/users")
UID_=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("id",""))' "$J/user.json" 2>/dev/null)
echo "   HTTP $code, user created: $([ -n "$UID_" ] && echo yes || echo no)"
[ -n "$UID_" ] || { head -c 300 "$J/user.json"; echo; exit 1; }

echo "== sign in"
python3 - "$EMAIL" "$PW" > "$J/login.json" <<'EOF'
import json, sys
print(json.dumps({"email": sys.argv[1], "password": sys.argv[2]}))
EOF
curl -s -o "$J/token.json" -X POST -H "apikey: $A" -H "Content-Type: application/json" \
  --data @"$J/login.json" "$U/auth/v1/token?grant_type=password"
TOKEN=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("access_token",""))' "$J/token.json" 2>/dev/null)
echo "   got access token: $([ -n "$TOKEN" ] && echo yes || echo no)"
[ -n "$TOKEN" ] || exit 1

echo "== smoke script (--maps --gemini)"
TRAVELINO_USER_TOKEN="$TOKEN" bash tool/proxy_smoke.sh --maps --gemini

echo "== places autocomplete through the proxy (1 unit)"
code=$(curl -s -o "$J/ac.json" -w '%{http_code}' -H "apikey: $A" -H "Authorization: Bearer $TOKEN" \
  "$U/functions/v1/api-proxy/maps/place/autocomplete/json?input=Mysore%20Palace&sessiontoken=smoke-$(date +%s)")
python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print("   HTTP", sys.argv[2], "google status:", d.get("status"), "| predictions:", len(d.get("predictions",[])), "|", (d.get("error_message") or "")[:120])' "$J/ac.json" "$code"

echo "== quota rows recorded for this user"
curl -s -H "apikey: $SR" -H "Authorization: Bearer $SR" \
  "$U/rest/v1/api_usage_daily?user_id=eq.$UID_&select=bucket,units,day" |
  python3 -c 'import json,sys; rows=json.load(sys.stdin); print("   " + (", ".join("%s=%s" % (r["bucket"], r["units"]) for r in rows) if isinstance(rows,list) else str(rows)[:200]))'

echo "== delete the account through the app's delete_user RPC"
code=$(curl -s -o "$J/del.json" -w '%{http_code}' -X POST -H "apikey: $A" -H "Authorization: Bearer $TOKEN" \
  -H "Content-Type: application/json" -d '{}' "$U/rest/v1/rpc/delete_user")
echo "   HTTP $code $(head -c 200 "$J/del.json")"
code=$(curl -s -o /dev/null -w '%{http_code}' -H "apikey: $SR" -H "Authorization: Bearer $SR" "$U/auth/v1/admin/users/$UID_")
echo "   user lookup after delete_user: HTTP $code (404 = deleted)"
rows=$(curl -s -H "apikey: $SR" -H "Authorization: Bearer $SR" "$U/rest/v1/api_usage_daily?user_id=eq.$UID_&select=bucket")
echo "   usage rows left for the deleted user: $rows"
