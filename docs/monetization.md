# Monetization

Travelino earns money four ways, all decided on the server:

| Stream | What the user gets | Where it is enforced |
|---|---|---|
| **Travelino Pro** (subscription `travelino_pro`, base plans `monthly`, `yearly`) | Pro limits for as long as the subscription is active | `billing` / `billing-rtdn` functions, `play_purchases`, `user_entitlements` |
| **Trip Pass** (consumable `trip_pass`) | Pro limits for 7 days; a pass bought while one runs extends it | same |
| **Rewarded ads** (AdMob) | +1 AI trip plan for today per ad, at most 3 a day | `admob-ssv` function, `api_quota_bonus` |
| **Affiliate links** (stays, tickets and tours) | Partner search links in the plan view, with a disclosure | `affiliate_partners` (disabled until you join a programme) |

The free tier stays generous. Pro raises the daily limits; it doesn't unlock separate features.

```
Google Play ──purchase token──▶ app ──POST /billing/verify──▶ billing ──▶ Play Developer API (verify,
     │                                                         │          acknowledge, consume)
     └─ RTDN ─▶ Pub/Sub ─push─▶ billing-rtdn?token=… ──────────┤
                                                               ▼
AdMob ──signed SSV callback──▶ admob-ssv ──────────▶ Postgres: play_purchases, user_entitlements,
                                                              api_quota_bonus, ai_plan_sessions
app ──rpc my_entitlements() / my_quota_status()──────────────▶        │
app ──api-proxy (Gemini, Maps)──▶ consume_ai_plan_quota / consume_api_quota (Pro limit + ad bonus)
```

Code: `supabase/functions/billing/` (verify + RTDN code, tests), `supabase/functions/billing-rtdn/`
(entry point only), `supabase/functions/admob-ssv/`, `supabase/functions/api-proxy/` (AI plan
sessions). Database: `supabase/migrations/036_monetization.sql`. Deploy: `tool/deploy_billing.sh`.

---

## 1. Limits and tiers

