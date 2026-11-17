-- ============================================================
-- Travelino — API proxy quotas and Unsplash cache
-- ============================================================
-- The api-proxy Edge Function (supabase/functions/api-proxy) holds the
-- Gemini, Google Maps web-service and Unsplash keys and calls them for the
-- signed-in user. Before every upstream call it spends units from a daily
-- quota with consume_api_quota, so a leaked build or one heavy user can't run
-- up the bill:
--   api_quota_config        one row per bucket: per-user and global daily
--                           limits, and a kill switch (enabled = false makes
--                           every request in the bucket fail with 429,
--                           scope 'global').
--   api_usage_daily         units spent per user, UTC day and bucket.
--   api_usage_global_daily  units spent by everyone, per UTC day and bucket.
--   unsplash_cache          one Unsplash photo per normalized query, reused
--                           for 24 h by the function (Maps responses are never
--                           cached: Google's terms forbid it).
-- Only the function (service role) touches any of this: every table has RLS
-- on with no policies and no client privileges, and the functions are
-- executable by service_role only.
--
-- Change a limit (takes effect on the next request; usage is not reset):
--   UPDATE public.api_quota_config SET per_user_daily = 200 WHERE bucket = 'places_nearby';
-- Kill switch (and back):
--   UPDATE public.api_quota_config SET enabled = false WHERE bucket = 'gemini_heavy';
-- Today's usage:
--   SELECT * FROM public.api_usage_global_daily
--    WHERE day = (now() AT TIME ZONE 'UTC')::date ORDER BY bucket;
--
-- Days are UTC: a quota resets at 00:00 UTC (resets_at). A refund
-- (p_units < 0, sent when the upstream call failed with a 5xx or a network
-- error) goes to the current day: a request that started just before
-- midnight and failed after it refunds nothing (the user has no units on the
-- new day yet), so a refund can never inflate the new day's allowance.
--
-- Old usage rows are only useful for a few weeks of history. Nothing deletes
-- them automatically; call purge_api_usage() from the SQL editor, or
-- schedule it once pg_cron is enabled, e.g.
--   SELECT cron.schedule('purge-api-usage', '17 3 * * *',
--                        'SELECT public.purge_api_usage(35)');
--
-- Account deletion: api_usage_daily rows reference auth.users ON DELETE
-- CASCADE, so delete_user (028) removes them with the account. The global
-- counters and the Unsplash cache hold no user id.
--
-- Idempotent: safe to re-run (limits changed in the table are kept, except
-- that a places_nearby per-user limit still at the first version's 40 is
-- raised to 150; see the seed below).

-- ────────────────────────────────────────────────────────────
-- Tables
-- ────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.api_quota_config (
  bucket         TEXT PRIMARY KEY CHECK (bucket ~ '^[a-z][a-z0-9_]{0,63}$'),
  per_user_daily INT NOT NULL CHECK (per_user_daily >= 0),
  global_daily   INT NOT NULL CHECK (global_daily >= 0),
  enabled        BOOLEAN NOT NULL DEFAULT true
);

COMMENT ON TABLE public.api_quota_config IS
  'api-proxy daily limits per bucket (units per UTC day). enabled = false is the kill switch: every request in the bucket gets 429 scope global.';

-- Seeded once; a re-run never overwrites limits tuned since.
--
-- places_nearby is sized to what the app spends on its core flow, not to a
-- single search: every Nearby Search page is one unit, and one Route
-- Discovery run alone spends up to 30 (RouteDiscoveryService caps a run at
-- 30 one-page requests; a teaser's discovery spends 4-8). Discover reruns
-- on every open, on a radius change and for each new trip, and Explore and
-- the map's nearby sheet add 1-2 per vibe or category. 150 per user leaves
-- room for about five full discoveries plus browsing in one day. The global
-- 1500 is the bill cap for the whole app (ten users at their full allowance);
-- raise it as the number of daily planners grows.
INSERT INTO public.api_quota_config (bucket, per_user_daily, global_daily) VALUES
  ('places_nearby',       150,  1500),
  ('places_details',      100,  3000),
  ('places_autocomplete', 200, 10000),
  ('place_photo',         300, 10000),
  ('directions',           40,  2000),
  ('distance_matrix',     300,  6000),   -- units = elements (origins x destinations)
  ('geocode',              60,  3000),
  ('gemini_heavy',         15,  1000),
  ('gemini_light',        150, 10000),
  ('unsplash',             30,  1200)
ON CONFLICT (bucket) DO NOTHING;

-- The first version of this migration seeded places_nearby at 40 per user,
-- which one or two discoveries use up (the seed above can't fix a row that
-- already exists). Raise a row still at that first seed; any other value was
-- set by hand and is kept. `supabase db push` never re-applies a migration
-- it has already recorded, so on a database that got the first version run
-- this statement once in the SQL editor.
UPDATE public.api_quota_config
   SET per_user_daily = 150
 WHERE bucket = 'places_nearby' AND per_user_daily = 40;

CREATE TABLE IF NOT EXISTS public.api_usage_daily (
  user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  day     DATE NOT NULL,
  bucket  TEXT NOT NULL,
  units   INT  NOT NULL DEFAULT 0 CHECK (units >= 0),
  PRIMARY KEY (user_id, day, bucket)
);

COMMENT ON TABLE public.api_usage_daily IS
  'api-proxy units spent per user, UTC day and bucket. Written only by consume_api_quota; old rows removed by purge_api_usage.';

-- For purge_api_usage (the primary key covers the per-user lookups and the
-- account-deletion cascade).
CREATE INDEX IF NOT EXISTS idx_api_usage_daily_day
  ON public.api_usage_daily(day);

CREATE TABLE IF NOT EXISTS public.api_usage_global_daily (
  day    DATE NOT NULL,
  bucket TEXT NOT NULL,
  units  INT  NOT NULL DEFAULT 0 CHECK (units >= 0),
  PRIMARY KEY (day, bucket)
);

COMMENT ON TABLE public.api_usage_global_daily IS
  'api-proxy units spent by all users per UTC day and bucket. Written only by consume_api_quota.';

CREATE TABLE IF NOT EXISTS public.unsplash_cache (
  query_key  TEXT PRIMARY KEY CHECK (char_length(query_key) BETWEEN 1 AND 512),
  photo      JSONB NOT NULL CHECK (jsonb_typeof(photo) = 'object'),
  fetched_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

COMMENT ON TABLE public.unsplash_cache IS
  'api-proxy cache: one Unsplash photo (the subset the app reads) per normalized query, reused for 24 h. Service role only.';

CREATE INDEX IF NOT EXISTS idx_unsplash_cache_fetched_at
  ON public.unsplash_cache(fetched_at);

-- ────────────────────────────────────────────────────────────
-- RLS and privileges: server only
-- ────────────────────────────────────────────────────────────
ALTER TABLE public.api_quota_config       ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.api_usage_daily        ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.api_usage_global_daily ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.unsplash_cache         ENABLE ROW LEVEL SECURITY;

-- No policies (drop any a hand-made table may carry).
DO $$
DECLARE
  p RECORD;
BEGIN
  FOR p IN
    SELECT tablename, policyname FROM pg_policies
     WHERE schemaname = 'public'
       AND tablename IN ('api_quota_config', 'api_usage_daily',
                         'api_usage_global_daily', 'unsplash_cache')
  LOOP
    EXECUTE format('DROP POLICY %I ON public.%I', p.policyname, p.tablename);
  END LOOP;
END;
$$;

-- Supabase's default privileges grant every new table to anon and
-- authenticated; REVOKE ALL also clears column grants.
REVOKE ALL ON TABLE public.api_quota_config       FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.api_usage_daily        FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.api_usage_global_daily FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.unsplash_cache         FROM PUBLIC, anon, authenticated;

-- The function reads and writes the cache with the service-role client;
-- quota tables are written only through consume_api_quota (definer) and are
-- readable by the service role for monitoring.
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.unsplash_cache TO service_role;
GRANT SELECT ON TABLE public.api_quota_config       TO service_role;
GRANT SELECT ON TABLE public.api_usage_daily        TO service_role;
GRANT SELECT ON TABLE public.api_usage_global_daily TO service_role;

-- ────────────────────────────────────────────────────────────
-- consume_api_quota_on_day (internal: owner only)
-- ────────────────────────────────────────────────────────────
-- The whole quota logic for an explicit UTC day (consume_api_quota passes
-- today; tests pass other days). Returns one row:
--   allowed       true when the units were spent (or refunded)
--   scope         NULL when allowed, else 'user' (this user's daily limit)
--                 or 'global' (everyone's limit, the kill switch, or an
--                 unknown bucket)
--   user_used, global_used    counters after the call
--   user_limit, global_limit  the bucket's limits (0 for an unknown bucket)
--   resets_at     next 00:00 UTC after p_day
--
-- p_units > 0: spent only if BOTH counters stay within their limits, else
--   neither changes. Both rows are created if missing, then locked
--   (FOR UPDATE) in a fixed order, user row first, then the bucket's global
--   row, so concurrent calls serialize on them and always see each other's
--   committed counts (no over-count, no deadlock). A user over their own
--   limit is turned away before the global row is touched, so they don't
--   queue on the shared row. A user id not in auth.users (account deleted
--   while its token is still valid) is refused with scope 'user'.
-- p_units = 0: nothing is written; allowed under the same rule (used <= limit).
-- p_units < 0: refund. The user's counter goes down by at most what it holds
--   (clamped at 0), and the global counter by the same amount, so a refund
--   can't free units the user never spent that day. Refunds work while the
--   kill switch is on; they never create rows.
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
  v_user_limit   INT;
  v_global_limit INT;
  v_enabled      BOOLEAN;
  v_user         INT;
  v_global       INT;
  v_refund       INT;
BEGIN
  IF p_user_id IS NULL OR p_bucket IS NULL OR p_units IS NULL OR p_day IS NULL THEN
    RAISE EXCEPTION 'consume_api_quota: arguments must not be null'
      USING ERRCODE = '22004';
  END IF;

  resets_at := ((p_day + 1)::timestamp AT TIME ZONE 'UTC');

  SELECT c.per_user_daily, c.global_daily, c.enabled
    INTO v_user_limit, v_global_limit, v_enabled
    FROM public.api_quota_config c
   WHERE c.bucket = p_bucket;

  IF NOT FOUND THEN
    allowed := false; scope := 'global';
    user_used := 0; user_limit := 0; global_used := 0; global_limit := 0;
    RETURN NEXT;
    RETURN;
  END IF;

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
    -- First spend today in this bucket. A concurrent first call waits on
    -- this insert (ON CONFLICT), then locks the committed row below. An
    -- account deleted meanwhile (its delete holds auth.users) is refused
    -- below instead of raising the FK error.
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

-- ────────────────────────────────────────────────────────────
-- consume_api_quota: the RPC the api-proxy function calls
-- ────────────────────────────────────────────────────────────
-- Spends (or refunds, p_units < 0) p_units of p_bucket for p_user_id on the
-- current UTC day. See consume_api_quota_on_day for the rules and the
-- returned row.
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
-- purge_api_usage (optional cleanup)
-- ────────────────────────────────────────────────────────────
-- Deletes usage rows (per user and global) for UTC days more than
-- p_keep_days before today, and Unsplash cache rows fetched more than
-- p_keep_days ago (they stopped being served after 24 h). Today's counters
-- are never touched. Returns the number of rows deleted.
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

  RETURN v_total;
END;
$$;

REVOKE ALL ON FUNCTION public.purge_api_usage(INT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.purge_api_usage(INT) TO service_role;
