# API proxy (`api-proxy` Edge Function)

## What it is

Travelino ships no third-party secret. The app reaches Gemini, the Google Maps web
services (Places, Directions, Distance Matrix, Geocoding) and Unsplash only through one
Supabase Edge Function, `api-proxy`. The function:

- holds the server keys as function secrets,
- requires a signed-in user on every route (it verifies the Supabase access token itself,
  on top of the platform's JWT check),
- charges each request to a per-user and a global **daily quota** before calling the
  upstream, so a leaked build or one heavy user can't run up the bill,
- refuses request options that cost more than the app needs (extra Place Details fields,
  live-traffic routing, oversized matrices, grounding tools, and so on).

The Maps **SDK** display keys (`android/local.properties`, `ios/Flutter/Secrets.xcconfig`)
stay in the app. They are restricted to the app's package and bundle id and are not part
of this.

```
app ──Bearer <user access token>──▶ /functions/v1/api-proxy/<route>
                                     │ verify user → validate → consume_api_quota
                                     ├─▶ maps.googleapis.com          (key added server-side)
                                     ├─▶ generativelanguage.googleapis.com
                                     └─▶ api.unsplash.com             (24 h server cache)
```

Code: `supabase/functions/api-proxy/` (`index.ts` entry, `handler.ts` pure handler,
`routes/*.ts`, `deps.ts` Supabase adapters). Database: `supabase/migrations/034_api_proxy.sql`.
Client: `lib/core/services/api_proxy.dart`.

## Routes

Base: `${SUPABASE_URL}/functions/v1/api-proxy`. Every call sends
`Authorization: Bearer <access token>` and `apikey: <SUPABASE_ANON_KEY>`. The proxy drops
any `key`/`client`/`signature` query parameter it receives and adds its own key. A
parameter given twice is refused. Any other path or method returns 404.

| Route | Upstream | Bucket | Units | Checks |
|---|---|---|---|---|
| `GET /maps/place/nearbysearch/json` | Places Nearby Search | `places_nearby` | 1 | `location` or `pagetoken`; `radius` ≤ 50000 |
| `GET /maps/place/details/json` | Place Details | `places_details` | 1 | `place_id`; `fields` required, each one in the allowlist below |
| `GET /maps/place/autocomplete/json` | Place Autocomplete | `places_autocomplete` | 1 | `input` 1–200 chars |
| `GET /maps/place/photo` | Place Photo | `place_photo` | 1 | `photo_reference`; `maxwidth` forced to 800. Returns `{"url": "<Google's redirect target>"}` |
| `GET /maps/directions/json` | Directions | `directions` | 1 | `origin` + `destination`; ≤ 25 waypoints; no `departure_time`/`traffic_model`; no `enc:` polylines |
| `GET /maps/distancematrix/json` | Distance Matrix | `distance_matrix` | origins × destinations | ≤ 25 per side, ≤ 100 elements; no `departure_time`/`traffic_model`; no `enc:` |
| `GET /maps/geocode/json` | Geocoding | `geocode` | 1 | `latlng` or `address` |
| `POST /gemini/v1beta/models/{name}:generateContent` | Gemini | see models | 1 | logical `name`; JSON body ≤ 256 KB; `maxOutputTokens` clamped |
| `POST /gemini/v1beta/models/{name}:streamGenerateContent?alt=sse` | Gemini (SSE) | see models | 1 | same; the stream is piped through unbuffered |
| `GET /unsplash/random?query=` | Unsplash random photo (landscape) | `unsplash` | 1, only on a cache miss | `query` 1–100 chars; cached 24 h per normalised query |
| `GET /health` | none | none | 0 | returns `{"ok":true,"user":"<uid>"}` |

**Place Details field allowlist:** `place_id, name, formatted_address, geometry, photos, types,
url, opening_hours, rating, user_ratings_total, reviews, price_level, website,
formatted_phone_number, address_components`. This is the union of the `PlaceFields` presets in
`lib/core/services/places_service.dart` plus `address_components` (teasers) and `reviews`
(landmark Q&A). A sub-field such as `geometry/location` is allowed when its parent is.
When a new call site needs another field, add it to `ALLOWED_DETAIL_FIELDS` in
`routes/maps.ts` and redeploy.

**Gemini models.** The app sends a logical name. The proxy maps it to a real model id
taken from a secret, so model ids can change without an app update:

| Logical name | Secret | Default when unset | Bucket |
|---|---|---|---|
| `plan` | `AI_MODEL_PLAN` | `gemini-2.5-flash-lite` | `gemini_heavy` |
| `plan_backup` | `AI_MODEL_PLAN_BACKUP` | `gemini-2.5-flash` | `gemini_heavy` |
| `expert` | `AI_MODEL_EXPERT` | `gemini-2.5-pro` | `gemini_heavy` |
| `workhorse` | `AI_MODEL_WORKHORSE` | `gemini-2.5-flash` | `gemini_light` |
| `budget` | `AI_MODEL_BUDGET` | `gemini-2.5-flash-lite` | `gemini_light` |

The proxy also checks every Gemini request:

- `generationConfig.maxOutputTokens` is set to at most `AI_MAX_OUTPUT_TOKENS` (default
  32768, thinking tokens included). If it is missing it is set to that cap.
  `candidateCount` is forced to 1.
- These are refused with 400, because the app never sends them and they bill beyond
  text tokens: tools other than function declarations (Google Search grounding, code
  execution, URL context), `cachedContent`, snake_case `generation_config`, and media or
  file parts (`inlineData` / `inline_data` and `fileData` / `file_data`, matched in any
  case, anywhere in `contents` or the system instruction). Google bills media by page,
  duration or resolution rather than by size: a few KB of PDF can be 1000 pages at 258
  tokens each, so with media the 256 KB body cap would no longer bound input tokens. The
  app sends text only. A body nested more than 32 levels deep there is refused too,
  because it can't be checked.

The app's plan generation asks for up to 65536 tokens. With the default cap such requests
are clamped to 32768. Raise `AI_MAX_OUTPUT_TOKENS` if plans come back truncated.

**Maps responses are never cached by the proxy.** The Google Maps Platform terms don't
allow caching Places/Directions content beyond place IDs. Unsplash JSON is cached in
`public.unsplash_cache`. On a cache miss the proxy itself calls Unsplash's
`download_location`, as the API guidelines require, so the app must not.

## Errors

All proxy errors are JSON in Google's shape, so the Gemini SDK surfaces `message`:

```json
{"error":{"code":429,"status":"RESOURCE_EXHAUSTED","message":"You've reached today's limit for place searches. It resets at midnight UTC.","reason":"quota_exceeded","bucket":"places_nearby","scope":"user","resets_at":"2026-11-18T00:00:00.000Z"}}
```

| HTTP | `status` | `reason` | When |
|---|---|---|---|
| 401 | UNAUTHENTICATED | `unauthenticated` | missing, invalid or expired token; anon key; anonymous user |
| 429 | RESOURCE_EXHAUSTED | `quota_exceeded` | over the user's limit (`scope: user`), over the global limit or kill switch (`scope: global`, message "Travelino is busy right now. Please try again later.") |
| 400 | INVALID_ARGUMENT | `bad_request` | a check in the route table failed |
| 404 | NOT_FOUND | `not_found` | unknown route, method or model; Unsplash found no photo |
| 413 | INVALID_ARGUMENT | `too_large` | Gemini body over 256 KB |
| 502 | UNAVAILABLE | `upstream_error` | upstream unreachable or timed out, the sign-in check couldn't run, unexpected failure |
| 503 | UNAVAILABLE | `upstream_limited` | Unsplash answered 401/403/429; the quota store is unreachable (fails closed) |
| 503 | UNAVAILABLE | `not_configured` | a server key or model secret is missing or invalid |

Google's own responses pass through unchanged otherwise, including error bodies, HTTP
5xx and Maps `status` fields such as `ZERO_RESULTS` and `OVER_QUERY_LIMIT`. Units are
refunded only when the upstream answers with an HTTP 5xx, or when the connection to it
fails (DNS, connect, reset). They are not refunded for 4xx answers or Maps error
statuses, because Google may still bill those. They are not refunded when the proxy
stops waiting (timeout) or the app hangs up either: by then the upstream has accepted
the request and may bill it. A non-streaming Gemini call keeps generating after the
proxy gives up, and the client controls how long a generation takes (model, prompt,
`maxOutputTokens`), so refunding timeouts would let slow calls run past the daily caps.

Logs hold one JSON line per request: `route`, `bucket`, `status`, `ms`. They never hold
request bodies, queries, coordinates, tokens, user ids or keys.

## Secrets

Set once per project. They are read on every request, so a change needs no redeploy.
Template: `supabase/functions/secrets.env.example`. Copy it to `supabase/functions/.env`,
which is git-ignored.

| Secret | Required | Notes |
|---|---|---|
| `GOOGLE_MAPS_API_KEY` | yes | Create a **new** server key (not the SDK key). Restrict it by API to Places API, Directions API, Distance Matrix API and Geocoding API. Set a daily cap per API in Google Cloud as a backstop. |
| `GEMINI_API_KEY` | yes | Google AI Studio key. |
| `UNSPLASH_ACCESS_KEY` | yes | Unsplash "Access Key". |
| `AI_MODEL_PLAN`, `AI_MODEL_PLAN_BACKUP`, `AI_MODEL_EXPERT`, `AI_MODEL_WORKHORSE`, `AI_MODEL_BUDGET` | no | Real model ids; see the defaults above. |
| `AI_MAX_OUTPUT_TOKENS` | no | Default 32768. |

`SUPABASE_URL`, `SUPABASE_ANON_KEY` and `SUPABASE_SERVICE_ROLE_KEY` are provided by the
platform. The service-role key is used only for `consume_api_quota` and `unsplash_cache`.

After the proxy is live, **rotate the old keys** that were in the app's `.env` (Gemini,
the Maps web-services key, Unsplash). Every build shipped so far contains them.