All limits are per user per UTC day (they reset at 00:00 UTC) and live in
`public.api_quota_config`. A change applies to the next request; nobody needs an app update.
Seeded by 036 (034's free limits kept, except `gemini_heavy` 15 → 20):

| Bucket | Counts | Free | Pro | Global (everyone) |
|---|---|---|---|---|
| `ai_plans` | AI plan **sessions** (see below) | 5 | 30 | 1000 |
| `gemini_heavy` | plan / plan_backup / expert requests (backstop) | 20 | 120 | 1000 |
| `gemini_light` | workhorse / budget requests (assistant, Q&A) | 150 | 600 | 10000 |
| `places_nearby` | Nearby Search pages | 150 | 300 | 1500 |
| `places_details` | Place Details | 100 | 300 | 3000 |
| `places_autocomplete` | Autocomplete | 200 | 400 | 10000 |
| `place_photo` | Place Photos | 300 | 600 | 10000 |
| `directions` | Directions | 40 | 120 | 2000 |
| `distance_matrix` | Distance Matrix elements | 300 | 900 | 6000 |
| `geocode` | Geocoding | 60 | 180 | 3000 |
| `unsplash` | Unsplash cache misses | 30 | same | 1200 |
| `billing_verify` | Play API reads made for one user's purchase checks | 60 | 60 | 200000 |

Rewarded-ad bonus units raise that day's `ai_plans` limit; each bonus plan session also allows
its `plan_session_max_requests` (4) requests in `gemini_heavy`, so an ad-earned plan can't be
blocked by the backstop.

**Global caps are your bill ceiling** and were not raised. One Pro user may now spend up to 120
heavy Gemini requests a day, so raise `global_daily` (especially `gemini_heavy` and `ai_plans`) as
subscribers grow.

**AI plan sessions.** The api-proxy charges `ai_plans` once per plan, not per request: a heavy
Gemini request starts a session (1 unit) unless the user's session had a request in the last 5
minutes and has fewer than 4 requests, in which case it joins it (0 units). One plan with its
retries (plan model, then backup) is one session. When a session's first request never produced a
plan (Gemini 5xx, connection failure, or `gemini_heavy` refused it), the unit is given back, unless
another request already joined the session. A timeout stays charged (Google bills it).
Out of plan sessions → 429 with `"bucket":"ai_plans"` and the message
"You've used today's AI trip plans."

```sql
-- Change limits (free, Pro):
UPDATE public.api_quota_config SET per_user_daily = 8, per_user_daily_pro = 40 WHERE bucket = 'ai_plans';
-- Same limit for both tiers:
UPDATE public.api_quota_config SET per_user_daily_pro = NULL WHERE bucket = 'unsplash';
-- Bill ceiling:
UPDATE public.api_quota_config SET global_daily = 3000 WHERE bucket = 'gemini_heavy';
-- Kill switch (every request in the bucket gets 429 scope global), and back:
UPDATE public.api_quota_config SET enabled = false WHERE bucket = 'ai_plans';
UPDATE public.api_quota_config SET enabled = true  WHERE bucket = 'ai_plans';
```

**Settings** (`public.monetization_config`, one row):

| Column | Default | Meaning |
|---|---|---|
| `trip_pass_days` | 7 | Pro days per Trip Pass unit (applies to passes granted from now on) |
| `ad_reward_bucket` | `ai_plans` | the bucket a rewarded ad adds to |
| `ad_reward_units` | 1 | units per verified reward |
| `ad_reward_daily_cap` | 3 | most bonus **units** ads may add per user per UTC day |
| `plan_session_minutes` | 5 | how long a plan session stays open after its last request |
| `plan_session_max_requests` | 4 | requests per session |
| `subscription_grace_hours` | 24 | an auto-renewing subscription stays Pro this long past its recorded expiry until a notification says otherwise (renewal processing, Play's silent grace period, a late RTDN) |

```sql
UPDATE public.monetization_config SET trip_pass_days = 10, ad_reward_daily_cap = 5;
```

**Free Pro by hand** (testers, support, promotions): source `promo`.

```sql
INSERT INTO public.pro_promo_grants (user_id, expires_at, note)
VALUES ('<user uuid>', now() + interval '30 days', 'launch promo');
```

---

## 2. Products and prices (Play Console)

Create, in **Play Console → your app → Monetize with Play → Products**:

1. **Subscription** product id `travelino_pro`, name "Travelino Pro", with two auto-renewing base plans:
   `monthly` (1 month) and `yearly` (1 year). Keep the defaults for grace period, account hold,
   pause and resubscribe (the backend handles all of them).
2. **One-time product** id `trip_pass`, "Trip Pass (7 days)". The app consumes nothing itself;
   the server consumes the pass after granting it, so it can be bought again.

Product ids are configuration: the app has one Dart constant file, the server reads the secret
`PLAY_PRODUCT_IDS` (default `travelino_pro:subscription,trip_pass:trip_pass`). To sell another
product, add it to both.

**Prices: worldwide.** Set a USD base price and let Play generate local prices, then lower the
markets where that is too much (Play Console → Pricing templates / "Update exchange rates", and edit
single countries). Suggested starting points:

| Product | USD base | Notes |
|---|---|---|
| Pro monthly | $4.99 | |
| Pro yearly | $29.99 | about 50% off monthly; make yearly the highlighted choice |
| Trip Pass | $2.99 | for a single trip; no renewal |

For price-sensitive markets set lower local prices rather than converting the USD price, for
example India ₹149 / month, ₹999 / year, ₹79 pass, and similar reductions in Indonesia, Brazil,
Turkey, Egypt and other emerging markets. The paywall always shows the price Play returns for the
user's country; no price is hard-coded in the app.

---

## 3. Google Play setup (owner)

### 3.1 Google Play Developer API access

1. In Google Cloud (any project you own; one project for the app is simplest), enable the
   **Google Play Android Developer API**.
2. **IAM & Admin → Service accounts → Create** a service account (no Cloud roles needed). Create a
   **JSON key** and download it. Keep it out of the repo.
3. **Play Console → Users and permissions → Invite new users**: enter the service account's email,
   add your app, and grant **View financial data** and **Manage orders and subscriptions**. New
   permissions can take a while (sometimes hours) to reach the API; until then Google answers 403,
   `billing` answers 503 `not_configured` and logs it.

### 3.2 Real-time developer notifications (RTDN)

1. Google Cloud → **Pub/Sub → Topics → Create** e.g. `play-rtdn`.
2. On the topic's **Permissions**, add principal
   `google-play-developer-notifications@system.gserviceaccount.com` with role **Pub/Sub Publisher**.
3. **Create a push subscription** on the topic. Endpoint:
   `https://<project-ref>.supabase.co/functions/v1/billing-rtdn?token=<PLAY_RTDN_TOKEN>`
   (`tool/deploy_billing.sh --print-rtdn-url` prints it filled in). Keep "Enable payload
   unwrapping" off (both forms work). No push authentication is needed: the token is checked.
   Retry policy "exponential backoff" is fine; a push that fails is retried until the
   subscription's message retention (default 7 days) runs out.
4. **Play Console → Monetize with Play → Monetization setup → Real-time developer notifications**:
   enable, topic name `projects/<gcp-project>/topics/play-rtdn`, choose **Get all notifications for
   subscriptions and one-time products**, save, then **Send test message**. The function log shows
   `{"fn":"billing-rtdn",...,"type":"test","outcome":"test"}`.

`billing-rtdn` must be deployed with JWT verification **off**; Pub/Sub can't send a Supabase token.

### 3.3 License testers

**Play Console → Settings → License testing**: add the Google accounts of everyone who tests.
They get test cards ("Test instrument, always approves / always declines", "Slow test card,
approves / declines after a few minutes", "Test card, approves then charges back"), and
subscriptions renew fast (monthly every 5 minutes, yearly every 30 minutes, at most 6 renewals;
grace period 5 minutes, account hold 10 minutes). Unacknowledged tester purchases are refunded
after a few minutes, which makes acknowledgement bugs visible quickly. License testers' purchases
are recorded with `raw->>'test' = 'true'` and do grant Pro.

### 3.4 Secrets and deploy

```sh
cp supabase/functions/billing.secrets.env.example supabase/functions/.env.billing   # git-ignored
# fill in PLAY_RTDN_TOKEN (openssl rand -hex 32) and ADMOB_REWARDED_AD_UNIT_IDS
supabase db push                                      # applies 036_monetization.sql
tool/deploy_billing.sh --service-account ~/keys/play-service-account.json
tool/deploy_api_proxy.sh --skip-secrets               # redeploy the proxy AFTER 036 is applied
```

| Secret | Required | Used by | Notes |
|---|---|---|---|
| `GOOGLE_PLAY_SERVICE_ACCOUNT_JSON` | yes | billing, billing-rtdn | the key file, base64 or one-line JSON; `--service-account FILE` encodes it |
| `ANDROID_PACKAGE_NAME` | yes | billing, billing-rtdn | `com.travelino.travelino` |
| `PLAY_RTDN_TOKEN` | yes | billing-rtdn | ≥ 32 chars of `[A-Za-z0-9_-]`; goes in the push URL |
| `ADMOB_REWARDED_AD_UNIT_IDS` | for ads | admob-ssv | comma-separated, `ca-app-pub-…/NNNN` or `NNNN`; unset = callbacks grant nothing |
| `PLAY_PRODUCT_IDS` | no | billing, billing-rtdn | default `travelino_pro:subscription,trip_pass:trip_pass` |

Secrets are read on every request; changing one needs no redeploy. The script deploys `billing`
with JWT verification on and `billing-rtdn` / `admob-ssv` with `--no-verify-jwt`. If you ever add
`supabase/config.toml`, list them so a plain `supabase functions deploy` keeps that:

```toml
[functions.billing-rtdn]
verify_jwt = false
[functions.admob-ssv]
verify_jwt = false
```

Order matters: apply 036 before deploying the new api-proxy, or every AI plan request fails closed
(503) because `consume_ai_plan_quota` doesn't exist yet. The old proxy works with 036 applied.

Smoke test: `curl -s -H "Authorization: Bearer $TRAVELINO_USER_TOKEN" https://<ref>.supabase.co/functions/v1/billing/health?check=google`
→ `{"ok":true,"user":"…","play":{"package_name":"com.travelino.travelino","products":{…},"google_token":"ok"}}`.

---

## 4. AdMob setup (owner)

1. **AdMob → Apps → Add app** (Android; later iOS). Note the **app id** (`ca-app-pub-…~…`); it
   goes into the app build config, not into the repo.
2. **Ad units → Add ad unit → Rewarded**, reward amount `1`, reward item `plan`. Put its id in
   `ADMOB_REWARDED_AD_UNIT_IDS` and in the app's `.env` (public values).
3. On the ad unit: **Advanced settings → Server-side verification → Set up and verify callback
   URL**: `https://<project-ref>.supabase.co/functions/v1/admob-ssv`, then **Verify URL** and
   **Use verified URL**, **Save**. The verify request is answered 200 without granting anything (no
   or unknown user id, a test ad unit, or AdMob's test signing key). A bad signature gets 403.
4. **Privacy & messaging** (required before showing ads worldwide):
   - **European regulations** message (GDPR consent) for the EEA, the UK and Switzerland. Google's
     own consent tool is a Google-certified CMP integrated with the IAB TCF, which Google requires
     for personalized ads there.
   - **US state regulations** message, targeting all current and future supported US states.
   - For iOS later: the **IDFA explainer** message before the App Tracking Transparency prompt.
   The app shows these with the User Messaging Platform (UMP) SDK that ships with
   `google_mobile_ads`, and requests ads only once `canRequestAds()` is true.
5. Publish `app-ads.txt` on the developer website listed in Play Console.

SSV keeps the client honest: the app never grants itself anything. After the reward callback it
only refreshes `my_quota_status()`; the unit appears once AdMob's server call reaches `admob-ssv`
(usually within seconds). AdMob retries a failed callback up to 5 times, one second apart; each
`transaction_id` grants at most once.

---

## 5. Affiliate partners

Join the programmes, then enable a partner with one SQL update. All six are seeded **disabled**,
and their templates must be checked against the partner's own link builder first (parameter
names differ per programme and change over time; each row's `notes` says what to check).

| Partner | Kinds | Offered for | Programme |
|---|---|---|---|
| Booking.com | stay | everywhere | Booking.com Affiliate Partner Programme (`aid`) |
| Expedia | stay | everywhere | Expedia Group Affiliate Program |
| GetYourGuide | activity | everywhere | GetYourGuide Partner Program (`partner_id`) |
| Viator | activity | everywhere | Viator Partner Program (Tripadvisor) (`pid`, `mcid`, `medium`) |
| Agoda | stay | Asia-Pacific destinations | Agoda Partners (`cid`) |
| Klook | activity | Asia-Pacific destinations | Klook Affiliate Program (`aid`) |

```sql
UPDATE public.affiliate_partners
   SET affiliate_id = '<your id>',
       url_template = '<template checked in the partner link builder>',
       enabled = true
 WHERE partner = 'Booking.com';
```

Columns (signed-in users read **enabled** rows only; only you / the service role write):

| Column | Type | Meaning |
|---|---|---|
| `partner` | text, primary key | display name, e.g. `Booking.com` |
| `enabled` | boolean, default false | shown in the app only when true |
| `kinds` | text[] | `stay` (hotel / stay events: "Find stays"), `activity` (attractions: "Book tickets & tours") |
| `url_template` | text, https only | placeholders `{query}` `{lat}` `{lng}` `{checkin}` `{checkout}` `{adults}` `{aid}`; anything else is rejected by a check |
| `affiliate_id` | text | value for `{aid}` |
| `countries` | text[] or NULL | ISO 3166-1 alpha-2 codes (upper case) of the **destination**; NULL = everywhere |
| `priority` | int | lower first |
| `disclosure` | text | shown next to the link, default "We may earn a commission if you book through this link." |
| `notes` | text | owner notes (the seeds say what to verify) |
| `updated_at` | timestamptz | |

The app fills every placeholder URL-encoded: `{query}` place or city name, `{lat}` `{lng}`
decimal degrees, `{checkin}` `{checkout}` `YYYY-MM-DD` (trip dates; empty when unknown), `{adults}`
the traveller count (default 2), `{aid}` the affiliate id. It opens the link in the external
browser and logs an analytics event without personal data. Disclose affiliate links in the privacy
policy and store listing too.

---

## 6. Server API

All errors are JSON in the api-proxy's Google style:
`{"error":{"code":409,"status":"ALREADY_EXISTS","message":"…","reason":"other_account"}}`.

### 6.1 `billing` (JWT verification on)

Headers: `Authorization: Bearer <user access token>`, `apikey: <SUPABASE_ANON_KEY>`.

`POST /functions/v1/billing/verify`

```json
{"product_id": "travelino_pro", "purchase_token": "<Purchase.verificationData.serverVerificationData>", "kind": "subscription"}
```

`kind` is `subscription` or `one_time` (the Trip Pass). The server reads the purchase from the
Google Play Developer API, checks the package, the product, and that the purchase's
`obfuscatedExternalAccountId` (when present) equals the caller's account hash; binds the token to
the caller for good; acknowledges a paid subscription; grants and consumes a Trip Pass. Safe to
retry: a token is granted once, and a settled purchase checked in the last 10 minutes is answered
from the ledger without calling Google. 200 answer = the caller's `my_entitlements()` plus the
purchase:

```json
{
  "is_pro": true,
  "source": "subscription",
  "expires_at": "2026-12-17T12:00:00.000Z",
  "auto_renewing": true,
  "product_id": "travelino_pro",
  "base_plan_id": "monthly",
  "subscription_state": "active",
  "purchase": {
    "product_id": "travelino_pro",
    "kind": "subscription",
    "state": "active",
    "expires_at": "2026-12-17T12:00:00.000Z",
    "acknowledged": true,
    "consumed": false
  }
}
```

`purchase.state`: `active` (paid; for a pass: granted), `pending` (show "pending", it completes
later), `canceled`, `expired`, `on_hold`, `paused`, `grace`, `refunded`. `acknowledged` /
`consumed` false after a 200 means Google refused that step; the next verify (or RTDN) retries it.

| HTTP | `reason` | When | App should |
|---|---|---|---|
| 400 | `bad_request` | malformed body, unknown product, kind doesn't match the product | log; it's a bug |
| 400 | `invalid_purchase` | Google doesn't know the token / it isn't a Travelino product | "This purchase couldn't be verified." |
| 401 | `unauthenticated` | no / invalid token, account deleted | refresh the session, retry once |
| 409 | `other_account` | the token belongs to another Travelino account, or was bought for one | "This purchase belongs to a different Travelino account." Still `completePurchase` it |
| 413 | `too_large` | body over 16 KB | bug |
| 429 | `quota_exceeded` (`bucket: billing_verify`) | more than 60 Play reads today for this user | retry tomorrow |
| 502 | `upstream_error` | Google Play unreachable / 5xx | retry with backoff; don't `completePurchase` yet |
| 503 | `not_configured` | secrets missing, service account has no Play access | retry later |
| 503 | `upstream_limited` | database unreachable | retry later |

`GET /functions/v1/billing/health[?check=google]` → `{"ok":true,"user":"<uid>","play":{"package_name":…,"products":{…},"google_token":"ok"|"error"}}`
(`google_token` only with `?check=google`; the reason for an error is in the function log).

### 6.2 `billing-rtdn` (JWT verification off)

`POST /functions/v1/billing-rtdn?token=<PLAY_RTDN_TOKEN>` with Pub/Sub's push body. Wrong or
missing token → 401. Every notification is only a hint: the purchase is read again from the Play
Developer API and recorded from that read.

| Notification | Action |
|---|---|
| `subscriptionNotification` (any type) for a known token | re-read subscriptionsv2, update state / expiry / renewal, acknowledge if still pending, end a `linkedPurchaseToken` it replaced |
| `SUBSCRIPTION_PURCHASED` (4) for an unknown token | credit it to the owner of its `linkedPurchaseToken` (upgrade, plan change) or `outOfAppPurchaseContext.expiredPurchaseToken` (resubscribe from the Play Store), unless the purchase is tagged for another account; acknowledge |
| other subscription types for an unknown token | ignored (the app verifies new purchases itself) |
| `oneTimeProductNotification` for a known token | re-read productsv2: a completed pending pass is granted and consumed; a canceled one stops counting |
| `voidedPurchaseNotification` | Trip Pass: refunded at once (or, for a quantity-based partial refund, down to Google's `refundableQuantity`); a pass no account has verified yet is remembered so it never grants. Subscription: re-read; refunded (Pro ends now) when Google shows it revoked (expired), otherwise recorded as Google says (a refund of an earlier order or one issued without revoking access, or a subscription in account hold or paused, can still recover) |
| `testNotification` | logged as `test` |
| `pendingRefundReviewNotification` | logged; review it in Play Console |

Answers 200 `{"ok":true,"outcome":"…"}` for anything a retry can't change (unknown token, other
package, malformed body), and 503 when a retry helps (Google or the database unreachable, a missed
acknowledge or consume), so Pub/Sub redelivers.

Trust model: the notification only triggers a fresh read from Google, except for a voided
one-time purchase, which Google documents as sufficient on its own. Revoking someone's pass that
way needs both `PLAY_RTDN_TOKEN` and that purchase's token. The push URL (with the token) may show
in platform request logs; rotate the token if it leaks (section 10). Pub/Sub's OIDC-authenticated
push would be a stronger alternative; it isn't implemented here.

### 6.3 `admob-ssv` (JWT verification off)

`GET /functions/v1/admob-ssv?…&signature=…&key_id=…` (AdMob calls it). Verifies the ECDSA
signature over the query string with AdMob's published keys (cached up to 24 hours, refreshed when
an unknown `key_id` appears; keys older than 24 hours are never used: if AdMob's key server is
down past that, callbacks get 503 and AdMob retries), then `admob_grant_reward`. 200
`{"ok":true,"outcome":"granted"|"duplicate"|"capped"|"no_account","bonus":1,"bonus_cap":3}` or
`{"ok":true,"outcome":"ignored","reason":"no_user"|"ad_unit_not_allowed"|"no_transaction"|"stale"|"test_key"|"not_configured"|"no_query"}`
(a valid signature, or no query at all, but nothing to grant); 400 a query that isn't a signed
callback; 403 bad signature; 503 keys or database unreachable.

### 6.4 Database API for the app

Both RPCs require a signed-in user (`authenticated`); anon can call neither.

`rpc('my_entitlements')` → one row:

| Column | Type | Meaning |
|---|---|---|
| `is_pro` | boolean | Pro right now |
| `source` | text | `subscription` / `trip_pass` / `promo`; null when not Pro. An auto-renewing subscription is reported first, else the entitlement that lasts longest |
| `expires_at` | timestamptz | when that entitlement ends (a renewing subscription renews then; can be slightly in the past during renewal) |
| `auto_renewing` | boolean | it renews by itself; null when not Pro |
| `product_id` | text | `travelino_pro` / `trip_pass`; null for promo |
| `base_plan_id` | text | `monthly` / `yearly` for a subscription |
| `subscription_state` | text | the user's most relevant subscription even when it grants nothing: `on_hold` / `grace` → "Fix your payment in Google Play", `paused` → "Resume in Google Play", `canceled` → "Pro until …"; null if never subscribed |

`rpc('my_quota_status')` → one row per bucket (including `billing_verify`; show the ones you need):

| Column | Type | Meaning |
|---|---|---|
| `bucket` | text | e.g. `ai_plans` |
| `used` | int | units spent today (ai_plans: plan sessions started) |
| `limit` | int | the caller's tier limit, before bonus |
| `bonus` | int | today's bonus units (rewarded ads; `gemini_heavy` shows 4 per bonus plan) |
| `remaining` | int | `max(limit + bonus - used, 0)`: "plans left today" |
| `resets_at` | timestamptz | next 00:00 UTC |
| `tier` | text | `pro` / `free` |
| `free_limit`, `pro_limit` | int | both tiers, for the paywall comparison |
| `bonus_cap` | int | most bonus units ads may add per day (3 for `ai_plans`, else 0): offer "Watch an ad" only while `bonus < bonus_cap` |
| `enabled` | boolean | false while the bucket's kill switch is on |

`from('affiliate_partners').select(…)` → enabled partners (columns in section 5).

Service-role RPCs (the functions only): `billing_get_purchase`, `billing_upsert_purchase`,
`billing_set_flags`, `billing_mark_refunded`, `billing_mark_replaced`, `billing_note_voided`,
`billing_entitlements`,
`user_is_pro`, `consume_api_quota`, `consume_ai_plan_quota`, `refund_ai_plan_quota`,
`admob_grant_reward`, `purge_api_usage`. Every table here has RLS on; clients have no access to any
of them except enabled affiliate rows.

---

## 7. App integration (client side)

Checklist for `lib/features/billing/**`, the paywall, ads and affiliate links:

- **Play Billing Library 8+** is required for new apps and updates since 31 Aug 2026. Use
  `in_app_purchase` with `in_app_purchase_android` **0.5.0 or newer** (0.5.0 moved to Play Billing
  Library 8.0.0; 0.5.5 to 9.1.0). Check the merged manifest still has none of the permissions
  removed earlier (the plugin adds `com.android.vending.BILLING` itself).
- **Product ids** in one Dart file (`travelino_pro`, base plans `monthly` / `yearly`, `trip_pass`).
- **Buy** with `applicationUserName` = lower-case hex SHA-256 of the Supabase user id string (`user.id`,
  64 characters; on Android it becomes `obfuscatedAccountId`). The server refuses a purchase
  tagged for another account. Subscription base plans: pass the base plan's offer token from the
  Android product details. Trip Pass: `buyConsumable(..., autoConsume: false)`. **Never consume
  locally**: the server consumes the pass.
- **Purchase stream**: for each `purchased` / `restored` purchase send
  `{product_id, purchase_token: verificationData.serverVerificationData, kind}` to
  `billing/verify`; on 200 (and on 409 `other_account`) call `completePurchase`; on 502/503 retry
  later and leave the purchase pending in the stream. `pending` purchases: show "Purchase
  pending"; they complete later (stream update or the next app start). After the server consumed a
  pass, `completePurchase` may report an error; ignore it.
- **Restore** (`restorePurchases()`) on app start and from a "Restore purchases" button: Play
  returns active subscriptions and unconsumed passes; send each one to verify (settled ones are
  answered from the ledger).
- **Entitlements provider**: reads `my_entitlements()` and `my_quota_status()`; refreshes after a
  purchase, on app resume and on sign-in. Pro is never decided on the device.
- **Paywall `/pro`**: free vs Pro limits from `my_quota_status()` (`free_limit` / `pro_limit`),
  prices from Play product details (no hard-coded prices), monthly / yearly / Trip Pass buttons,
  restore, manage subscription link
  `https://play.google.com/store/account/subscriptions?sku=travelino_pro&package=com.travelino.travelino`,
  terms and privacy links. Don't sell a Trip Pass to someone with an auto-renewing subscription
  (it runs alongside, it doesn't add days).
- **Quota sheet**: on an api-proxy 429 with `scope: user` and the user not Pro, show the upgrade
  sheet; for `bucket: ai_plans` also offer "Watch an ad for 1 more plan" while `bonus < bonus_cap`.
  Pro users and `scope: global` get the plain "resets at midnight UTC" message. One sheet at a time.
- **Rewarded ads**: `google_mobile_ads` with UMP: request consent info at start, show the form when
  required, load ads only when `canRequestAds()`. Set
  `ServerSideVerificationOptions(userId: <Supabase user id>)` on the rewarded ad. After
  `onUserEarnedReward`, refresh `my_quota_status()` (poll briefly: the SSV callback grants the
  unit). AdMob app id / ad unit ids from `.env` with Google's test ids as debug defaults; manifest
  `com.google.android.gms.ads.APPLICATION_ID` from build config.
- **Affiliate links**: section 5; hidden when no partner is enabled for the kind and destination.
- **Account deletion**: deleting the account removes purchases, bonus and sessions, but does not
  cancel a Google Play subscription. If `my_entitlements().source` is `subscription` and it
  auto-renews, tell the user to cancel in Google Play first (link above).

---

## 8. Data safety and privacy (worldwide)

Update the Play Console **Data safety** form and the privacy policy:

| Data type | Collected | Shared | Purpose | Notes |
|---|---|---|---|---|
| Financial info → **Purchase history** | yes | no | App functionality (unlock Pro) | purchase token, product, state, expiry, order id; linked to the account; deleted with it |
| Device or other IDs (**advertising ID**) | yes, by the AdMob SDK | yes, with Google for advertising | Advertising or marketing, Analytics, Fraud prevention | only when ads are shown and consent allows |
| App activity / app interactions, diagnostics | yes, by the AdMob SDK | yes, with Google | Advertising, Analytics | per Google's AdMob data disclosure |
| Approximate location | as already declared | | | AdMob may infer region from IP |

- **Contains ads: yes** (rewarded ads only, opt-in). App content → Ads declaration.
- Not directed at children: keep "Target audience" 13+ (18+ is simpler for ads) and don't mark ad
  requests child-directed.
- Consent: GDPR message for the EEA, UK and Switzerland, US state privacy message (section 4).
  Without consent in those regions AdMob serves limited / non-personalized ads or none.
- Privacy policy: name Google Play Billing (purchases), Google AdMob (ads, advertising ID,
  consent), and the affiliate partners (opening a partner link takes the user to their site; the
  partner sees the click and our affiliate id, nothing else from us).
- Deletion: `delete_user` removes purchases, promo grants, ad rewards, bonus units and plan
  sessions with the account. `play_pass_history` keeps, per Trip Pass token, only a SHA-256 hash
  of the token with its first-grant and refund times (no user id, no order id), so a pass can't be
  granted again by deleting the account and claiming it on a new one. Google Play keeps its own
  order records.

---

## 9. Test plan (license testers)

Run on an internal-testing build signed for `com.travelino.travelino`, with a license tester signed
in to Play and to the app. After each step check the app and, in the SQL editor,
`SELECT purchase_token, state, expires_at, acknowledged, consumed FROM play_purchases WHERE user_id = '<uid>'`
and `SELECT * FROM my_entitlements()` (set `request.jwt.claim.sub` or use `billing_entitlements('<uid>')`).

1. **RTDN wiring**: Play Console "Send test message" → `billing-rtdn` log `outcome: test`.
2. **Monthly subscription** with "Test instrument, always approves" → Pro at once,
   `acknowledged = true` (if it isn't, Google refunds within minutes). Renewals every 5 minutes
   arrive as RTDN type 2 and move `expires_at`; after 6 renewals it expires (type 13) → not Pro.
3. **Cancel** in Play → Subscriptions → state `canceled`, still Pro until expiry; **restore** before
   expiry → `active` again (type 7).
4. **Grace / hold**: switch the subscription's payment to "always declines" → `grace` (Pro, app
   shows "fix your payment") after ~5 min, then `on_hold` (not Pro) after ~10; switch back →
   recovered (type 1).
5. **Plan change** monthly → yearly → new token linked to the old one; the old row becomes
   `expired`, Pro continues on the new one.
6. **Refund**: Play Console → Order management → refund with "remove entitlement" → voided
   notification → `refunded`, Pro gone. A refund without removing entitlement keeps Pro (Google
   still entitles it).
7. **Trip Pass**: buy → Pro for 7 days, `consumed = true`; buy a second → expiry +7 days; refund
   one → the chain shrinks.
8. **Pending**: buy with "Slow test card, approves after a few minutes" → "pending", not Pro; after
   it approves → granted (via RTDN type 1 or the next app start). "Slow test card, declines" →
   never granted.
9. **Other account**: sign out, sign in as another user, restore → 409 `other_account`, no Pro.
10. **Quotas**: as a free user make 5 plans → 6th gets the upgrade sheet; watch a rewarded ad →
    `bonus = 1`, one more plan; after 3 ads the offer disappears. As Pro: 30 plans.
11. **AdMob**: Verify URL in the console → 200; with test ads, check `admob_rewards` gets one row
    per reward and duplicates don't add units.
12. **Out-of-app purchase**: Play Billing Lab → out-of-app purchase / resubscribe from the Play
    Store → credited after RTDN or on the next app start.
13. **Delete account** → all rows gone; the subscription keeps running in Play (expected).

---

## 10. Operations

```sql
-- Pro users right now, by source:
SELECT source, count(DISTINCT user_id) FROM public.user_entitlements GROUP BY source;
-- Purchases by state:
SELECT kind, state, count(*) FROM public.play_purchases GROUP BY kind, state ORDER BY 1, 2;
-- Purchases still owing an acknowledgement / consume (should be empty):
SELECT purchase_token, kind, state, updated_at FROM public.play_purchases
 WHERE (kind = 'subscription' AND NOT acknowledged AND state IN ('active', 'grace', 'canceled'))
    OR (kind = 'one_time' AND state = 'active' AND NOT consumed);
-- Rewarded ads today:
SELECT outcome, count(*) FROM public.admob_rewards
 WHERE day = (now() AT TIME ZONE 'UTC')::date GROUP BY outcome;
-- Plan sessions today vs the cap:
SELECT units, count(*) FROM public.api_usage_daily
 WHERE bucket = 'ai_plans' AND day = (now() AT TIME ZONE 'UTC')::date GROUP BY units ORDER BY units;
-- Cleanup (usage, bonus rows, ad rewards older than 31+ days, idle sessions; never purchases):
SELECT public.purge_api_usage(35);
```

Logs (one JSON line per request) hold the function, route, status, latency, outcome, product,
state, notification type and a 12-character hash of the purchase token: never tokens, user ids,
transaction ids or keys.

- **Rotate `PLAY_RTDN_TOKEN`**: set the new value, then update the push subscription endpoint
  (pushes with the old token get 401 and are retried until the endpoint matches).
- **Rotate the service account key**: create a new key, `tool/deploy_billing.sh --service-account
  new.json --skip-tests`, delete the old key in Google Cloud.
- A token stays bound to the account that verified it. If that account is deleted, a Trip Pass
  token claimed again counts from its first grant (no fresh days); a subscription token can move
  to the new account (the subscription is still paid for).
- A Trip Pass refunded before the app verified it (seen as `refundableQuantity` 0, or a voided
  notification) is recorded as `refunded` and grants nothing.
