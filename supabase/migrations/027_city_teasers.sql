-- ============================================================
-- Travelino — Shared daily teaser cache (city_teasers)
-- ============================================================
-- TeaserCache (lib/features/plans/data/teaser_cache.dart) keeps one pool of
-- AI teaser ideas per city per UTC day, shared by every user, so a city costs
-- one Gemini call a day instead of one per user. It reads
--   city_teasers(city_name, generation_date 'YYYY-MM-DD', teasers jsonb[])
-- directly and writes only through upsert_city_teaser.
--
-- Clients get SELECT on the pool columns only (city_name, generation_date,
-- teasers). The writer (updated_by) and write times stay private: a pool is
-- written by the first user to open the app in their GPS city that UTC day,
-- and user ids are public (plan authors, reviewers), so they would reveal
-- which city each writer was in.
-- The RPC validates the payload, strips Maps API keys, records the writer,
-- rate-limits writers, and never overwrites a pool younger than 24 h — so
-- nobody can replace or wipe a city's fresh pool. Because a stored pool
-- sticks for the day, every item is rebuilt by sanitize_city_teaser with
-- exactly the keys and JSON types PlanTeaser.fromJson reads (text clamped,
-- untrusted links dropped, unusable items skipped) rather than failing the
-- whole pool, so one odd item can't make the pool unreadable and every user
-- in the city regenerate. A new PlanTeaser field is shared only once it is
-- added there.
--
-- Written to also adopt a table created by hand before this migration.
-- Idempotent: safe to re-run.

CREATE TABLE IF NOT EXISTS public.city_teasers (
  city_name       TEXT NOT NULL,
  generation_date DATE NOT NULL,
  teasers         JSONB NOT NULL DEFAULT '[]'::jsonb,
  updated_by      UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (city_name, generation_date)
);

ALTER TABLE public.city_teasers
  ADD COLUMN IF NOT EXISTS updated_by UUID REFERENCES public.profiles(id) ON DELETE SET NULL;
ALTER TABLE public.city_teasers
  ADD COLUMN IF NOT EXISTS created_at TIMESTAMPTZ NOT NULL DEFAULT now();
ALTER TABLE public.city_teasers
  ADD COLUMN IF NOT EXISTS updated_at TIMESTAMPTZ NOT NULL DEFAULT now();

-- The RPC's ON CONFLICT target. Created only if no equivalent unique index
-- exists (e.g. the primary key above, or a hand-made unique constraint).
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1
      FROM pg_index i
     WHERE i.indrelid = 'public.city_teasers'::regclass
       AND i.indisunique
       AND i.indpred IS NULL
       AND (SELECT array_agg(a.attname::text ORDER BY k.ord)
              FROM unnest(i.indkey::int2[]) WITH ORDINALITY AS k(attnum, ord)
              JOIN pg_attribute a
                ON a.attrelid = i.indrelid AND a.attnum = k.attnum)
           = ARRAY['city_name', 'generation_date']
  ) THEN
    CREATE UNIQUE INDEX idx_city_teasers_city_date
      ON public.city_teasers(city_name, generation_date);
  END IF;
END;
$$;

CREATE INDEX IF NOT EXISTS idx_city_teasers_updated_by
  ON public.city_teasers(updated_by, updated_at);

-- ────────────────────────────────────────────────────────────
-- RLS: read-only for signed-in users
-- ────────────────────────────────────────────────────────────
ALTER TABLE public.city_teasers ENABLE ROW LEVEL SECURITY;

-- Drop any policy a hand-made table may carry (e.g. a permissive write one).
DO $$
DECLARE
  p RECORD;
BEGIN
  FOR p IN
    SELECT policyname FROM pg_policies
     WHERE schemaname = 'public' AND tablename = 'city_teasers'
  LOOP
    EXECUTE format('DROP POLICY %I ON public.city_teasers', p.policyname);
  END LOOP;
END;
$$;

CREATE POLICY city_teasers_read ON public.city_teasers
  FOR SELECT TO authenticated
  USING (true);

