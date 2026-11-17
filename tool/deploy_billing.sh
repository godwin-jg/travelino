#!/usr/bin/env bash
# Deploys the monetization Edge Functions billing, billing-rtdn and admob-ssv.
# See docs/monetization.md.
#
#   tool/deploy_billing.sh [--secrets FILE] [--service-account KEY.json]
#                          [--skip-secrets] [--skip-tests] [--print-rtdn-url] [--yes]
#
# Steps: 1) find the linked project, 2) type-check + test the functions,
# 3) upload secrets from a local, git-ignored file (--service-account encodes
# the Google key file into GOOGLE_PLAY_SERVICE_ACCOUNT_JSON), 4) confirm
# migration 036_monetization.sql is applied, 5) deploy billing (JWT
# verification on) and billing-rtdn + admob-ssv (JWT verification OFF: Pub/Sub
# and AdMob call them without a Supabase token), 6) print the URLs for Pub/Sub
# and AdMob (--print-rtdn-url includes the token).
#
# Env: SUPABASE_PROJECT_REF overrides the linked project;
#      BILLING_SECRETS_FILE overrides the secrets file (default
#      supabase/functions/.env.billing, template
#      supabase/functions/billing.secrets.env.example).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FN_ROOT="$ROOT/supabase/functions"
SECRETS_FILE="${BILLING_SECRETS_FILE:-$FN_ROOT/.env.billing}"
SERVICE_ACCOUNT_FILE=""
REQUIRED_SECRETS="ANDROID_PACKAGE_NAME GOOGLE_PLAY_SERVICE_ACCOUNT_JSON PLAY_RTDN_TOKEN"
SKIP_SECRETS=0
SKIP_TESTS=0
PRINT_RTDN_URL=0
ASSUME_YES=0

die() { echo "error: $*" >&2; exit 1; }
step() { printf '\n==> %s\n' "$*"; }

usage() { sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; }

while [ $# -gt 0 ]; do
  case "$1" in
    --secrets) [ $# -ge 2 ] || die "--secrets needs a file"; SECRETS_FILE="$2"; shift 2 ;;
    --service-account) [ $# -ge 2 ] || die "--service-account needs a file"; SERVICE_ACCOUNT_FILE="$2"; shift 2 ;;
    --skip-secrets) SKIP_SECRETS=1; shift ;;
    --skip-tests) SKIP_TESTS=1; shift ;;
    --print-rtdn-url) PRINT_RTDN_URL=1; shift ;;
    --yes|-y) ASSUME_YES=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown option: $1 (see --help)" ;;
  esac
done

confirm() {
  [ "$ASSUME_YES" -eq 1 ] && return 0
  [ -r /dev/tty ] || die "no terminal to confirm on; re-run with --yes once you have checked: $1"
  local answer
  read -r -p "$1 [y/N] " answer </dev/tty
  case "$answer" in y|Y|yes|YES) return 0 ;; *) return 1 ;; esac
}

command -v supabase >/dev/null 2>&1 || die "supabase CLI not found (https://supabase.com/docs/guides/cli)"
for fn in billing billing-rtdn admob-ssv; do
  [ -f "$FN_ROOT/$fn/index.ts" ] || die "function not found at $FN_ROOT/$fn"
done

# ── 1. linked project ────────────────────────────────────────────────────────
step "Project"
REF="${SUPABASE_PROJECT_REF:-}"
if [ -z "$REF" ] && [ -f "$ROOT/supabase/.temp/project-ref" ]; then
  REF="$(tr -d '[:space:]' <"$ROOT/supabase/.temp/project-ref")"
fi
[ -n "$REF" ] || die "no linked project. Run: supabase link --project-ref <ref>   (or set SUPABASE_PROJECT_REF)"
[[ "$REF" =~ ^[a-z0-9]{20}$ ]] || die "project ref looks wrong: '$REF'"