## Deploy

Prerequisites: the Supabase CLI, Deno (for the pre-deploy tests), and the project linked
once with `supabase link --project-ref <ref>`.

1. Apply the database migration: `supabase db push` (applies `034_api_proxy.sql`).
2. Fill `supabase/functions/.env` from the template.
3. Run `tool/deploy_api_proxy.sh`. It:
   - checks the linked project ref, and warns if it isn't the one in the app's `.env` `SUPABASE_URL`,
   - runs `deno check` and `deno test` on the function,
   - uploads the secrets (`supabase secrets set --env-file`, SUPABASE_* lines skipped). It
     refuses a secrets file that is tracked by git,
   - asks you to confirm migration 034 is applied,
   - runs `supabase functions deploy api-proxy --use-api`. This bundles server-side, so
     no Docker is needed, and JWT verification stays on.

   Options: `--secrets FILE`, `--skip-secrets` (redeploy code only), `--skip-tests`, `--yes`.
4. Run the smoke test (below).
5. Remove `GEMINI_API_KEY`, `GOOGLE_MAPS_API_KEY`, `UNSPLASH_ACCESS_KEY`,
   `UNSPLASH_SECRET_KEY` and `UNSPLASH_APP_ID` from the app's `.env`. It is bundled into
   the app, and a release or profile build that still holds one of them refuses to start.
   Keep them in `.env.direct` (git-ignored, never bundled) if you want debug direct mode.