-- Column grant: TeaserCache.read selects teasers and filters on city_name and
-- generation_date, nothing else. updated_by / created_at / updated_at (and
-- any column a hand-made table carries) stay unreadable; the RPC reads them
-- as the table owner. REVOKE ALL also clears earlier column grants.
REVOKE ALL ON public.city_teasers FROM PUBLIC, anon, authenticated;
GRANT SELECT (city_name, generation_date, teasers)
  ON public.city_teasers TO authenticated;

-- ────────────────────────────────────────────────────────────
-- sanitize_city_teaser (internal: not callable through the API)
-- ────────────────────────────────────────────────────────────
-- One pool item rebuilt from the keys PlanTeaser.toJson() writes, each only
-- with the JSON type PlanTeaser.fromJson() casts it to; every other key is
-- dropped. NULL when the item is unusable: not an object, or no title,
-- destination name or in-range destination coordinates (all real teasers
-- have them; the app plans around city_lat/city_lng).
--   title, city_name         non-empty strings, clamped to 200
--   city_lat, city_lng       numbers, -90..90 / -180..180
--   emoji, summary, vibe_category, duration_days (1..60, whole days),
--   currency (ISO 4217)      kept only when well-typed, else left to the
--                            app's defaults
--   vibe_tags, highlights    arrays of non-empty strings, capped ([] if not
--                            an array)
--   image_url                https on a known image host (key-less); its
--                            credit (name, Unsplash-only links) is kept only
--                            alongside a kept image
CREATE OR REPLACE FUNCTION public.sanitize_city_teaser(p JSONB)
RETURNS JSONB
LANGUAGE sql
IMMUTABLE
SET search_path = ''
AS $$
  SELECT CASE
    WHEN f.title <> '' AND f.city_name <> ''
     AND f.lat BETWEEN -90 AND 90
     AND f.lng BETWEEN -180 AND 180
    THEN jsonb_strip_nulls(jsonb_build_object(
      'title',         left(f.title, 200),
      'emoji',         left(NULLIF(f.emoji, ''), 32),
      'summary',       left(f.summary, 600),
      'vibe_tags',     (SELECT COALESCE(jsonb_agg(left(s.v, 60) ORDER BY s.ord), '[]'::jsonb)
                          FROM (SELECT btrim(e.item #>> '{}') AS v, e.ord
                                  FROM jsonb_array_elements(f.vibe_tags)
                                         WITH ORDINALITY AS e(item, ord)
                                 WHERE jsonb_typeof(e.item) = 'string'
                                   AND btrim(e.item #>> '{}') <> ''
                                 ORDER BY e.ord
                                 LIMIT 12) s),
      'highlights',    (SELECT COALESCE(jsonb_agg(left(s.v, 160) ORDER BY s.ord), '[]'::jsonb)
                          FROM (SELECT btrim(e.item #>> '{}') AS v, e.ord
                                  FROM jsonb_array_elements(f.highlights)
                                         WITH ORDINALITY AS e(item, ord)
                                 WHERE jsonb_typeof(e.item) = 'string'
                                   AND btrim(e.item #>> '{}') <> ''
                                 ORDER BY e.ord
                                 LIMIT 8) s),
      'duration_days', CASE WHEN f.days BETWEEN 1 AND 60 THEN trunc(f.days)::int END,
      'city_name',     left(f.city_name, 200),
      'city_lat',      f.lat,
      'city_lng',      f.lng,
      'vibe_category', left(NULLIF(f.vibe_category, ''), 60),
      'image_url',     f.image_url,
      'image_credit_name',
                       CASE WHEN f.image_url IS NOT NULL
                            THEN left(NULLIF(f.credit_name, ''), 120) END,
      'image_credit_url',
                       CASE WHEN f.image_url IS NOT NULL THEN f.credit_url END,
      'image_unsplash_url',
                       CASE WHEN f.image_url IS NOT NULL THEN f.unsplash_url END,
      'currency',      CASE WHEN f.currency ~ '^[A-Z]{3}$' THEN f.currency END
    ))
  END
  FROM (
    SELECT
      CASE WHEN jsonb_typeof(p -> 'title') = 'string'
           THEN btrim(p ->> 'title') END AS title,
      CASE WHEN jsonb_typeof(p -> 'emoji') = 'string'
           THEN btrim(p ->> 'emoji') END AS emoji,
      CASE WHEN jsonb_typeof(p -> 'summary') = 'string'
           THEN p ->> 'summary' END AS summary,
      CASE WHEN jsonb_typeof(p -> 'vibe_tags') = 'array'
           THEN p -> 'vibe_tags' ELSE '[]'::jsonb END AS vibe_tags,
      CASE WHEN jsonb_typeof(p -> 'highlights') = 'array'
           THEN p -> 'highlights' ELSE '[]'::jsonb END AS highlights,
      CASE WHEN jsonb_typeof(p -> 'duration_days') = 'number'
           THEN (p ->> 'duration_days')::numeric END AS days,
      CASE WHEN jsonb_typeof(p -> 'city_name') = 'string'
           THEN btrim(p ->> 'city_name') END AS city_name,
      CASE WHEN jsonb_typeof(p -> 'city_lat') = 'number'
           THEN (p ->> 'city_lat')::numeric END AS lat,
      CASE WHEN jsonb_typeof(p -> 'city_lng') = 'number'
           THEN (p ->> 'city_lng')::numeric END AS lng,
      CASE WHEN jsonb_typeof(p -> 'vibe_category') = 'string'
           THEN btrim(p ->> 'vibe_category') END AS vibe_category,
      CASE WHEN jsonb_typeof(p -> 'image_url') = 'string'
           THEN public.safe_image_url(p ->> 'image_url') END AS image_url,
      CASE WHEN jsonb_typeof(p -> 'image_credit_name') = 'string'
           THEN btrim(p ->> 'image_credit_name') END AS credit_name,
      -- Both links are opened from the photo credit: Unsplash only.
      CASE WHEN jsonb_typeof(p -> 'image_credit_url') = 'string'
            AND char_length(p ->> 'image_credit_url') <= 2048
            AND p ->> 'image_credit_url' ~ '^https://([a-z0-9-]+\.)*unsplash\.com/'
           THEN p ->> 'image_credit_url' END AS credit_url,
      CASE WHEN jsonb_typeof(p -> 'image_unsplash_url') = 'string'
            AND char_length(p ->> 'image_unsplash_url') <= 2048
            AND p ->> 'image_unsplash_url' ~ '^https://([a-z0-9-]+\.)*unsplash\.com/'
           THEN p ->> 'image_unsplash_url' END AS unsplash_url,
      CASE WHEN jsonb_typeof(p -> 'currency') = 'string'
           THEN p ->> 'currency' END AS currency
     WHERE jsonb_typeof(p) = 'object'
  ) AS f;
$$;

REVOKE EXECUTE ON FUNCTION public.sanitize_city_teaser(JSONB) FROM PUBLIC, anon, authenticated;

-- Pools stored before this migration (a hand-made table that older clients
-- wrote directly) get the same per-item sanitizing. A pool left with no
-- usable item is removed: it could not be replaced until it is 24 h old, so
-- the city would regenerate on every visit for the rest of the day.
UPDATE public.city_teasers ct
   SET teasers = COALESCE((
         SELECT jsonb_agg(s.item ORDER BY s.ord)
           FROM (SELECT public.sanitize_city_teaser(x.item) AS item, x.ord
                   FROM jsonb_array_elements(
                          CASE WHEN jsonb_typeof(ct.teasers) = 'array'
                               THEN ct.teasers ELSE '[]'::jsonb END)
                          WITH ORDINALITY AS x(item, ord)) s
          WHERE s.item IS NOT NULL
       ), '[]'::jsonb);
DELETE FROM public.city_teasers WHERE teasers = '[]'::jsonb;

-- ────────────────────────────────────────────────────────────
-- upsert_city_teaser
-- ────────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.upsert_city_teaser(
  p_city_key TEXT,
  p_teasers  JSONB
)
RETURNS VOID
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid    UUID := auth.uid();
  v_today  DATE := (now() AT TIME ZONE 'utc')::date;
  v_writes INT;
  v_clean  JSONB;
  c_max_teasers     CONSTANT INT := 12;
  c_max_bytes       CONSTANT INT := 65536;
  c_max_raw_bytes   CONSTANT INT := 262144;
  c_writes_per_day  CONSTANT INT := 30;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'authentication required' USING ERRCODE = '42501';
  END IF;

  -- TeaserCache.cityKey: trimmed, lowercased, separators collapsed to '_'.
  IF p_city_key IS NULL
     OR char_length(p_city_key) NOT BETWEEN 1 AND 120
     OR p_city_key ~ '\s' THEN
    RAISE EXCEPTION 'invalid city key' USING ERRCODE = '22023';
  END IF;

  IF p_teasers IS NULL
     OR jsonb_typeof(p_teasers) <> 'array'
     OR octet_length(p_teasers::text) >= c_max_raw_bytes THEN
    RAISE EXCEPTION 'invalid teasers payload' USING ERRCODE = '22023';
  END IF;

  -- Every item is a PlanTeaser.toJson() object; this pool is shown to every
  -- user in the city and parsed by PlanTeaser.fromJson, so each item is
  -- rebuilt by sanitize_city_teaser (known keys, right JSON types, clamped
  -- text, safe links) and unusable ones are skipped. Keeps the first 12
  -- usable items that fit in 64 KB.
  WITH sanitized AS (
    SELECT public.sanitize_city_teaser(x.item) AS item, x.ord
      FROM jsonb_array_elements(p_teasers) WITH ORDINALITY AS x(item, ord)
  ), usable AS (
    SELECT s.item, s.ord
      FROM sanitized s
     WHERE s.item IS NOT NULL
     ORDER BY s.ord
     LIMIT c_max_teasers
  ), sized AS (
    -- Running size of the array text ("[", items, ", " separators, "]").
    SELECT u.ord, u.item,
           sum(octet_length(u.item::text) + 2) OVER (ORDER BY u.ord) AS bytes
      FROM usable u
  )
  -- Items past the size cap are dropped from the tail.
  SELECT jsonb_agg(z.item ORDER BY z.ord)
    INTO v_clean
    FROM sized z
   WHERE z.bytes < c_max_bytes;

  v_clean := public.strip_maps_api_key(v_clean);
  IF v_clean IS NULL OR jsonb_array_length(v_clean) = 0 THEN
    RAISE EXCEPTION 'invalid teasers payload: no usable teaser' USING ERRCODE = '22023';
  END IF;
  IF octet_length(v_clean::text) >= c_max_bytes THEN
    RAISE EXCEPTION 'invalid teasers payload: too large' USING ERRCODE = '22023';
  END IF;

  SELECT count(*) INTO v_writes
    FROM public.city_teasers
   WHERE updated_by = v_uid
     AND updated_at > now() - interval '1 day';
  IF v_writes >= c_writes_per_day THEN
    RAISE EXCEPTION 'teaser write limit reached' USING ERRCODE = 'P0001';
  END IF;

  INSERT INTO public.city_teasers AS ct
    (city_name, generation_date, teasers, updated_by, created_at, updated_at)
  VALUES
    (p_city_key, v_today, v_clean, v_uid, now(), now())
  ON CONFLICT (city_name, generation_date) DO UPDATE
    SET teasers    = EXCLUDED.teasers,
        updated_by = EXCLUDED.updated_by,
        updated_at = now()
    WHERE ct.updated_at < now() - interval '24 hours';

  -- Yesterday's pools for this city are never read again.
  DELETE FROM public.city_teasers
   WHERE city_name = p_city_key
     AND generation_date::date < v_today;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.upsert_city_teaser(TEXT, JSONB) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.upsert_city_teaser(TEXT, JSONB) TO authenticated;