# Cross-check against the app's SUPABASE_URL so secrets never go to the wrong project.
if [ -f "$ROOT/.env" ]; then
  APP_URL="$(grep -E '^SUPABASE_URL=' "$ROOT/.env" | head -n1 | cut -d= -f2- | tr -d '"'"'"'[:space:]' || true)"
  if [ -n "$APP_URL" ] && [[ "$APP_URL" != "https://$REF.supabase.co"* ]]; then
    echo "warning: .env SUPABASE_URL ($APP_URL) is not project $REF"
    confirm "Deploy to $REF anyway?" || die "aborted"
  fi
fi
echo "Deploying to project $REF"

# ── 2. checks ────────────────────────────────────────────────────────────────
if [ "$SKIP_TESTS" -eq 0 ]; then
  step "Type-check and test"
  command -v deno >/dev/null 2>&1 || die "deno not found (install it, or pass --skip-tests)"
  (
    cd "$FN_ROOT/billing"
    deno check index.ts verify.ts rtdn.ts deps.ts ./*_test.ts
    deno test --allow-env --allow-net=127.0.0.1
  )
  ( cd "$FN_ROOT/billing-rtdn" && deno check index.ts )
  (
    cd "$FN_ROOT/admob-ssv"
    deno check index.ts handler.ts ssv.ts deps.ts ./*_test.ts
    deno test --allow-env --allow-net=127.0.0.1
  )
fi

# ── 3. secrets ───────────────────────────────────────────────────────────────
TMP_SECRETS=""
cleanup() { [ -n "$TMP_SECRETS" ] && rm -f "$TMP_SECRETS"; return 0; }
trap cleanup EXIT

if [ "$SKIP_SECRETS" -eq 0 ]; then
  step "Secrets from $SECRETS_FILE"
  [ -f "$SECRETS_FILE" ] ||
    die "secrets file not found. Copy supabase/functions/billing.secrets.env.example to $SECRETS_FILE and fill it in (or pass --skip-secrets)"
  if git -C "$ROOT" ls-files --error-unmatch "$SECRETS_FILE" >/dev/null 2>&1; then
    die "$SECRETS_FILE is tracked by git. Remove it from git (git rm --cached) and rotate the secrets in it first"
  fi

  TMP_SECRETS="$(mktemp)"
  chmod 600 "$TMP_SECRETS"
  # NAME=value lines only; SUPABASE_* names are reserved by the platform.
  grep -E '^[A-Za-z_][A-Za-z0-9_]*=' "$SECRETS_FILE" | grep -Ev '^SUPABASE_' >"$TMP_SECRETS" || true

  if [ -n "$SERVICE_ACCOUNT_FILE" ]; then
    [ -f "$SERVICE_ACCOUNT_FILE" ] || die "service account key not found: $SERVICE_ACCOUNT_FILE"
    command -v python3 >/dev/null 2>&1 || die "python3 is needed to check the key file"
    python3 -I - "$SERVICE_ACCOUNT_FILE" <<'EOF' || die "$SERVICE_ACCOUNT_FILE is not a Google service account key (JSON with type service_account, client_email, private_key)"
import json, sys
key = json.load(open(sys.argv[1]))
assert key.get("type") == "service_account" and "@" in key.get("client_email", "")
assert "BEGIN PRIVATE KEY" in key.get("private_key", "")
EOF
    grep -v '^GOOGLE_PLAY_SERVICE_ACCOUNT_JSON=' "$TMP_SECRETS" >"$TMP_SECRETS.next" || true
    mv "$TMP_SECRETS.next" "$TMP_SECRETS"
    chmod 600 "$TMP_SECRETS"
    printf 'GOOGLE_PLAY_SERVICE_ACCOUNT_JSON=%s\n' "$(base64 <"$SERVICE_ACCOUNT_FILE" | tr -d '\n')" >>"$TMP_SECRETS"
  fi

  for name in $REQUIRED_SECRETS; do
    grep -Eq "^${name}=.+" "$TMP_SECRETS" ||
      die "$name is missing or empty in $SECRETS_FILE${SERVICE_ACCOUNT_FILE:+ (and --service-account)}"
  done
  if ! grep -Eq '^ADMOB_REWARDED_AD_UNIT_IDS=.+' "$TMP_SECRETS"; then
    echo "warning: ADMOB_REWARDED_AD_UNIT_IDS is empty: admob-ssv answers AdMob but grants no rewards until it is set"
  fi
  RTDN_TOKEN="$(grep -E '^PLAY_RTDN_TOKEN=' "$TMP_SECRETS" | tail -n1 | cut -d= -f2-)"
  [[ "$RTDN_TOKEN" =~ ^[A-Za-z0-9_-]{32,}$ ]] ||
    die "PLAY_RTDN_TOKEN must be at least 32 letters, digits, - or _ (it goes in a URL). Generate one: openssl rand -hex 32"
  PACKAGE="$(grep -E '^ANDROID_PACKAGE_NAME=' "$TMP_SECRETS" | tail -n1 | cut -d= -f2-)"
  [[ "$PACKAGE" =~ ^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z][A-Za-z0-9_]*)+$ ]] ||
    die "ANDROID_PACKAGE_NAME doesn't look like a package name: '$PACKAGE'"

  echo "Setting: $(cut -d= -f1 "$TMP_SECRETS" | tr '\n' ' ')"
  supabase secrets set --env-file "$TMP_SECRETS" --project-ref "$REF"
  rm -f "$TMP_SECRETS"
  TMP_SECRETS=""
fi

# ── 4. database ──────────────────────────────────────────────────────────────
step "Database"
echo "The functions need migration supabase/migrations/036_monetization.sql"
echo "(play_purchases, entitlements, rewarded-ad bonus, AI plan sessions)."
echo "Without it every purchase check fails closed with 503. Apply it with:  supabase db push"
confirm "Is 036_monetization.sql applied on $REF?" ||
  die "apply the migration first (supabase db push), then re-run with --skip-secrets"

# ── 5. deploy ────────────────────────────────────────────────────────────────
step "Deploy billing (JWT verification on)"
supabase functions deploy billing --project-ref "$REF" --use-api
step "Deploy billing-rtdn (JWT verification off: Pub/Sub pushes to it)"
supabase functions deploy billing-rtdn --project-ref "$REF" --use-api --no-verify-jwt
step "Deploy admob-ssv (JWT verification off: AdMob calls it)"
supabase functions deploy admob-ssv --project-ref "$REF" --use-api --no-verify-jwt

# ── 6. next steps ────────────────────────────────────────────────────────────
step "Done"
BASE="https://$REF.supabase.co/functions/v1"
if [ "$PRINT_RTDN_URL" -eq 1 ] && [ -f "$SECRETS_FILE" ]; then
  TOKEN_FOR_URL="$(grep -E '^PLAY_RTDN_TOKEN=' "$SECRETS_FILE" | tail -n1 | cut -d= -f2-)"
  echo "Pub/Sub push endpoint:   $BASE/billing-rtdn?token=$TOKEN_FOR_URL"
else
  echo "Pub/Sub push endpoint:   $BASE/billing-rtdn?token=<PLAY_RTDN_TOKEN>   (--print-rtdn-url prints it filled in)"
fi
echo "AdMob SSV callback URL:  $BASE/admob-ssv"
echo
echo "Then: Play Console > Monetization setup > Real-time developer notifications > Send test message"
echo "      (billing-rtdn logs outcome \"test\"), and AdMob > ad unit > Server-side verification > Verify URL."
echo "Smoke test (a signed-in user's access token):"
echo "  curl -s -H \"Authorization: Bearer \$TRAVELINO_USER_TOKEN\" \"$BASE/billing/health?check=google\""
echo
echo "The api-proxy must be redeployed AFTER 036 is applied (it now charges AI plan sessions):"
echo "  tool/deploy_api_proxy.sh --skip-secrets"
echo "Never deploy billing-rtdn or admob-ssv without --no-verify-jwt: the platform would then"
echo "reject Pub/Sub and AdMob with 401 (Pub/Sub keeps retrying; rewards are lost)."
