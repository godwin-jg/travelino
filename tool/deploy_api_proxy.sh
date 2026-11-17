#!/usr/bin/env bash
# Deploys the api-proxy Supabase Edge Function. See docs/api-proxy.md.
#
#   tool/deploy_api_proxy.sh [--secrets FILE] [--skip-secrets] [--skip-tests] [--yes]
#
# Steps: 1) find the linked project, 2) type-check + test the function,
# 3) upload secrets from a local, git-ignored file, 4) confirm migrations
# 034_api_proxy.sql and 036_monetization.sql are applied, 5) deploy (JWT
# verification stays on).
#
# Env: SUPABASE_PROJECT_REF overrides the linked project;
#      API_PROXY_SECRETS_FILE overrides the secrets file
#      (default supabase/functions/.env, template supabase/functions/secrets.env.example).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FN_NAME="api-proxy"
FN_DIR="$ROOT/supabase/functions/$FN_NAME"
SECRETS_FILE="${API_PROXY_SECRETS_FILE:-$ROOT/supabase/functions/.env}"
REQUIRED_SECRETS="GOOGLE_MAPS_API_KEY GEMINI_API_KEY UNSPLASH_ACCESS_KEY"
SKIP_SECRETS=0
SKIP_TESTS=0
ASSUME_YES=0

die() { echo "error: $*" >&2; exit 1; }
step() { printf '\n==> %s\n' "$*"; }

usage() { sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'; }

while [ $# -gt 0 ]; do
  case "$1" in
    --secrets) [ $# -ge 2 ] || die "--secrets needs a file"; SECRETS_FILE="$2"; shift 2 ;;
    --skip-secrets) SKIP_SECRETS=1; shift ;;
    --skip-tests) SKIP_TESTS=1; shift ;;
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
[ -f "$FN_DIR/index.ts" ] || die "function not found at $FN_DIR"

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
    cd "$FN_DIR"
    deno check index.ts handler.ts deps.ts routes/*.ts ./*_test.ts
    deno test --allow-env --allow-net=127.0.0.1
  )
fi

# ── 3. secrets ───────────────────────────────────────────────────────────────
if [ "$SKIP_SECRETS" -eq 0 ]; then
  step "Secrets from $SECRETS_FILE"
  [ -f "$SECRETS_FILE" ] ||
    die "secrets file not found. Copy supabase/functions/secrets.env.example to $SECRETS_FILE and fill it in (or pass --skip-secrets)"
  if git -C "$ROOT" ls-files --error-unmatch "$SECRETS_FILE" >/dev/null 2>&1; then
    die "$SECRETS_FILE is tracked by git. Remove it from git (git rm --cached) and rotate the keys in it first"
  fi
  for name in $REQUIRED_SECRETS; do
    grep -Eq "^${name}=.+" "$SECRETS_FILE" || die "$name is missing or empty in $SECRETS_FILE"
  done

  TMP_SECRETS="$(mktemp)"
  chmod 600 "$TMP_SECRETS"
  trap 'rm -f "$TMP_SECRETS"' EXIT
  # NAME=value lines only; SUPABASE_* names are reserved by the platform.
  grep -E '^[A-Za-z_][A-Za-z0-9_]*=' "$SECRETS_FILE" | grep -Ev '^SUPABASE_' >"$TMP_SECRETS" || true
  echo "Setting: $(cut -d= -f1 "$TMP_SECRETS" | tr '\n' ' ')"
  supabase secrets set --env-file "$TMP_SECRETS" --project-ref "$REF"
  rm -f "$TMP_SECRETS"
fi

# ── 4. database ──────────────────────────────────────────────────────────────
step "Database"
echo "The function needs migrations supabase/migrations/034_api_proxy.sql"
echo "(quota tables, consume_api_quota, unsplash_cache) and 036_monetization.sql"
echo "(Pro limits, consume_ai_plan_quota for plan sessions). Without 034 every proxied"
echo "call fails closed with 503; without 036 every AI plan request does."
echo "Apply them with:  supabase db push"
confirm "Are 034_api_proxy.sql and 036_monetization.sql applied on $REF?" ||
  die "apply the migration first (supabase db push), then re-run with --skip-secrets"

# ── 5. deploy ────────────────────────────────────────────────────────────────
step "Deploy $FN_NAME"
# --use-api bundles server-side (no Docker). verify_jwt stays at its default (on).
supabase functions deploy "$FN_NAME" --project-ref "$REF" --use-api

step "Done"
echo "Smoke test:  TRAVELINO_USER_TOKEN=<a signed-in user's access token> tool/proxy_smoke.sh"