6. Ship the app build that uses the proxy. Release builds always use it. Debug builds can
   call the APIs with local keys instead: put `API_MODE=direct` and the keys in
   `.env.direct` and run `flutter run --dart-define-from-file=.env.direct`
   (see `.env.example`).

No `supabase/config.toml` is needed. The CLI deploys without one, and JWT verification
defaults to on. If you ever add a config.toml, keep `[functions.api-proxy] verify_jwt = true`.

### Smoke test

```sh
# A signed-in user's access token (use a test account):
export TRAVELINO_USER_TOKEN=$(curl -s "$SUPABASE_URL/auth/v1/token?grant_type=password" \
  -H "apikey: $SUPABASE_ANON_KEY" -H "content-type: application/json" \
  -d '{"email":"test@example.com","password":"..."}' | jq -r .access_token)

tool/proxy_smoke.sh            # health, 401, 400, 404, one Unsplash photo: no Google cost
tool/proxy_smoke.sh --maps     # + one reverse geocode (1 geocode unit)
tool/proxy_smoke.sh --gemini   # + one tiny Gemini call (1 gemini_light unit)
```

`SUPABASE_URL` and `SUPABASE_ANON_KEY` default to the values in the repo's `.env`.

### Local tests

```sh
cd supabase/functions/api-proxy
deno check index.ts handler.ts deps.ts routes/*.ts *_test.ts
deno test --allow-env --allow-net=127.0.0.1
```

