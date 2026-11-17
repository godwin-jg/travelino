-- ============================================================
-- Travelino — Monetization: Pro, Trip Pass, rewarded ads, affiliates
-- ============================================================
-- Server side of the four revenue streams (docs/monetization.md):
--
--   Pro subscription and Trip Pass (Google Play Billing). The `billing` Edge
--   Function verifies every purchase with the Google Play Developer API and
--   records it in play_purchases; `billing-rtdn` keeps it current from
--   Real-time developer notifications. A token belongs to the user who first
--   verified it, for as long as the row exists. Pro is never decided on the
--   device: user_entitlements (a view) says who is Pro right now.
--
--   Tiers. api_quota_config gains per_user_daily_pro (NULL = same as the free
--   limit). consume_api_quota keeps its signature and its atomic
--   both-or-neither semantics; it now uses the Pro limit for Pro users and
--   adds today's bonus units (api_quota_bonus) to the user limit.
--
--   AI plan sessions. The api-proxy charges the `ai_plans` bucket once per
--   plan session through consume_ai_plan_quota: a heavy Gemini request
--   starts a session (1 unit) unless the user's current session had a
--   request in the last plan_session_minutes (5) and has fewer than
--   plan_session_max_requests (4) requests, in which case it joins it
--   (0 units). gemini_heavy still counts requests as the backstop.
--
--   Rewarded ads. The `admob-ssv` function verifies AdMob's signed callback
--   and calls admob_grant_reward: +ad_reward_units (1) of ad_reward_bucket
--   (ai_plans) per reward, at most ad_reward_daily_cap (3) units per user per
--   UTC day, deduplicated on AdMob's transaction_id.
--
--   Affiliate links. affiliate_partners holds the partner link templates.
--   Signed-in users read enabled rows; only the owner / service role write.
--   Every partner is seeded DISABLED.
--
-- Client access: my_entitlements(), my_quota_status() and the enabled
-- affiliate_partners rows. Every other table and function here is for the
-- service role (the Edge Functions) or the owner (SQL editor) only.
--
-- Settings (one row, takes effect on the next request):
--   UPDATE public.monetization_config SET trip_pass_days = 10;
--   UPDATE public.monetization_config SET ad_reward_daily_cap = 5;
-- Limits per tier:
--   UPDATE public.api_quota_config SET per_user_daily = 8, per_user_daily_pro = 40
--    WHERE bucket = 'ai_plans';
-- Free Pro for a tester or a promotion:
--   INSERT INTO public.pro_promo_grants (user_id, expires_at, note)
--   VALUES ('<uuid>', now() + interval '30 days', 'launch promo');
-- Enable an affiliate partner (after joining its programme):
--   UPDATE public.affiliate_partners SET affiliate_id = '<your id>', enabled = true
--    WHERE partner = 'Booking.com';
--
-- Account deletion: every per-user row here references the user (profiles
-- or auth.users) ON DELETE CASCADE, so delete_user (028) removes them with
-- the account. play_pass_history keeps only SHA-256 hashes of Trip Pass
-- tokens with grant / void times and no user id, so a pass can't be granted
-- again by deleting the account and claiming it on a new one. Deleting the
-- account does not cancel a Google Play subscription; the app tells the user
-- to cancel it in Google Play.
--
-- Idempotent: safe to re-run. Limits, settings and partner rows changed since
-- the first run are kept (the Pro limits and the new free gemini_heavy limit
-- are written only when per_user_daily_pro is first added).

-- ────────────────────────────────────────────────────────────
-- 1. Quota tiers and new buckets
-- ────────────────────────────────────────────────────────────
-- First apply only (the column doesn't exist yet): add per_user_daily_pro,
-- seed the Pro limits, and raise the free gemini_heavy limit from 034's 15 to
-- 20 (only if it is still 15: 5 free plan sessions x 4 requests). Global caps
-- stay as they are: they are the owner's bill ceiling.
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
     WHERE table_schema = 'public' AND table_name = 'api_quota_config'
       AND column_name = 'per_user_daily_pro'
  ) THEN
    ALTER TABLE public.api_quota_config
      ADD COLUMN per_user_daily_pro INT CHECK (per_user_daily_pro >= 0);

    EXECUTE $seed$
      UPDATE public.api_quota_config c
         SET per_user_daily_pro = v.pro
        FROM (VALUES ('gemini_heavy',        120),
                     ('gemini_light',        600),
                     ('places_nearby',       300),
                     ('places_details',      300),
                     ('places_autocomplete', 400),
                     ('place_photo',         600),
                     ('directions',          120),
                     ('distance_matrix',     900),
                     ('geocode',             180)) AS v(bucket, pro)
       WHERE c.bucket = v.bucket
    $seed$;

    UPDATE public.api_quota_config
       SET per_user_daily = 20
     WHERE bucket = 'gemini_heavy' AND per_user_daily = 15;
  END IF;
END;
$$;

COMMENT ON COLUMN public.api_quota_config.per_user_daily_pro IS
  'Per-user daily limit for Pro users; NULL = same as per_user_daily.';

-- ai_plans: plan sessions (consume_ai_plan_quota). billing_verify: Google Play
-- Developer API calls the billing function makes for one user (it protects
-- the app-wide Play API quota from a looping or hostile client).
INSERT INTO public.api_quota_config (bucket, per_user_daily, per_user_daily_pro, global_daily) VALUES
  ('ai_plans',          5,  30,   1000),
  ('billing_verify',   60,  60, 200000)
ON CONFLICT (bucket) DO NOTHING;