The tests use injected fakes and a local `Deno.serve` upstream (for SSE streaming). They
need no Supabase, Docker or network beyond 127.0.0.1.

## Quotas

Units per UTC day. A quota resets at 00:00 UTC. The table below is what
migration 034 seeded. Migration 036 (see `docs/monetization.md`) adds Pro limits
(`per_user_daily_pro`), the `ai_plans` and `billing_verify` buckets, raises the free
gemini_heavy limit to 20, and requires redeploying the proxy after it is applied.
Seeded by migration 034:

| Bucket | Per user / day | Global / day | Counts |
|---|---|---|---|
| `places_nearby` | 150 | 1500 | Nearby Search requests (each page is one; one Route Discovery run spends up to 30) |
| `places_details` | 100 | 3000 | Place Details requests |
| `places_autocomplete` | 200 | 10000 | Autocomplete requests |
| `place_photo` | 300 | 10000 | Place Photo requests (the app caches each photo 30 days) |
| `directions` | 40 | 2000 | Directions requests |
| `distance_matrix` | 300 | 6000 | Distance Matrix **elements** (origins × destinations) |
| `geocode` | 60 | 3000 | Geocoding requests |
| `gemini_heavy` | 15 | 1000 | `plan`, `plan_backup`, `expert` calls |
| `gemini_light` | 150 | 10000 | `workhorse`, `budget` calls |
| `unsplash` | 30 | 1200 | Unsplash API calls (cache misses only) |

Charging is atomic. A request is counted only when both the user's and the global counter
stay within their limits. Run these in the SQL editor:

```sql
-- Change a limit (applies to the next request; today's usage is kept):
UPDATE public.api_quota_config SET per_user_daily = 200, global_daily = 2500
 WHERE bucket = 'places_nearby';

-- Today's usage:
SELECT * FROM public.api_usage_global_daily
 WHERE day = (now() AT TIME ZONE 'UTC')::date ORDER BY bucket;

-- One user's usage today:
SELECT * FROM public.api_usage_daily
 WHERE user_id = '<uuid>' AND day = (now() AT TIME ZONE 'UTC')::date;

-- Optional cleanup of old usage rows and stale Unsplash cache rows:
SELECT public.purge_api_usage(35);
```

### Kill switch

```sql
UPDATE public.api_quota_config SET enabled = false WHERE bucket = 'gemini_heavy';  -- off
UPDATE public.api_quota_config SET enabled = true  WHERE bucket = 'gemini_heavy';  -- back on
```

While a bucket is disabled, every request in it gets 429 with `scope: global` ("Travelino
is busy right now"). Nothing reaches the upstream. Refunds still work. To stop
everything at once, run `UPDATE public.api_quota_config SET enabled = false;`.

## Edge Function limits: Free vs paid plan

- Wall clock per request: **150 s on Free, 400 s on paid plans**. The response must
  **start** within 150 s on every plan (request idle timeout).
- The proxy waits at most 140 s for Gemini's response headers, 15 s for Maps and 10 s for
  Unsplash. After that it answers 502 and the unit **stays charged** (see Errors). A
  non-streaming `generateContent` call sends its headers only once the whole answer is
  done, so a long one (a slow model, a large `maxOutputTokens`) can hit the 140 s limit
  and cost a unit without an answer. The app streams most plans; its unstreamed plan
  calls (trips with more than 30 places, the fallback after a failed stream) give up
  after 140 s as well. A started SSE stream is not timed by the proxy, only by the
  platform's wall clock.
- The app ends a plan stream before the wall clock: its plan deadline in proxy mode is
  `AI_PROXY_MAX_STREAM_SECONDS` from the app's `.env`, default **140** (Free plan). On a
  paid plan set `AI_PROXY_MAX_STREAM_SECONDS=380`.
- 2 s CPU per request (waiting on I/O doesn't count) and 256 MB memory. The proxy only
  parses small JSON and pipes streams, so it stays far below both.