-- ────────────────────────────────────────────────────────────
-- 2. Settings
-- ────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.monetization_config (
  id                        BOOLEAN PRIMARY KEY DEFAULT true CHECK (id),
  -- Pro days per Trip Pass bought (a pass bought while one is running starts
  -- when the running one ends).
  trip_pass_days            INT  NOT NULL DEFAULT 7 CHECK (trip_pass_days BETWEEN 1 AND 366),
  -- Rewarded ads: the bucket a verified reward adds to, units per reward, and
  -- the most bonus units ads may add per user per UTC day.
  ad_reward_bucket          TEXT NOT NULL DEFAULT 'ai_plans'
                            REFERENCES public.api_quota_config(bucket) ON UPDATE CASCADE,
  ad_reward_units           INT  NOT NULL DEFAULT 1 CHECK (ad_reward_units BETWEEN 1 AND 100),
  ad_reward_daily_cap       INT  NOT NULL DEFAULT 3 CHECK (ad_reward_daily_cap BETWEEN 0 AND 1000),
  -- AI plan sessions (consume_ai_plan_quota).
  plan_session_minutes      INT  NOT NULL DEFAULT 5 CHECK (plan_session_minutes BETWEEN 1 AND 120),
  plan_session_max_requests INT  NOT NULL DEFAULT 4 CHECK (plan_session_max_requests BETWEEN 1 AND 100),
  -- An auto-renewing subscription stays Pro this long past its recorded
  -- expiry while no notification has said otherwise (renewal processing,
  -- Play's silent grace period, a late RTDN). 0 = cut off at expiry.
  subscription_grace_hours  INT  NOT NULL DEFAULT 24 CHECK (subscription_grace_hours BETWEEN 0 AND 168),
  updated_at                TIMESTAMPTZ NOT NULL DEFAULT now()
);

COMMENT ON TABLE public.monetization_config IS
  'Monetization settings (one row). Read by the monetization functions on every call; change with UPDATE.';

INSERT INTO public.monetization_config (id) VALUES (true) ON CONFLICT (id) DO NOTHING;

-- ────────────────────────────────────────────────────────────
-- 3. Tables
-- ────────────────────────────────────────────────────────────
-- Google Play purchases, one row per purchase token. Written only by the
-- billing RPCs below (billing / billing-rtdn functions).
--   state         active | grace | on_hold | paused | canceled | expired |
--                 refunded | pending. For a subscription it mirrors Google's
--                 subscriptionState (canceled = auto-renew off, still valid
--                 until expires_at); refunded = voided by Google (sticky).
--                 For a one-time product: active = purchased, pending,
--                 canceled, refunded.
--   expires_at    subscription: Google's expiryTime; Trip Pass: end of its
--                 Pro days, chained after the user's earlier passes.
--   quantity      Trip Pass units still owned (multi-quantity purchases,
--                 lowered by quantity-based partial refunds).
--   unit_days     trip_pass_days when the pass was granted.
--   granted_at    when the pass started counting (first verification).
--   checked_at    when this state was read from Google (an older read never
--                 overwrites a newer one).
--   raw           a small, PII-free subset of Google's response.
CREATE TABLE IF NOT EXISTS public.play_purchases (
  purchase_token        TEXT PRIMARY KEY CHECK (char_length(purchase_token) BETWEEN 1 AND 2048
                                                AND purchase_token ~ '^[A-Za-z0-9._:-]+$'),
  user_id               UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  product_id            TEXT NOT NULL CHECK (product_id ~ '^[A-Za-z0-9._-]{1,150}$'),
  base_plan_id          TEXT CHECK (char_length(base_plan_id) <= 150),
  kind                  TEXT NOT NULL CHECK (kind IN ('subscription', 'one_time')),
  state                 TEXT NOT NULL CHECK (state IN ('active', 'grace', 'on_hold', 'paused',
                                                       'canceled', 'expired', 'refunded', 'pending')),
  expires_at            TIMESTAMPTZ,
  auto_renewing         BOOLEAN NOT NULL DEFAULT false,
  acknowledged          BOOLEAN NOT NULL DEFAULT false,
  consumed              BOOLEAN NOT NULL DEFAULT false,
  order_id              TEXT CHECK (char_length(order_id) <= 200),
  linked_purchase_token TEXT CHECK (char_length(linked_purchase_token) <= 2048),
  quantity              INT  NOT NULL DEFAULT 1 CHECK (quantity BETWEEN 0 AND 1000),
  unit_days             INT  CHECK (unit_days BETWEEN 1 AND 366),
  granted_at            TIMESTAMPTZ,
  checked_at            TIMESTAMPTZ NOT NULL DEFAULT now(),
  raw                   JSONB NOT NULL DEFAULT '{}'::jsonb
                        CHECK (jsonb_typeof(raw) = 'object' AND octet_length(raw::text) <= 8192),
  created_at            TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at            TIMESTAMPTZ NOT NULL DEFAULT now()
);

COMMENT ON TABLE public.play_purchases IS
  'Google Play purchase ledger (one row per purchase token; a token belongs to one user). Written only by the billing RPCs.';

CREATE INDEX IF NOT EXISTS idx_play_purchases_user ON public.play_purchases(user_id, kind);

DROP TRIGGER IF EXISTS trg_play_purchases_updated_at ON public.play_purchases;
CREATE TRIGGER trg_play_purchases_updated_at
  BEFORE UPDATE ON public.play_purchases
  FOR EACH ROW EXECUTE FUNCTION public.update_updated_at();

-- Pro granted by hand (testers, support, promotions).
CREATE TABLE IF NOT EXISTS public.pro_promo_grants (
  id         BIGINT GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
  user_id    UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  starts_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  expires_at TIMESTAMPTZ NOT NULL,
  note       TEXT CHECK (char_length(note) <= 500),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT pro_promo_grants_period CHECK (expires_at > starts_at)
);

COMMENT ON TABLE public.pro_promo_grants IS
  'Pro granted by the owner (source promo): active while starts_at <= now() < expires_at.';

CREATE INDEX IF NOT EXISTS idx_pro_promo_grants_user ON public.pro_promo_grants(user_id);

-- Bonus units per user, UTC day and bucket, added to that day's user limit
-- by consume_api_quota (rewarded ads).
CREATE TABLE IF NOT EXISTS public.api_quota_bonus (
  user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  day     DATE NOT NULL,
  bucket  TEXT NOT NULL,
  units   INT  NOT NULL DEFAULT 0 CHECK (units >= 0),
  PRIMARY KEY (user_id, day, bucket)
);

COMMENT ON TABLE public.api_quota_bonus IS
  'Bonus units per user, UTC day and bucket (rewarded ads), added to the daily user limit. Written only by admob_grant_reward.';

CREATE INDEX IF NOT EXISTS idx_api_quota_bonus_day ON public.api_quota_bonus(day);

-- AdMob rewards seen, by AdMob's transaction_id (deduplication).
CREATE TABLE IF NOT EXISTS public.admob_rewards (
  transaction_id TEXT PRIMARY KEY CHECK (transaction_id ~ '^[A-Za-z0-9_-]{1,128}$'),
  user_id        UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  day            DATE NOT NULL,
  ad_unit        TEXT NOT NULL CHECK (char_length(ad_unit) BETWEEN 1 AND 100),
  reward_amount  INT,
  reward_item    TEXT CHECK (char_length(reward_item) <= 100),
  outcome        TEXT NOT NULL CHECK (outcome IN ('granted', 'capped')),
  units          INT  NOT NULL DEFAULT 0 CHECK (units >= 0),
  created_at     TIMESTAMPTZ NOT NULL DEFAULT now()
);

COMMENT ON TABLE public.admob_rewards IS
  'Rewarded-ad callbacks processed, keyed by AdMob transaction_id so a retried or replayed callback grants once.';

CREATE INDEX IF NOT EXISTS idx_admob_rewards_user_day ON public.admob_rewards(user_id, day);
CREATE INDEX IF NOT EXISTS idx_admob_rewards_created ON public.admob_rewards(created_at);

-- Each user's current AI plan session (one row per user, reused).
CREATE TABLE IF NOT EXISTS public.ai_plan_sessions (
  user_id         UUID PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  session_id      UUID NOT NULL DEFAULT gen_random_uuid(),
  started_at      TIMESTAMPTZ,
  last_request_at TIMESTAMPTZ,
  requests        INT  NOT NULL DEFAULT 0 CHECK (requests >= 0)
);

COMMENT ON TABLE public.ai_plan_sessions IS
  'Current AI plan session per user (consume_ai_plan_quota). requests = 0 means no open session.';

-- Every Trip Pass token ever seen, by SHA-256 of the token and with no user
-- id, so it outlives account deletion (which removes the play_purchases row):
--   granted_at, unit_days  when the pass first started counting. A token
--                          claimed again later (after its account was
--                          deleted) keeps counting from then: no fresh days.
--   voided_at              Google voided (refunded) it, even before any
--                          account verified it: it never grants.
CREATE TABLE IF NOT EXISTS public.play_pass_history (
  token_hash TEXT PRIMARY KEY CHECK (token_hash ~ '^[0-9a-f]{64}$'),
  granted_at TIMESTAMPTZ,
  unit_days  INT CHECK (unit_days BETWEEN 1 AND 366),
  voided_at  TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

COMMENT ON TABLE public.play_pass_history IS
  'Trip Pass tokens ever seen (SHA-256, no user id): a pass grants once per token, a voided one never.';

-- Affiliate booking partners. url_template placeholders (the app fills them
-- in, URL-encoded): {query} {lat} {lng} {checkin} {checkout} {adults} {aid}
-- ({aid} = affiliate_id). countries: ISO 3166-1 alpha-2 codes of the
-- destination where the partner is offered; NULL = everywhere.
CREATE TABLE IF NOT EXISTS public.affiliate_partners (
  partner      TEXT PRIMARY KEY CHECK (char_length(partner) BETWEEN 1 AND 60),
  enabled      BOOLEAN NOT NULL DEFAULT false,
  kinds        TEXT[]  NOT NULL CHECK (cardinality(kinds) >= 1
                                       AND kinds <@ ARRAY['stay', 'activity']::TEXT[]),
  url_template TEXT    NOT NULL CHECK (char_length(url_template) <= 2000
                                       AND url_template ~ '^https://[^[:space:]]+$'
                                       AND url_template !~ '\{(?!(query|lat|lng|checkin|checkout|adults|aid)\})'),
  affiliate_id TEXT    CHECK (char_length(affiliate_id) <= 200),
  countries    TEXT[]  CHECK (countries IS NULL
                              OR (cardinality(countries) >= 1
                                  AND array_to_string(countries, ',', '?') ~ '^[A-Z]{2}(,[A-Z]{2})*$')),
  priority     INT     NOT NULL DEFAULT 100,
  disclosure   TEXT    NOT NULL DEFAULT 'We may earn a commission if you book through this link.'
                       CHECK (char_length(disclosure) BETWEEN 1 AND 300),
  notes        TEXT    CHECK (char_length(notes) <= 1000),
  updated_at   TIMESTAMPTZ NOT NULL DEFAULT now()
);

COMMENT ON TABLE public.affiliate_partners IS
  'Affiliate booking links. Signed-in users read enabled rows (lowest priority first); the owner edits. Seeded disabled.';

DROP TRIGGER IF EXISTS trg_affiliate_partners_updated_at ON public.affiliate_partners;
CREATE TRIGGER trg_affiliate_partners_updated_at
  BEFORE UPDATE ON public.affiliate_partners
  FOR EACH ROW EXECUTE FUNCTION public.update_updated_at();

-- Seeded once, DISABLED. Verify each template in the partner's own link
-- builder before enabling: parameter names change and are programme specific.
INSERT INTO public.affiliate_partners
  (partner, kinds, url_template, countries, priority, disclosure, notes) VALUES
  ('Booking.com', ARRAY['stay'],
   'https://www.booking.com/searchresults.html?ss={query}&checkin={checkin}&checkout={checkout}&group_adults={adults}&no_rooms=1&aid={aid}',
   NULL, 10, 'We may earn a commission if you book through this link.',
   'Verify the link format in the partner''s link builder. Booking.com Affiliate Partner Programme; aid = your affiliate ID.'),
  ('Expedia', ARRAY['stay'],
   'https://www.expedia.com/Hotel-Search?destination={query}&startDate={checkin}&endDate={checkout}&adults={adults}&affcid={aid}',
   NULL, 20, 'We may earn a commission if you book through this link.',
   'Verify the link format in the partner''s link builder. Expedia Group Affiliate Program; replace the tracking parameter with the one its link builder generates.'),
  ('GetYourGuide', ARRAY['activity'],
   'https://www.getyourguide.com/s/?q={query}&partner_id={aid}',
   NULL, 10, 'We may earn a commission if you book through this link.',
   'Verify the link format in the partner''s link builder. GetYourGuide Partner Program; partner_id = your partner ID.'),
  ('Viator', ARRAY['activity'],
   'https://www.viator.com/searchResults/all?text={query}&pid={aid}&mcid=42383&medium=link',
   NULL, 20, 'We may earn a commission if you book through this link.',
   'Verify the link format in the partner''s link builder. Viator Partner Program; pid = your partner ID, keep mcid/medium as its link builder gives them.'),
  ('Agoda', ARRAY['stay'],
   'https://www.agoda.com/search?q={query}&checkIn={checkin}&checkOut={checkout}&adults={adults}&rooms=1&cid={aid}',
   ARRAY['AU','BD','BN','BT','CN','FJ','HK','ID','IN','JP','KH','KR','LA','LK','MM','MN','MO','MV',
         'MY','NP','NZ','PG','PH','PK','SG','TH','TL','TW','VN'],
   15, 'We may earn a commission if you book through this link.',
   'Verify the link format in the partner''s link builder. Agoda Partners; cid = your site ID. Offered for Asia-Pacific destinations.'),
  ('Klook', ARRAY['activity'],
   'https://www.klook.com/search/result/?query={query}&aid={aid}',
   ARRAY['AU','BD','BN','BT','CN','FJ','HK','ID','IN','JP','KH','KR','LA','LK','MM','MN','MO','MV',
         'MY','NP','NZ','PG','PH','PK','SG','TH','TL','TW','VN'],
   15, 'We may earn a commission if you book through this link.',
   'Verify the link format in the partner''s link builder. Klook Affiliate Program; aid = your affiliate ID. Offered for Asia-Pacific destinations.')
ON CONFLICT (partner) DO NOTHING;

-- ────────────────────────────────────────────────────────────
-- 4. RLS and privileges
-- ────────────────────────────────────────────────────────────
ALTER TABLE public.monetization_config ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.play_purchases      ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.pro_promo_grants    ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.api_quota_bonus     ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.admob_rewards       ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.ai_plan_sessions    ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.play_pass_history   ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.affiliate_partners  ENABLE ROW LEVEL SECURITY;

-- Drop every policy (including hand-made ones), then add the one we want.
DO $$
DECLARE
  p RECORD;
BEGIN
  FOR p IN
    SELECT tablename, policyname FROM pg_policies
     WHERE schemaname = 'public'
       AND tablename IN ('monetization_config', 'play_purchases', 'pro_promo_grants',
                         'api_quota_bonus', 'admob_rewards', 'ai_plan_sessions',
                         'play_pass_history', 'affiliate_partners')
  LOOP
    EXECUTE format('DROP POLICY %I ON public.%I', p.policyname, p.tablename);
  END LOOP;
END;
$$;

CREATE POLICY affiliate_partners_read_enabled ON public.affiliate_partners
  FOR SELECT TO authenticated USING (enabled);

-- Supabase's default privileges grant every new table to anon, authenticated
-- and service_role; REVOKE ALL also clears column grants.
REVOKE ALL ON TABLE public.monetization_config FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON TABLE public.play_purchases      FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON TABLE public.pro_promo_grants    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON TABLE public.api_quota_bonus     FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON TABLE public.admob_rewards       FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON TABLE public.ai_plan_sessions    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON TABLE public.play_pass_history   FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON TABLE public.affiliate_partners  FROM PUBLIC, anon, authenticated, service_role;

GRANT SELECT ON TABLE public.affiliate_partners TO authenticated;

-- The service role (Edge Functions) writes only through the RPCs below; it
-- may read everything for monitoring, and edit partners and promo grants.
GRANT SELECT ON TABLE public.monetization_config, public.play_purchases, public.api_quota_bonus,
                      public.admob_rewards, public.ai_plan_sessions, public.play_pass_history
  TO service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.affiliate_partners, public.pro_promo_grants
  TO service_role;

-- ────────────────────────────────────────────────────────────
-- 5. Entitlements
-- ────────────────────────────────────────────────────────────
-- Pro entitlements in force right now, one row per source:
--   subscription  state active / grace / canceled and expires_at in the
--                 future; an auto-renewing active / grace one also within
--                 subscription_grace_hours after expires_at.
--   trip_pass     a granted, active pass whose (chained) end is in the future.
--   promo         a pro_promo_grants row covering now.
CREATE OR REPLACE VIEW public.user_entitlements AS
SELECT p.user_id,
       'pro'::TEXT          AS entitlement,
       'subscription'::TEXT AS source,
       p.expires_at,
       p.auto_renewing,
       p.product_id,
       p.base_plan_id,
       p.state
  FROM public.play_purchases p
 WHERE p.kind = 'subscription'
   AND p.expires_at IS NOT NULL
   AND (   (p.state IN ('active', 'grace', 'canceled') AND p.expires_at > now())
        OR (p.state IN ('active', 'grace') AND p.auto_renewing
            AND p.expires_at + make_interval(hours => COALESCE(
                  (SELECT c.subscription_grace_hours FROM public.monetization_config c WHERE c.id), 24))
                > now()))
UNION ALL
SELECT p.user_id, 'pro', 'trip_pass', p.expires_at, false, p.product_id, NULL, p.state
  FROM public.play_purchases p
 WHERE p.kind = 'one_time'
   AND p.state = 'active'
   AND p.granted_at IS NOT NULL
   AND p.quantity > 0
   AND p.expires_at > now()
UNION ALL
SELECT g.user_id, 'pro', 'promo', g.expires_at, false, NULL, NULL, 'active'
  FROM public.pro_promo_grants g
 WHERE g.starts_at <= now() AND g.expires_at > now();

COMMENT ON VIEW public.user_entitlements IS
  'Pro entitlements in force now (subscription, trip_pass, promo). Server only; clients call my_entitlements().';

-- Runs with the caller's rights where supported (Postgres 15+): only the
-- definer functions below and the service role can read the tables anyway.
DO $$
BEGIN
  IF current_setting('server_version_num')::INT >= 150000 THEN
    EXECUTE 'ALTER VIEW public.user_entitlements SET (security_invoker = true)';
  END IF;
END;
$$;

REVOKE ALL ON TABLE public.user_entitlements FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.user_entitlements TO service_role;

-- Is p_user_id Pro right now? (consume_api_quota, my_quota_status.)
CREATE OR REPLACE FUNCTION public.user_is_pro(p_user_id UUID)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT EXISTS (SELECT 1 FROM public.user_entitlements e WHERE e.user_id = p_user_id);
$$;

REVOKE ALL ON FUNCTION public.user_is_pro(UUID) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.user_is_pro(UUID) TO service_role;

-- One row describing p_user_id's Pro status (the shape my_entitlements()
-- returns and the billing function answers with):
--   is_pro              Pro right now
--   source              'subscription' | 'trip_pass' | 'promo' (NULL when not Pro):
--                       an auto-renewing subscription first, else the
--                       entitlement that lasts longest
--   expires_at          when that entitlement ends (a renewing subscription
--                       renews then; may be slightly past during renewal)
--   auto_renewing       that entitlement renews by itself (NULL when not Pro)
--   product_id          Play product of that entitlement (NULL for promo)
--   base_plan_id        subscription base plan, e.g. 'monthly' / 'yearly'
--   subscription_state  state of the user's most relevant subscription even
--                       when it grants nothing ('on_hold', 'paused', ...), so
--                       the app can say "fix your payment in Google Play";
--                       NULL if they never subscribed
CREATE OR REPLACE FUNCTION public.billing_entitlements(p_user_id UUID)
RETURNS TABLE (
  is_pro             BOOLEAN,
  source             TEXT,
  expires_at         TIMESTAMPTZ,
  auto_renewing      BOOLEAN,
  product_id         TEXT,
  base_plan_id       TEXT,
  subscription_state TEXT
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT b.source IS NOT NULL,
         b.source,
         b.expires_at,
         b.auto_renewing,
         b.product_id,
         b.base_plan_id,
         (SELECT p.state
            FROM public.play_purchases p
           WHERE p.user_id = p_user_id AND p.kind = 'subscription'
           ORDER BY (p.state IN ('active', 'grace', 'canceled') AND p.expires_at > now()) DESC NULLS LAST,
                    (p.state NOT IN ('expired', 'refunded')) DESC,
                    p.updated_at DESC
           LIMIT 1)
    FROM (SELECT 1) AS one
    LEFT JOIN LATERAL (
      SELECT e.source, e.expires_at, e.auto_renewing, e.product_id, e.base_plan_id
        FROM public.user_entitlements e
       WHERE e.user_id = p_user_id
       ORDER BY (e.source = 'subscription' AND e.auto_renewing) DESC, e.expires_at DESC
       LIMIT 1
    ) AS b ON true;
$$;

REVOKE ALL ON FUNCTION public.billing_entitlements(UUID) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.billing_entitlements(UUID) TO service_role;

-- The caller's Pro status (paywall, profile, entitlement provider).
CREATE OR REPLACE FUNCTION public.my_entitlements()
RETURNS TABLE (
  is_pro             BOOLEAN,
  source             TEXT,
  expires_at         TIMESTAMPTZ,
  auto_renewing      BOOLEAN,
  product_id         TEXT,
  base_plan_id       TEXT,
  subscription_state TEXT
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid UUID := auth.uid();
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not_authenticated' USING ERRCODE = '42501';
  END IF;
  RETURN QUERY SELECT * FROM public.billing_entitlements(v_uid);
END;
$$;

REVOKE ALL ON FUNCTION public.my_entitlements() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.my_entitlements() TO authenticated;

-- ────────────────────────────────────────────────────────────
-- 6. consume_api_quota: tiers and bonus units (replaces 034's)
-- ────────────────────────────────────────────────────────────
-- Bonus units p_user_id has in p_bucket on p_day: its own api_quota_bonus row,
-- and for gemini_heavy also plan_session_max_requests per bonus ai_plans unit
-- (a bonus plan session must be usable even when the user's plan sessions
-- already used up the free gemini_heavy backstop).
CREATE OR REPLACE FUNCTION public.quota_bonus_units(p_user_id UUID, p_bucket TEXT, p_day DATE)
RETURNS INT
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = ''
AS $$
  SELECT LEAST(
           COALESCE((SELECT b.units FROM public.api_quota_bonus b
                      WHERE b.user_id = p_user_id AND b.day = p_day AND b.bucket = p_bucket), 0)::BIGINT
           + CASE WHEN p_bucket = 'gemini_heavy' THEN
               COALESCE((SELECT b.units FROM public.api_quota_bonus b
                          WHERE b.user_id = p_user_id AND b.day = p_day AND b.bucket = 'ai_plans'), 0)::BIGINT
               * COALESCE((SELECT c.plan_session_max_requests FROM public.monetization_config c
                            WHERE c.id), 4)
             ELSE 0 END,
           2147483647)::INT;
$$;

REVOKE ALL ON FUNCTION public.quota_bonus_units(UUID, TEXT, DATE)
  FROM PUBLIC, anon, authenticated, service_role;

-- Same rules, arguments and returned row as 034 (see its comments), with one
-- change: the user limit is per_user_daily_pro when the bucket has one and
-- the user is Pro right now (user_is_pro), else per_user_daily, plus the
-- user's bonus units for that bucket on p_day (quota_bonus_units). A user who
-- becomes Pro mid-day gets the Pro limit at once (today's usage is kept); one
-- whose Pro ends is held to the free limit again (already over it = refused,
-- scope 'user').
CREATE OR REPLACE FUNCTION public.consume_api_quota_on_day(
  p_user_id UUID,
  p_bucket  TEXT,
  p_units   INT,
  p_day     DATE
)
RETURNS TABLE (
  allowed      BOOLEAN,
  scope        TEXT,
  user_used    INT,
  user_limit   INT,
  global_used  INT,
  global_limit INT,
  resets_at    TIMESTAMPTZ
)
LANGUAGE plpgsql
VOLATILE
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  v_free_limit   INT;
  v_pro_limit    INT;
  v_user_limit   INT;
  v_global_limit INT;
  v_enabled      BOOLEAN;
  v_bonus        INT;
  v_user         INT;
  v_global       INT;
  v_refund       INT;
BEGIN
  IF p_user_id IS NULL OR p_bucket IS NULL OR p_units IS NULL OR p_day IS NULL THEN
    RAISE EXCEPTION 'consume_api_quota: arguments must not be null'
      USING ERRCODE = '22004';
  END IF;

  resets_at := ((p_day + 1)::timestamp AT TIME ZONE 'UTC');

  SELECT c.per_user_daily, c.per_user_daily_pro, c.global_daily, c.enabled
    INTO v_free_limit, v_pro_limit, v_global_limit, v_enabled
    FROM public.api_quota_config c
   WHERE c.bucket = p_bucket;

  IF NOT FOUND THEN
    allowed := false; scope := 'global';
    user_used := 0; user_limit := 0; global_used := 0; global_limit := 0;
    RETURN NEXT;
    RETURN;
  END IF;

  -- The user's limit: tier, plus today's bonus units.
  v_user_limit := v_free_limit;
  IF v_pro_limit IS NOT NULL AND public.user_is_pro(p_user_id) THEN
    v_user_limit := v_pro_limit;
  END IF;
  v_bonus := public.quota_bonus_units(p_user_id, p_bucket, p_day);
  v_user_limit := LEAST(v_user_limit::BIGINT + COALESCE(v_bonus, 0), 2147483647)::INT;

  user_limit := v_user_limit;
  global_limit := v_global_limit;

  -- ── refund ──
  IF p_units < 0 THEN
    SELECT u.units INTO v_user
      FROM public.api_usage_daily u
     WHERE u.user_id = p_user_id AND u.day = p_day AND u.bucket = p_bucket
       FOR UPDATE;
    v_refund := LEAST(-(p_units::BIGINT), COALESCE(v_user, 0))::INT;

    IF v_refund > 0 THEN
      UPDATE public.api_usage_daily u
         SET units = u.units - v_refund
       WHERE u.user_id = p_user_id AND u.day = p_day AND u.bucket = p_bucket
      RETURNING u.units INTO v_user;

      UPDATE public.api_usage_global_daily g
         SET units = GREATEST(g.units - v_refund, 0)
       WHERE g.day = p_day AND g.bucket = p_bucket
      RETURNING g.units INTO v_global;
    ELSE
      SELECT g.units INTO v_global
        FROM public.api_usage_global_daily g
       WHERE g.day = p_day AND g.bucket = p_bucket;
    END IF;

    allowed := true; scope := NULL;
    user_used := COALESCE(v_user, 0);
    global_used := COALESCE(v_global, 0);
    RETURN NEXT;
    RETURN;
  END IF;

  -- ── kill switch, or a zero-unit check: read only ──
  IF NOT v_enabled OR p_units = 0 THEN
    SELECT u.units INTO v_user
      FROM public.api_usage_daily u
     WHERE u.user_id = p_user_id AND u.day = p_day AND u.bucket = p_bucket;
    SELECT g.units INTO v_global
      FROM public.api_usage_global_daily g
     WHERE g.day = p_day AND g.bucket = p_bucket;
    user_used := COALESCE(v_user, 0);
    global_used := COALESCE(v_global, 0);

    IF NOT v_enabled OR global_used > v_global_limit THEN
      allowed := false; scope := 'global';
    ELSIF user_used > v_user_limit THEN
      allowed := false; scope := 'user';
    ELSE
      allowed := true; scope := NULL;
    END IF;
    RETURN NEXT;
    RETURN;
  END IF;

  -- ── spend: user row first ──
  SELECT u.units INTO v_user
    FROM public.api_usage_daily u
   WHERE u.user_id = p_user_id AND u.day = p_day AND u.bucket = p_bucket
     FOR UPDATE;

  IF NOT FOUND THEN
    BEGIN
      INSERT INTO public.api_usage_daily (user_id, day, bucket, units)
      SELECT p_user_id, p_day, p_bucket, 0
       WHERE EXISTS (SELECT 1 FROM auth.users au WHERE au.id = p_user_id)
      ON CONFLICT (user_id, day, bucket) DO NOTHING;
    EXCEPTION WHEN foreign_key_violation THEN
      NULL;
    END;

    SELECT u.units INTO v_user
      FROM public.api_usage_daily u
     WHERE u.user_id = p_user_id AND u.day = p_day AND u.bucket = p_bucket
       FOR UPDATE;
  END IF;

  IF NOT FOUND OR v_user::BIGINT + p_units > v_user_limit THEN
    SELECT g.units INTO v_global
      FROM public.api_usage_global_daily g
     WHERE g.day = p_day AND g.bucket = p_bucket;
    allowed := false; scope := 'user';
    user_used := COALESCE(v_user, 0);
    global_used := COALESCE(v_global, 0);
    RETURN NEXT;
    RETURN;
  END IF;

  -- ── then the bucket's global row ──
  SELECT g.units INTO v_global
    FROM public.api_usage_global_daily g
   WHERE g.day = p_day AND g.bucket = p_bucket
     FOR UPDATE;

  IF NOT FOUND THEN
    INSERT INTO public.api_usage_global_daily (day, bucket, units)
    VALUES (p_day, p_bucket, 0)
    ON CONFLICT (day, bucket) DO NOTHING;

    SELECT g.units INTO v_global
      FROM public.api_usage_global_daily g
     WHERE g.day = p_day AND g.bucket = p_bucket
       FOR UPDATE;
  END IF;

  IF NOT FOUND OR v_global::BIGINT + p_units > v_global_limit THEN
    allowed := false; scope := 'global';
    user_used := v_user;
    global_used := COALESCE(v_global, 0);
    RETURN NEXT;
    RETURN;
  END IF;

  -- ── both fit: spend on both ──
  UPDATE public.api_usage_daily u
     SET units = u.units + p_units
   WHERE u.user_id = p_user_id AND u.day = p_day AND u.bucket = p_bucket
  RETURNING u.units INTO v_user;

  UPDATE public.api_usage_global_daily g
     SET units = g.units + p_units
   WHERE g.day = p_day AND g.bucket = p_bucket
  RETURNING g.units INTO v_global;

  allowed := true; scope := NULL;
  user_used := v_user;
  global_used := v_global;
  RETURN NEXT;
END;
$$;

REVOKE ALL ON FUNCTION public.consume_api_quota_on_day(UUID, TEXT, INT, DATE)
  FROM PUBLIC, anon, authenticated, service_role;

-- Unchanged wrapper (034): today's UTC day.
CREATE OR REPLACE FUNCTION public.consume_api_quota(
  p_user_id UUID,
  p_bucket  TEXT,
  p_units   INT
)
RETURNS TABLE (
  allowed      BOOLEAN,
  scope        TEXT,
  user_used    INT,
  user_limit   INT,
  global_used  INT,
  global_limit INT,
  resets_at    TIMESTAMPTZ
)
LANGUAGE sql
VOLATILE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT q.allowed, q.scope, q.user_used, q.user_limit,
         q.global_used, q.global_limit, q.resets_at
    FROM public.consume_api_quota_on_day(
           p_user_id, p_bucket, p_units,
           (now() AT TIME ZONE 'UTC')::date) AS q;
$$;

REVOKE ALL ON FUNCTION public.consume_api_quota(UUID, TEXT, INT)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.consume_api_quota(UUID, TEXT, INT) TO service_role;

-- ────────────────────────────────────────────────────────────
-- 7. Quota status for the app
-- ────────────────────────────────────────────────────────────
-- One row per bucket for p_user_id on p_day:
--   used        units spent (ai_plans: plan sessions started)
--   limit       daily limit for the user's tier now, before bonus
--   bonus       bonus units that day (rewarded ads; gemini_heavy also gets
--               plan_session_max_requests per bonus ai_plans unit)
--   remaining   max(limit + bonus - used, 0)
--   resets_at   next 00:00 UTC
--   tier        'pro' | 'free'
--   free_limit, pro_limit   both tiers' limits (paywall comparison)
--   bonus_cap   most bonus units ads may add per day (ad bucket only, else 0)
--   enabled     false while the bucket's kill switch is on
CREATE OR REPLACE FUNCTION public.quota_status_on_day(p_user_id UUID, p_day DATE)
RETURNS TABLE (
  bucket     TEXT,
  used       INT,
  "limit"    INT,
  bonus      INT,
  remaining  INT,
  resets_at  TIMESTAMPTZ,
  tier       TEXT,
  free_limit INT,
  pro_limit  INT,
  bonus_cap  INT,
  enabled    BOOLEAN
)
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = ''
AS $$
  WITH t AS (SELECT public.user_is_pro(p_user_id) AS pro),
       cfg AS (SELECT c.ad_reward_bucket, c.ad_reward_daily_cap
                 FROM public.monetization_config c WHERE c.id)
  SELECT q.bucket,
         COALESCE(u.units, 0),
         lim.v,
         lim.bonus,
         GREATEST(lim.v::BIGINT + lim.bonus - COALESCE(u.units, 0), 0)::INT,
         ((p_day + 1)::timestamp AT TIME ZONE 'UTC'),
         CASE WHEN t.pro THEN 'pro' ELSE 'free' END,
         q.per_user_daily,
         COALESCE(q.per_user_daily_pro, q.per_user_daily),
         CASE WHEN q.bucket = (SELECT cfg.ad_reward_bucket FROM cfg)
              THEN COALESCE((SELECT cfg.ad_reward_daily_cap FROM cfg), 0) ELSE 0 END,
         q.enabled
    FROM public.api_quota_config q
   CROSS JOIN t
   CROSS JOIN LATERAL (
     SELECT CASE WHEN t.pro THEN COALESCE(q.per_user_daily_pro, q.per_user_daily)
                 ELSE q.per_user_daily END AS v,
            public.quota_bonus_units(p_user_id, q.bucket, p_day) AS bonus
   ) AS lim
    LEFT JOIN public.api_usage_daily u
      ON u.user_id = p_user_id AND u.day = p_day AND u.bucket = q.bucket
   ORDER BY q.bucket;
$$;

REVOKE ALL ON FUNCTION public.quota_status_on_day(UUID, DATE)
  FROM PUBLIC, anon, authenticated, service_role;

-- The caller's quotas today (paywall, "plans left today").
CREATE OR REPLACE FUNCTION public.my_quota_status()
RETURNS TABLE (
  bucket     TEXT,
  used       INT,
  "limit"    INT,
  bonus      INT,
  remaining  INT,
  resets_at  TIMESTAMPTZ,
  tier       TEXT,
  free_limit INT,
  pro_limit  INT,
  bonus_cap  INT,
  enabled    BOOLEAN
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid UUID := auth.uid();
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not_authenticated' USING ERRCODE = '42501';
  END IF;
  RETURN QUERY
    SELECT * FROM public.quota_status_on_day(v_uid, (now() AT TIME ZONE 'UTC')::date);
END;
$$;

REVOKE ALL ON FUNCTION public.my_quota_status() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.my_quota_status() TO authenticated;

-- ────────────────────────────────────────────────────────────
-- 8. AI plan sessions (api-proxy, heavy Gemini routes)
-- ────────────────────────────────────────────────────────────
-- consume_ai_plan_quota_at: the session logic at an explicit time (the RPC
-- passes now(); tests pass other times). Returns one row:
--   allowed, scope     as consume_api_quota for the ai_plans bucket
--   used, limit        the user's ai_plans counter and limit (with bonus)
--   resets_at          next 00:00 UTC
--   units              1 = this request started a session, 0 = joined one
--                      (or was refused)
--   session_id         the session it belongs to (NULL when refused)
-- The user's session row is created if missing and locked first, so one
-- user's concurrent requests serialize: no two of them can both start a
-- session for a single remaining unit, and joins never exceed the request
-- cap. A join is a zero-unit check: refused while the kill switch is on or
-- the user is already over their limit (e.g. their Pro just ended).
CREATE OR REPLACE FUNCTION public.consume_ai_plan_quota_at(p_user_id UUID, p_now TIMESTAMPTZ)
RETURNS TABLE (
  allowed    BOOLEAN,
  scope      TEXT,
  used       INT,
  "limit"    INT,
  resets_at  TIMESTAMPTZ,
  units      INT,
  session_id UUID
)
LANGUAGE plpgsql
VOLATILE
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  v_minutes INT;
  v_max     INT;
  v_day     DATE;
  v_s       RECORD;
  v_q       RECORD;
  v_sid     UUID;
BEGIN
  IF p_user_id IS NULL OR p_now IS NULL THEN
    RAISE EXCEPTION 'consume_ai_plan_quota: arguments must not be null'
      USING ERRCODE = '22004';
  END IF;
  v_day := (p_now AT TIME ZONE 'UTC')::date;

  SELECT c.plan_session_minutes, c.plan_session_max_requests
    INTO v_minutes, v_max
    FROM public.monetization_config c
   WHERE c.id;
  v_minutes := COALESCE(v_minutes, 5);
  v_max := COALESCE(v_max, 4);

  BEGIN
    INSERT INTO public.ai_plan_sessions (user_id)
    SELECT p_user_id
     WHERE EXISTS (SELECT 1 FROM auth.users au WHERE au.id = p_user_id)
    ON CONFLICT (user_id) DO NOTHING;
  EXCEPTION WHEN foreign_key_violation THEN
    NULL;
  END;

  SELECT s.session_id AS sid, s.started_at, s.last_request_at, s.requests
    INTO v_s
    FROM public.ai_plan_sessions s
   WHERE s.user_id = p_user_id
     FOR UPDATE;

  IF NOT FOUND THEN
    -- Unknown user (account deleted while its token is still valid).
    SELECT * INTO v_q FROM public.consume_api_quota_on_day(p_user_id, 'ai_plans', 0, v_day);
    allowed := false; scope := 'user';
    used := 0; "limit" := COALESCE(v_q.user_limit, 0); resets_at := v_q.resets_at;
    units := 0; session_id := NULL;
    RETURN NEXT;
    RETURN;
  END IF;

  IF v_s.requests > 0 AND v_s.requests < v_max
     AND v_s.last_request_at IS NOT NULL
     AND v_s.last_request_at > p_now - make_interval(mins => v_minutes)
     AND v_s.last_request_at <= p_now + interval '1 minute' THEN
    -- ── join the open session: no unit ──
    SELECT * INTO v_q FROM public.consume_api_quota_on_day(p_user_id, 'ai_plans', 0, v_day);
    IF v_q.allowed THEN
      UPDATE public.ai_plan_sessions s
         SET requests = s.requests + 1,
             last_request_at = GREATEST(s.last_request_at, p_now)
       WHERE s.user_id = p_user_id;
      v_sid := v_s.sid;
    END IF;
    allowed := v_q.allowed; scope := v_q.scope;
    used := v_q.user_used; "limit" := v_q.user_limit; resets_at := v_q.resets_at;
    units := 0;
    session_id := CASE WHEN v_q.allowed THEN v_sid END;
    RETURN NEXT;
    RETURN;
  END IF;

  -- ── start a session: one unit ──
  SELECT * INTO v_q FROM public.consume_api_quota_on_day(p_user_id, 'ai_plans', 1, v_day);
  IF v_q.allowed THEN
    v_sid := gen_random_uuid();
    UPDATE public.ai_plan_sessions s
       SET session_id = v_sid,
           started_at = p_now,
           last_request_at = p_now,
           requests = 1
     WHERE s.user_id = p_user_id;
  END IF;
  allowed := v_q.allowed; scope := v_q.scope;
  used := v_q.user_used; "limit" := v_q.user_limit; resets_at := v_q.resets_at;
  units := CASE WHEN v_q.allowed THEN 1 ELSE 0 END;
  session_id := CASE WHEN v_q.allowed THEN v_sid END;
  RETURN NEXT;
END;
$$;

REVOKE ALL ON FUNCTION public.consume_ai_plan_quota_at(UUID, TIMESTAMPTZ)
  FROM PUBLIC, anon, authenticated, service_role;

-- The RPC the api-proxy calls before charging gemini_heavy.
CREATE OR REPLACE FUNCTION public.consume_ai_plan_quota(p_user_id UUID)
RETURNS TABLE (
  allowed    BOOLEAN,
  scope      TEXT,
  used       INT,
  "limit"    INT,
  resets_at  TIMESTAMPTZ,
  units      INT,
  session_id UUID
)
LANGUAGE sql
VOLATILE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT q.allowed, q.scope, q.used, q."limit", q.resets_at, q.units, q.session_id
    FROM public.consume_ai_plan_quota_at(p_user_id, now()) AS q;
$$;

REVOKE ALL ON FUNCTION public.consume_ai_plan_quota(UUID) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.consume_ai_plan_quota(UUID) TO service_role;

-- Undoes a session start whose request never produced a plan (gemini_heavy
-- refused it, or Gemini failed with a 5xx / connection error): when
-- p_session_id is still the user's session and nothing has joined it, the
-- session is closed and its unit refunded on the day it was charged. Returns
-- true when it refunded. A session someone joined is kept (it served them).
CREATE OR REPLACE FUNCTION public.refund_ai_plan_quota(p_user_id UUID, p_session_id UUID)
RETURNS BOOLEAN
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_s RECORD;
BEGIN
  IF p_user_id IS NULL OR p_session_id IS NULL THEN
    RETURN false;
  END IF;

  SELECT s.session_id AS sid, s.started_at, s.requests
    INTO v_s
    FROM public.ai_plan_sessions s
   WHERE s.user_id = p_user_id
     FOR UPDATE;

  IF NOT FOUND OR v_s.sid <> p_session_id OR v_s.requests <> 1 OR v_s.started_at IS NULL THEN
    RETURN false;
  END IF;

  UPDATE public.ai_plan_sessions s
     SET session_id = gen_random_uuid(),
         started_at = NULL,
         last_request_at = NULL,
         requests = 0
   WHERE s.user_id = p_user_id;

  PERFORM public.consume_api_quota_on_day(
    p_user_id, 'ai_plans', -1, (v_s.started_at AT TIME ZONE 'UTC')::date);
  RETURN true;
END;
$$;

REVOKE ALL ON FUNCTION public.refund_ai_plan_quota(UUID, UUID) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.refund_ai_plan_quota(UUID, UUID) TO service_role;

-- ────────────────────────────────────────────────────────────
-- 9. Rewarded ads (admob-ssv)
-- ────────────────────────────────────────────────────────────
-- admob_grant_reward_on_day: records one verified AdMob reward for p_user_id
-- on p_day and grants ad_reward_units of ad_reward_bucket unless that would
-- take the day's bonus past ad_reward_daily_cap. Returns one row:
--   outcome    'granted' | 'capped' (daily cap reached, nothing added) |
--              'duplicate' (transaction_id seen before, nothing added) |
--              'no_account' (unknown user, nothing recorded)
--   bonus      the user's bonus units for that bucket and day after the call
--   bonus_cap  ad_reward_daily_cap
-- The user's bonus row is created if missing and locked before the
-- transaction is recorded, so concurrent rewards for one user can't both
-- slip under the cap, and a repeated transaction_id waits for the first and
-- then reports 'duplicate'.
CREATE OR REPLACE FUNCTION public.admob_grant_reward_on_day(
  p_user_id        UUID,
  p_transaction_id TEXT,
  p_ad_unit        TEXT,
  p_reward_amount  INT,
  p_reward_item    TEXT,
  p_day            DATE
)
RETURNS TABLE (outcome TEXT, bonus INT, bonus_cap INT)
LANGUAGE plpgsql
VOLATILE
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  v_bucket TEXT;
  v_grant  INT;
  v_cap    INT;
  v_units  INT;
  v_result TEXT;
BEGIN
  IF p_user_id IS NULL OR p_transaction_id IS NULL OR p_ad_unit IS NULL OR p_day IS NULL THEN
    RAISE EXCEPTION 'admob_grant_reward: arguments must not be null'
      USING ERRCODE = '22004';
  END IF;

  SELECT c.ad_reward_bucket, c.ad_reward_units, c.ad_reward_daily_cap
    INTO v_bucket, v_grant, v_cap
    FROM public.monetization_config c
   WHERE c.id;
  v_bucket := COALESCE(v_bucket, 'ai_plans');
  v_grant := COALESCE(v_grant, 1);
  v_cap := COALESCE(v_cap, 3);
  bonus_cap := v_cap;

  BEGIN
    INSERT INTO public.api_quota_bonus (user_id, day, bucket, units)
    SELECT p_user_id, p_day, v_bucket, 0
     WHERE EXISTS (SELECT 1 FROM auth.users au WHERE au.id = p_user_id)
    ON CONFLICT (user_id, day, bucket) DO NOTHING;
  EXCEPTION WHEN foreign_key_violation THEN
    NULL;
  END;

  SELECT b.units INTO v_units
    FROM public.api_quota_bonus b
   WHERE b.user_id = p_user_id AND b.day = p_day AND b.bucket = v_bucket
     FOR UPDATE;

  IF NOT FOUND THEN
    outcome := 'no_account'; bonus := 0;
    RETURN NEXT;
    RETURN;
  END IF;

  v_result := CASE WHEN v_units::BIGINT + v_grant <= v_cap THEN 'granted' ELSE 'capped' END;

  BEGIN
    INSERT INTO public.admob_rewards
      (transaction_id, user_id, day, ad_unit, reward_amount, reward_item, outcome, units)
    VALUES
      (p_transaction_id, p_user_id, p_day, left(p_ad_unit, 100), p_reward_amount,
       left(p_reward_item, 100), v_result, CASE WHEN v_result = 'granted' THEN v_grant ELSE 0 END)
    ON CONFLICT (transaction_id) DO NOTHING;
  EXCEPTION WHEN foreign_key_violation THEN
    outcome := 'no_account'; bonus := 0;
    RETURN NEXT;
    RETURN;
  END;

  IF NOT FOUND THEN
    outcome := 'duplicate'; bonus := v_units;
    RETURN NEXT;
    RETURN;
  END IF;

  IF v_result = 'granted' THEN
    UPDATE public.api_quota_bonus b
       SET units = b.units + v_grant
     WHERE b.user_id = p_user_id AND b.day = p_day AND b.bucket = v_bucket
    RETURNING b.units INTO v_units;
  END IF;

  outcome := v_result; bonus := v_units;
  RETURN NEXT;
END;
$$;

REVOKE ALL ON FUNCTION public.admob_grant_reward_on_day(UUID, TEXT, TEXT, INT, TEXT, DATE)
  FROM PUBLIC, anon, authenticated, service_role;

-- The RPC the admob-ssv function calls once the callback's signature checks out.
CREATE OR REPLACE FUNCTION public.admob_grant_reward(
  p_user_id        UUID,
  p_transaction_id TEXT,
  p_ad_unit        TEXT,
  p_reward_amount  INT  DEFAULT NULL,
  p_reward_item    TEXT DEFAULT NULL
)
RETURNS TABLE (outcome TEXT, bonus INT, bonus_cap INT)
LANGUAGE sql
VOLATILE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT r.outcome, r.bonus, r.bonus_cap
    FROM public.admob_grant_reward_on_day(
           p_user_id, p_transaction_id, p_ad_unit, p_reward_amount, p_reward_item,
           (now() AT TIME ZONE 'UTC')::date) AS r;
$$;

REVOKE ALL ON FUNCTION public.admob_grant_reward(UUID, TEXT, TEXT, INT, TEXT)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.admob_grant_reward(UUID, TEXT, TEXT, INT, TEXT) TO service_role;

-- ────────────────────────────────────────────────────────────
-- 10. Purchases (billing, billing-rtdn)
-- ────────────────────────────────────────────────────────────
-- One user's purchases go through this lock, so their Trip Passes chain in
-- a single order however many verifications and notifications race.
CREATE OR REPLACE FUNCTION public.billing_lock_user(p_user_id UUID)
RETURNS VOID
LANGUAGE sql
VOLATILE
SECURITY INVOKER
SET search_path = ''
AS $$
  SELECT pg_advisory_xact_lock(36036, hashtext(p_user_id::text));
$$;

REVOKE ALL ON FUNCTION public.billing_lock_user(UUID) FROM PUBLIC, anon, authenticated, service_role;

-- One purchase token at a time: recording it and noting it voided can't
-- interleave. Always taken before billing_lock_user (no lock cycles).
CREATE OR REPLACE FUNCTION public.billing_lock_token(p_purchase_token TEXT)
RETURNS VOID
LANGUAGE sql
VOLATILE
SECURITY INVOKER
SET search_path = ''
AS $$
  SELECT pg_advisory_xact_lock(36037, hashtext(p_purchase_token));
$$;

REVOKE ALL ON FUNCTION public.billing_lock_token(TEXT) FROM PUBLIC, anon, authenticated, service_role;

-- Recomputes the ends of p_user_id's Trip Passes: in granted_at order, each
-- pass adds unit_days x quantity days, starting when it was granted or when
-- the previous pass ends, whichever is later. Refunded / canceled passes
-- drop out, so later passes move earlier. Caller holds billing_lock_user.
CREATE OR REPLACE FUNCTION public.billing_rechain_trip_passes(p_user_id UUID)
RETURNS VOID
LANGUAGE plpgsql
VOLATILE
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  r     RECORD;
  v_end TIMESTAMPTZ;
BEGIN
  FOR r IN
    SELECT p.purchase_token, p.granted_at, p.unit_days, p.quantity
      FROM public.play_purchases p
     WHERE p.user_id = p_user_id AND p.kind = 'one_time' AND p.state = 'active'
       AND p.granted_at IS NOT NULL AND p.unit_days IS NOT NULL AND p.quantity > 0
     ORDER BY p.granted_at, p.purchase_token
  LOOP
    v_end := GREATEST(COALESCE(v_end, r.granted_at), r.granted_at)
             + make_interval(days => r.unit_days * r.quantity);
    UPDATE public.play_purchases p
       SET expires_at = v_end
     WHERE p.purchase_token = r.purchase_token
       AND p.expires_at IS DISTINCT FROM v_end;
  END LOOP;
END;
$$;

REVOKE ALL ON FUNCTION public.billing_rechain_trip_passes(UUID)
  FROM PUBLIC, anon, authenticated, service_role;

-- play_pass_history key: lower-case hex SHA-256 of the purchase token.
CREATE OR REPLACE FUNCTION public.billing_token_hash(p_purchase_token TEXT)
RETURNS TEXT
LANGUAGE sql
STABLE
STRICT
SECURITY INVOKER
SET search_path = ''
AS $$
  SELECT encode(sha256(convert_to(p_purchase_token, 'UTF8')), 'hex');
$$;

REVOKE ALL ON FUNCTION public.billing_token_hash(TEXT) FROM PUBLIC, anon, authenticated, service_role;

-- A recorded purchase (no row when the token is unknown).
CREATE OR REPLACE FUNCTION public.billing_get_purchase(p_purchase_token TEXT)
RETURNS TABLE (
  user_id      UUID,
  product_id   TEXT,
  kind         TEXT,
  state        TEXT,
  expires_at   TIMESTAMPTZ,
  acknowledged BOOLEAN,
  consumed     BOOLEAN,
  granted      BOOLEAN,
  quantity     INT,
  checked_at   TIMESTAMPTZ
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT p.user_id, p.product_id, p.kind, p.state, p.expires_at, p.acknowledged,
         p.consumed, p.granted_at IS NOT NULL, p.quantity, p.checked_at
    FROM public.play_purchases p
   WHERE p.purchase_token = p_purchase_token;
$$;

REVOKE ALL ON FUNCTION public.billing_get_purchase(TEXT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.billing_get_purchase(TEXT) TO service_role;

-- Records what Google says about a purchase, for p_user_id. Returns one row:
--   outcome   'recorded' | 'stale' (a newer read is already stored: kept) |
--             'other_account' (the token belongs to another user: nothing
--             written) | 'mismatch' (stored with another product or kind:
--             nothing written) | 'no_account' (no profile for p_user_id)
--   state, expires_at, acknowledged, consumed   the stored row afterwards
--   newly_granted   a Trip Pass started counting in this call
-- A token is bound to the first user that records it. acknowledged and
-- consumed only ever turn on. A subscription takes Google's state as given;
-- a refunded one-time purchase stays refunded. A one-time purchase in state
-- active is granted once per token, ever (granted_at = p_checked_at, at the
-- latest now(); unit_days = trip_pass_days), even across account deletion:
-- play_pass_history remembers the first grant, and a token claimed again
-- keeps counting from it; a token Google voided never grants. Quantity 0
-- means fully refunded. Trip Pass ends are rechained on every call for a
-- one-time product.
CREATE OR REPLACE FUNCTION public.billing_upsert_purchase(
  p_user_id               UUID,
  p_purchase_token        TEXT,
  p_product_id            TEXT,
  p_kind                  TEXT,
  p_state                 TEXT,
  p_base_plan_id          TEXT        DEFAULT NULL,
  p_expires_at            TIMESTAMPTZ DEFAULT NULL,
  p_auto_renewing         BOOLEAN     DEFAULT false,
  p_acknowledged          BOOLEAN     DEFAULT false,
  p_consumed              BOOLEAN     DEFAULT false,
  p_order_id              TEXT        DEFAULT NULL,
  p_linked_purchase_token TEXT        DEFAULT NULL,
  p_quantity              INT         DEFAULT 1,
  p_raw                   JSONB       DEFAULT '{}'::jsonb,
  p_checked_at            TIMESTAMPTZ DEFAULT NULL
)
RETURNS TABLE (
  outcome       TEXT,
  state         TEXT,
  expires_at    TIMESTAMPTZ,
  acknowledged  BOOLEAN,
  consumed      BOOLEAN,
  newly_granted BOOLEAN
)
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_checked  TIMESTAMPTZ := LEAST(COALESCE(p_checked_at, now()), now());
  v_state    TEXT := p_state;
  v_quantity INT := GREATEST(COALESCE(p_quantity, 1), 0);
  v_row      public.play_purchases%ROWTYPE;
  v_days     INT;
  v_hash     TEXT;
  v_hist     RECORD;
BEGIN
  IF p_user_id IS NULL OR p_purchase_token IS NULL OR p_product_id IS NULL
     OR p_kind IS NULL OR p_state IS NULL THEN
    RAISE EXCEPTION 'billing_upsert_purchase: arguments must not be null'
      USING ERRCODE = '22004';
  END IF;
  IF p_kind NOT IN ('subscription', 'one_time')
     OR p_state NOT IN ('active', 'grace', 'on_hold', 'paused', 'canceled', 'expired',
                        'refunded', 'pending') THEN
    RAISE EXCEPTION 'billing_upsert_purchase: bad kind or state'
      USING ERRCODE = '22023';
  END IF;
  IF p_kind = 'one_time' AND v_quantity = 0 THEN
    v_state := 'refunded';
  END IF;
  newly_granted := false;

  PERFORM public.billing_lock_token(p_purchase_token);
  PERFORM public.billing_lock_user(p_user_id);

  BEGIN
    INSERT INTO public.play_purchases AS pp
      (purchase_token, user_id, product_id, base_plan_id, kind, state, expires_at,
       auto_renewing, acknowledged, consumed, order_id, linked_purchase_token,
       quantity, raw, checked_at)
    VALUES
      (p_purchase_token, p_user_id, p_product_id, p_base_plan_id, p_kind, v_state,
       CASE WHEN p_kind = 'subscription' THEN p_expires_at END,
       (p_kind = 'subscription' AND COALESCE(p_auto_renewing, false)),
       COALESCE(p_acknowledged, false), COALESCE(p_consumed, false),
       p_order_id, p_linked_purchase_token,
       CASE WHEN p_kind = 'one_time' THEN v_quantity ELSE 1 END,
       COALESCE(p_raw, '{}'::jsonb), v_checked)
    ON CONFLICT (purchase_token) DO NOTHING
    RETURNING * INTO v_row;
  EXCEPTION WHEN foreign_key_violation THEN
    outcome := 'no_account';
    RETURN NEXT;
    RETURN;
  END;

  IF v_row.purchase_token IS NULL THEN
    SELECT * INTO v_row
      FROM public.play_purchases pp
     WHERE pp.purchase_token = p_purchase_token
       FOR UPDATE;

    IF v_row.user_id <> p_user_id THEN
      outcome := 'other_account';
      RETURN NEXT;
      RETURN;
    END IF;

    IF v_row.kind <> p_kind OR v_row.product_id <> p_product_id THEN
      outcome := 'mismatch';
      state := v_row.state; expires_at := v_row.expires_at;
      acknowledged := v_row.acknowledged; consumed := v_row.consumed;
      RETURN NEXT;
      RETURN;
    END IF;

    IF v_row.checked_at > v_checked THEN
      outcome := 'stale';
      state := v_row.state; expires_at := v_row.expires_at;
      acknowledged := v_row.acknowledged; consumed := v_row.consumed;
      RETURN NEXT;
      RETURN;
    END IF;

    UPDATE public.play_purchases pp
       SET state = CASE WHEN pp.kind = 'one_time' AND pp.state = 'refunded' THEN 'refunded'
                        ELSE v_state END,
           base_plan_id = COALESCE(p_base_plan_id, pp.base_plan_id),
           expires_at = CASE WHEN pp.kind = 'subscription' THEN p_expires_at ELSE pp.expires_at END,
           auto_renewing = (pp.kind = 'subscription' AND COALESCE(p_auto_renewing, false)),
           acknowledged = pp.acknowledged OR COALESCE(p_acknowledged, false),
           consumed = pp.consumed OR COALESCE(p_consumed, false),
           order_id = COALESCE(p_order_id, pp.order_id),
           linked_purchase_token = COALESCE(p_linked_purchase_token, pp.linked_purchase_token),
           quantity = CASE WHEN pp.kind = 'one_time' THEN LEAST(v_quantity, pp.quantity)
                           ELSE pp.quantity END,
           raw = COALESCE(p_raw, pp.raw),
           checked_at = v_checked
     WHERE pp.purchase_token = p_purchase_token
    RETURNING * INTO v_row;
  END IF;

  IF v_row.kind = 'one_time' THEN
    v_hash := public.billing_token_hash(p_purchase_token);
    INSERT INTO public.play_pass_history (token_hash) VALUES (v_hash)
    ON CONFLICT (token_hash) DO NOTHING;
    SELECT h.granted_at, h.unit_days, h.voided_at INTO v_hist
      FROM public.play_pass_history h
     WHERE h.token_hash = v_hash
       FOR UPDATE;

    -- Voided by Google, possibly before any account verified it.
    IF v_hist.voided_at IS NOT NULL AND v_row.state <> 'refunded' THEN
      UPDATE public.play_purchases pp
         SET state = 'refunded'
       WHERE pp.purchase_token = p_purchase_token;
      v_row.state := 'refunded';
    ELSIF v_row.state = 'refunded' AND v_hist.voided_at IS NULL THEN
      -- A refund seen in Google's answer (nothing left unrefunded).
      UPDATE public.play_pass_history h
         SET voided_at = now()
       WHERE h.token_hash = v_hash;
    END IF;

    IF v_row.granted_at IS NULL AND v_hist.granted_at IS NOT NULL THEN
      -- Granted before, to an account since deleted: no fresh days.
      UPDATE public.play_purchases pp
         SET granted_at = v_hist.granted_at,
             unit_days = v_hist.unit_days
       WHERE pp.purchase_token = p_purchase_token;
    ELSIF v_row.state = 'active' AND v_row.granted_at IS NULL AND v_row.quantity > 0 THEN
      SELECT c.trip_pass_days INTO v_days FROM public.monetization_config c WHERE c.id;
      v_days := COALESCE(v_days, 7);
      UPDATE public.play_purchases pp
         SET granted_at = v_checked,
             unit_days = v_days
       WHERE pp.purchase_token = p_purchase_token;
      UPDATE public.play_pass_history h
         SET granted_at = v_checked,
             unit_days = v_days
       WHERE h.token_hash = v_hash;
      newly_granted := true;
    END IF;
    PERFORM public.billing_rechain_trip_passes(p_user_id);
    SELECT * INTO v_row FROM public.play_purchases pp WHERE pp.purchase_token = p_purchase_token;
  END IF;

  outcome := 'recorded';
  state := v_row.state; expires_at := v_row.expires_at;
  acknowledged := v_row.acknowledged; consumed := v_row.consumed;
  RETURN NEXT;
END;
$$;

REVOKE ALL ON FUNCTION public.billing_upsert_purchase(
  UUID, TEXT, TEXT, TEXT, TEXT, TEXT, TIMESTAMPTZ, BOOLEAN, BOOLEAN, BOOLEAN, TEXT, TEXT, INT,
  JSONB, TIMESTAMPTZ) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.billing_upsert_purchase(
  UUID, TEXT, TEXT, TEXT, TEXT, TEXT, TIMESTAMPTZ, BOOLEAN, BOOLEAN, BOOLEAN, TEXT, TEXT, INT,
  JSONB, TIMESTAMPTZ) TO service_role;

-- After Google accepted an acknowledge / consume call. NULL = leave as is;
-- flags only turn on. Returns false for an unknown token.
CREATE OR REPLACE FUNCTION public.billing_set_flags(
  p_purchase_token TEXT,
  p_acknowledged   BOOLEAN DEFAULT NULL,
  p_consumed       BOOLEAN DEFAULT NULL
)
RETURNS BOOLEAN
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  UPDATE public.play_purchases pp
     SET acknowledged = pp.acknowledged OR COALESCE(p_acknowledged, false),
         consumed = pp.consumed OR COALESCE(p_consumed, false)
   WHERE pp.purchase_token = p_purchase_token;
  RETURN FOUND;
END;
$$;

REVOKE ALL ON FUNCTION public.billing_set_flags(TEXT, BOOLEAN, BOOLEAN) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.billing_set_flags(TEXT, BOOLEAN, BOOLEAN) TO service_role;

-- A voided purchase (refund, chargeback, revocation). Without
-- p_remaining_quantity the purchase becomes refunded and stops granting Pro at
-- once (a one-time token is also remembered as voided in play_pass_history). With it (a quantity-based partial refund of a multi-quantity Trip
-- Pass: Google's refundableQuantity) the quantity drops to it, 0 meaning
-- refunded; a value not below the stored quantity changes nothing, so a
-- redelivered notification can't take units twice. Returns outcome
-- 'refunded' | 'partial' | 'unchanged' | 'not_found', and the owner.
CREATE OR REPLACE FUNCTION public.billing_mark_refunded(
  p_purchase_token     TEXT,
  p_remaining_quantity INT DEFAULT NULL
)
RETURNS TABLE (outcome TEXT, user_id UUID)
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_user UUID;
  v_row  public.play_purchases%ROWTYPE;
BEGIN
  SELECT pp.user_id INTO v_user FROM public.play_purchases pp WHERE pp.purchase_token = p_purchase_token;
  IF NOT FOUND THEN
    outcome := 'not_found';
    RETURN NEXT;
    RETURN;
  END IF;

  PERFORM public.billing_lock_user(v_user);
  SELECT * INTO v_row FROM public.play_purchases pp
   WHERE pp.purchase_token = p_purchase_token FOR UPDATE;

  IF v_row.kind = 'one_time' AND v_row.state <> 'refunded'
     AND p_remaining_quantity IS NOT NULL AND p_remaining_quantity >= v_row.quantity THEN
    outcome := 'unchanged';
  ELSIF v_row.kind = 'one_time' AND v_row.state <> 'refunded'
     AND p_remaining_quantity IS NOT NULL AND p_remaining_quantity >= 1 THEN
    UPDATE public.play_purchases pp
       SET quantity = p_remaining_quantity
     WHERE pp.purchase_token = p_purchase_token;
    outcome := 'partial';
  ELSE
    UPDATE public.play_purchases pp
       SET state = 'refunded', auto_renewing = false
     WHERE pp.purchase_token = p_purchase_token;
    outcome := 'refunded';
    IF v_row.kind = 'one_time' THEN
      INSERT INTO public.play_pass_history AS h (token_hash, voided_at)
      VALUES (public.billing_token_hash(p_purchase_token), now())
      ON CONFLICT (token_hash) DO UPDATE SET voided_at = COALESCE(h.voided_at, EXCLUDED.voided_at);
    END IF;
  END IF;

  IF v_row.kind = 'one_time' THEN
    PERFORM public.billing_rechain_trip_passes(v_row.user_id);
  END IF;
  user_id := v_row.user_id;
  RETURN NEXT;
END;
$$;

REVOKE ALL ON FUNCTION public.billing_mark_refunded(TEXT, INT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.billing_mark_refunded(TEXT, INT) TO service_role;

-- A Trip Pass voided (fully refunded) by Google, from a notification: if it is
-- recorded, billing_mark_refunded; if no account has verified it yet, it is
-- remembered in play_pass_history so it never grants. Returns 'refunded' or
-- 'noted'.
CREATE OR REPLACE FUNCTION public.billing_note_voided(p_purchase_token TEXT)
RETURNS TEXT
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF p_purchase_token IS NULL THEN
    RAISE EXCEPTION 'billing_note_voided: token must not be null' USING ERRCODE = '22004';
  END IF;
  -- Waits for a first verification of this token that is still running.
  PERFORM public.billing_lock_token(p_purchase_token);
  IF EXISTS (SELECT 1 FROM public.play_purchases pp WHERE pp.purchase_token = p_purchase_token) THEN
    PERFORM public.billing_mark_refunded(p_purchase_token);
    RETURN 'refunded';
  END IF;
  INSERT INTO public.play_pass_history AS h (token_hash, voided_at)
  VALUES (public.billing_token_hash(p_purchase_token), now())
  ON CONFLICT (token_hash) DO UPDATE SET voided_at = COALESCE(h.voided_at, EXCLUDED.voided_at);
  RETURN 'noted';
END;
$$;

REVOKE ALL ON FUNCTION public.billing_note_voided(TEXT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.billing_note_voided(TEXT) TO service_role;

-- An upgrade, downgrade or re-signup replaced this subscription (the new
-- purchase's linkedPurchaseToken): it stops granting Pro now. Returns true
-- when a row changed.
CREATE OR REPLACE FUNCTION public.billing_mark_replaced(p_purchase_token TEXT)
RETURNS BOOLEAN
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  UPDATE public.play_purchases pp
     SET state = 'expired',
         auto_renewing = false,
         expires_at = LEAST(COALESCE(pp.expires_at, now()), now())
   WHERE pp.purchase_token = p_purchase_token
     AND pp.kind = 'subscription'
     AND pp.state NOT IN ('expired', 'refunded');
  RETURN FOUND;
END;
$$;

REVOKE ALL ON FUNCTION public.billing_mark_replaced(TEXT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.billing_mark_replaced(TEXT) TO service_role;

-- ────────────────────────────────────────────────────────────
-- 11. purge_api_usage: also the monetization counters (replaces 034's)
-- ────────────────────────────────────────────────────────────
-- As 034, plus bonus rows for UTC days before the cutoff, AdMob reward rows
-- older than max(p_keep_days, 31) days (the admob-ssv function ignores
-- callbacks older than 30 days, so a purged transaction can't be replayed)
-- and plan sessions idle longer than p_keep_days. The purchase ledger is
-- never purged.
CREATE OR REPLACE FUNCTION public.purge_api_usage(p_keep_days INT DEFAULT 35)
RETURNS INT
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_days   INT;
  v_cutoff DATE;
  v_n      INT;
  v_total  INT := 0;
BEGIN
  IF p_keep_days IS NULL OR p_keep_days < 1 THEN
    RAISE EXCEPTION 'purge_api_usage: p_keep_days must be at least 1'
      USING ERRCODE = '22023';
  END IF;
  v_days := LEAST(p_keep_days, 36500);
  v_cutoff := (now() AT TIME ZONE 'UTC')::date - v_days;

  DELETE FROM public.api_usage_daily u WHERE u.day < v_cutoff;
  GET DIAGNOSTICS v_n = ROW_COUNT;
  v_total := v_total + v_n;

  DELETE FROM public.api_usage_global_daily g WHERE g.day < v_cutoff;
  GET DIAGNOSTICS v_n = ROW_COUNT;
  v_total := v_total + v_n;

  DELETE FROM public.unsplash_cache c
   WHERE c.fetched_at < now() - make_interval(days => v_days);
  GET DIAGNOSTICS v_n = ROW_COUNT;
  v_total := v_total + v_n;

  DELETE FROM public.api_quota_bonus b WHERE b.day < v_cutoff;
  GET DIAGNOSTICS v_n = ROW_COUNT;
  v_total := v_total + v_n;

  DELETE FROM public.admob_rewards a
   WHERE a.created_at < now() - make_interval(days => GREATEST(v_days, 31));
  GET DIAGNOSTICS v_n = ROW_COUNT;
  v_total := v_total + v_n;

  DELETE FROM public.ai_plan_sessions s
   WHERE COALESCE(s.last_request_at, '-infinity'::timestamptz)
         < now() - make_interval(days => v_days);
  GET DIAGNOSTICS v_n = ROW_COUNT;
  v_total := v_total + v_n;

  RETURN v_total;
END;
$$;

REVOKE ALL ON FUNCTION public.purge_api_usage(INT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.purge_api_usage(INT) TO service_role;
