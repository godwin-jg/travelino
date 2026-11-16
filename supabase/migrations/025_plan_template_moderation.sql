-- ============================================================
-- Travelino — Plan template integrity + moderation hardening
-- ============================================================
-- 1. Popularity counters could be inflated without bound: every trips
--    INSERT with a template_id (insert/delete loop) and every transition into
--    'completed' (status toggling) bumped them, and promote_plan_template
--    bumped adoption_count on every call. Adoption and completion now count
--    once per (template, user), via a ledger.
-- 2. promote_plan_template accepted arbitrary content from any user, with no
--    attribution and no limit. It now records the caller as the promoter,
--    validates the payload, strips Maps API keys, rate-limits new rows per
--    user, and never touches a flagged row. The promoter is kept in a private
--    ledger (plan_template_promotions), NOT in plan_templates.author_id:
--    author_id is readable by every signed-in user, and on an auto-pilot plan
--    it would reveal which cities that user travels to.
-- 3. plan_templates_author_update (014) let authors PATCH any column (status,
--    counters, ratings, sort_order) of their rows, and re-publishing reset a
--    flagged plan to 'published'. Authors now edit only through
--    publish_community_template, which keeps flagged/rejected status, and a
--    guard trigger blocks client writes to moderation/counter columns.
-- 4. Reviews: the FOR ALL own-row policy let authors un-flag a review or
--    back-date created_at; delete + re-insert also reset moderation.
-- 5. Reports: three throwaway accounts could hide any plan, including the
--    curated seeds. Only reports from accounts older than a day count toward
--    auto-hiding, and only user-originated plans (community plans and
--    promoted auto-pilot plans) auto-hide.
-- 6. Published plans exposed the author's start point (often their GPS home)
--    and the itinerary's depart/arrive coordinates. The publish RPC now
--    coarsens/strips them server-side, and existing community rows are
--    back-filled.
-- 7. Community dedup keys were 'community:<uid>:<trip_id>', so every
--    published plan showed its trip id to every signed-in user — and the
--    trip id is the journal-photos folder of a still-public bucket. Keys are
--    now 'community:' + sha256(uid:trip_id); existing keys are rewritten.
--
-- Idempotent: safe to re-run.

-- ────────────────────────────────────────────────────────────
-- 0. Helpers (internal: not callable through the API)
-- ────────────────────────────────────────────────────────────
-- Removes Google Maps API keys (`key=AIza…`) from URLs. Place Photo URLs are
-- stored key-less; the app adds the key at download time.
CREATE OR REPLACE FUNCTION public.strip_maps_api_key(p_text TEXT)
RETURNS TEXT
LANGUAGE sql
IMMUTABLE
STRICT
SET search_path = ''
AS $$
  SELECT regexp_replace(
           regexp_replace(p_text, '\?key=AIza[0-9A-Za-z_-]+&', '?', 'g'),
           '[?&]key=AIza[0-9A-Za-z_-]+', '', 'g');
$$;

CREATE OR REPLACE FUNCTION public.strip_maps_api_key(p_json JSONB)
RETURNS JSONB
LANGUAGE sql
IMMUTABLE
STRICT
SET search_path = ''
AS $$
  SELECT public.strip_maps_api_key(p_json::text)::jsonb;
$$;

-- An image URL safe to show to every user: https on a known image host,
-- key-less. Anything else becomes NULL.
CREATE OR REPLACE FUNCTION public.safe_image_url(p_url TEXT)
RETURNS TEXT
LANGUAGE sql
IMMUTABLE
SET search_path = ''
AS $$
  SELECT CASE
    WHEN p_url IS NULL OR char_length(p_url) > 2048 THEN NULL
    WHEN p_url ~ ('^https://('
                  || 'maps\.googleapis\.com/maps/api/place/photo\?'
                  || '|places\.googleapis\.com/'
                  || '|([a-z0-9-]+\.)*unsplash\.com/'
                  || '|([a-z0-9-]+\.)*googleusercontent\.com/'
                  || ')')
      THEN public.strip_maps_api_key(p_url)
  END;
$$;

-- Whether a start/end label is the device's GPS position rather than a place
-- picked from search (mirrors PlanPrivacy.isGpsLabel in the app).
CREATE OR REPLACE FUNCTION public.is_gps_location_label(p_name TEXT)
RETURNS BOOLEAN
LANGUAGE sql
IMMUTABLE
SET search_path = ''
AS $$
  SELECT p_name IS NULL
      OR btrim(p_name) = ''
      OR p_name ~* '\m(current|my) location\M';
$$;

-- Publishable copy of an itinerary: drops the author's private
-- custom_narrative and the coordinates of depart/arrive events (the author's
-- origin, often home).
CREATE OR REPLACE FUNCTION public.sanitize_published_itinerary(p JSONB)
RETURNS JSONB
LANGUAGE sql
IMMUTABLE
SET search_path = ''
AS $$
  SELECT CASE
    WHEN p IS NULL OR jsonb_typeof(p) <> 'object' THEN p
    WHEN jsonb_typeof(p -> 'timeline') = 'array' THEN
      (p - 'custom_narrative')
      || jsonb_build_object('timeline', (
           SELECT COALESCE(jsonb_agg(
                    CASE
                      WHEN jsonb_typeof(x.e) = 'object'
                           AND x.e ->> 'type' IN ('depart', 'arrive')
                      THEN x.e - 'lat' - 'lng'
                      ELSE x.e
                    END
                    ORDER BY x.ord), '[]'::jsonb)
           FROM jsonb_array_elements(p -> 'timeline') WITH ORDINALITY AS x(e, ord)))
    ELSE p - 'custom_narrative'
  END;
$$;

-- dedup_key of a community plan. A one-way hash, so the public key doesn't
-- reveal the trip id (= the trip's journal-photos folder).
CREATE OR REPLACE FUNCTION public.community_dedup_key(p_uid UUID, p_trip_id UUID)
RETURNS TEXT
LANGUAGE sql
IMMUTABLE
STRICT
SET search_path = ''
AS $$
  SELECT 'community:'
      || encode(pg_catalog.sha256(convert_to(p_uid::text || ':' || p_trip_id::text, 'UTF8')), 'hex');
$$;

REVOKE EXECUTE ON FUNCTION public.strip_maps_api_key(TEXT) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.strip_maps_api_key(JSONB) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.safe_image_url(TEXT) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.is_gps_location_label(TEXT) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.sanitize_published_itinerary(JSONB) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.community_dedup_key(UUID, UUID) FROM PUBLIC, anon, authenticated;

-- ────────────────────────────────────────────────────────────
-- 1. Engagement ledger: one adoption + one completion per user per template
-- ────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.plan_template_engagements (
  template_id  UUID NOT NULL REFERENCES public.plan_templates(id) ON DELETE CASCADE,
  user_id      UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  adopted_at   TIMESTAMPTZ,
  completed_at TIMESTAMPTZ,
  PRIMARY KEY (template_id, user_id)
);

CREATE INDEX IF NOT EXISTS idx_plan_template_engagements_user
  ON public.plan_template_engagements(user_id);

-- Written only by the SECURITY DEFINER counter functions below.
ALTER TABLE public.plan_template_engagements ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.plan_template_engagements FROM anon, authenticated;

-- Past adopters/completers must not count again. Counters themselves are
-- left as they are.
INSERT INTO public.plan_template_engagements
  (template_id, user_id, adopted_at, completed_at)
SELECT tr.template_id,
       tr.user_id,
       min(tr.created_at),
       min(COALESCE(tr.completed_at, tr.updated_at))
         FILTER (WHERE tr.status = 'completed')
FROM public.trips tr
WHERE tr.template_id IS NOT NULL
GROUP BY tr.template_id, tr.user_id
ON CONFLICT (template_id, user_id) DO NOTHING;

-- Records that p_user_id adopted p_template_id; bumps adoption_count only the
-- first time. Returns whether it counted.
CREATE OR REPLACE FUNCTION public.record_template_adoption(
  p_template_id UUID,
  p_user_id     UUID
)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  INSERT INTO public.plan_template_engagements AS e (template_id, user_id, adopted_at)
  VALUES (p_template_id, p_user_id, now())
  ON CONFLICT (template_id, user_id) DO UPDATE
    SET adopted_at = now()
    WHERE e.adopted_at IS NULL;
  IF NOT FOUND THEN
    RETURN false;
  END IF;

  UPDATE public.plan_templates
     SET adoption_count = adoption_count + 1
   WHERE id = p_template_id;
  RETURN true;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.record_template_adoption(UUID, UUID) FROM PUBLIC, anon, authenticated;

-- Same trigger bindings as 007 (CREATE OR REPLACE keeps them).
CREATE OR REPLACE FUNCTION public.bump_template_adoption()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NEW.template_id IS NOT NULL THEN
    PERFORM public.record_template_adoption(NEW.template_id, NEW.user_id);
  END IF;
  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.bump_template_completion()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NEW.template_id IS NOT NULL
     AND NEW.status = 'completed'
     AND COALESCE(OLD.status, '') <> 'completed' THEN
    -- Credited to the trip owner, once per template.
    INSERT INTO public.plan_template_engagements AS e (template_id, user_id, completed_at)
    VALUES (NEW.template_id, NEW.user_id, now())
    ON CONFLICT (template_id, user_id) DO UPDATE
      SET completed_at = now()
      WHERE e.completed_at IS NULL;
    IF FOUND THEN
      UPDATE public.plan_templates
         SET completion_count = completion_count + 1
       WHERE id = NEW.template_id;
    END IF;
  END IF;
  RETURN NEW;
END;
$$;

-- ────────────────────────────────────────────────────────────
-- 2. promote_plan_template (auto-pilot → "Trending near you")
-- ────────────────────────────────────────────────────────────
-- Who promoted each auto-pilot plan: for the rate limit, report checks and
-- moderation. Private (service role / dashboard only). The row outlives the
-- promoter's account (promoted_by → NULL) so the plan stays reportable.
CREATE TABLE IF NOT EXISTS public.plan_template_promotions (
  template_id UUID PRIMARY KEY REFERENCES public.plan_templates(id) ON DELETE CASCADE,
  promoted_by UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_plan_template_promotions_promoter
  ON public.plan_template_promotions(promoted_by, created_at);

ALTER TABLE public.plan_template_promotions ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.plan_template_promotions FROM anon, authenticated;

-- An earlier draft of this migration stored the promoter in author_id. Move
-- any such attribution to the ledger. (Seeds and pre-025 promotions have no
-- author_id and are left alone.)
INSERT INTO public.plan_template_promotions (template_id, promoted_by, created_at)
SELECT id, author_id, created_at
  FROM public.plan_templates
 WHERE source = 'ai_generated' AND author_id IS NOT NULL
ON CONFLICT (template_id) DO NOTHING;

UPDATE public.plan_templates
   SET author_id = NULL
 WHERE source = 'ai_generated' AND author_id IS NOT NULL;

-- Same signature as 010/011.
CREATE OR REPLACE FUNCTION public.promote_plan_template(
  p_title             TEXT,
  p_summary           TEXT,
  p_hub_name          TEXT,
  p_hub_lat           DOUBLE PRECISION,
  p_hub_lng           DOUBLE PRECISION,
  p_region            TEXT,
  p_start_location_name TEXT,
  p_start_lat         DOUBLE PRECISION,
  p_start_lng         DOUBLE PRECISION,
  p_end_location_name TEXT,
  p_end_lat           DOUBLE PRECISION,
  p_end_lng           DOUBLE PRECISION,
  p_duration_days     INT,
  p_distance_km       DOUBLE PRECISION,
  p_currency          TEXT,
  p_tags              TEXT[],
  p_cover_image_url   TEXT,
  p_ai_itinerary      JSONB,
  p_stops             JSONB,
  p_dedup_key         TEXT
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid     UUID := auth.uid();
  v_id      UUID;
  v_status  TEXT;
  v_recent  INT;
  c_new_rows_per_day CONSTANT INT := 10;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'authentication required' USING ERRCODE = '42501';
  END IF;

  -- Runtime keys are "<citySlug>:<themeBucket>". "community:<hash>" and
  -- "seed:<slug>" belong to publish_community_template and the seed
  -- migrations.
  IF p_dedup_key IS NULL
     OR p_dedup_key !~ '^[^:[:space:]]{1,80}:[a-z_]{1,24}$'
     OR split_part(p_dedup_key, ':', 1) IN ('community', 'seed') THEN
    RAISE EXCEPTION 'invalid dedup_key' USING ERRCODE = '22023';
  END IF;

  SELECT id, status INTO v_id, v_status
    FROM public.plan_templates
   WHERE dedup_key = p_dedup_key;

  IF v_id IS NOT NULL THEN
    -- Existing city+theme plan: one adoption per user, ever. The first
    -- content is kept; only a missing cover is backfilled. Flagged/rejected
    -- rows are left untouched.
    IF v_status = 'published' THEN
      PERFORM public.record_template_adoption(v_id, v_uid);
      UPDATE public.plan_templates
         SET cover_image_url = public.safe_image_url(p_cover_image_url)
       WHERE id = v_id
         AND cover_image_url IS NULL
         AND public.safe_image_url(p_cover_image_url) IS NOT NULL;
    END IF;
    RETURN v_id;
  END IF;

  -- New row: validate the client-built content.
  IF p_title IS NULL OR char_length(btrim(p_title)) NOT BETWEEN 1 AND 120
     OR char_length(COALESCE(p_summary, '')) > 600
     OR p_hub_name IS NULL OR char_length(btrim(p_hub_name)) NOT BETWEEN 1 AND 200
     OR char_length(COALESCE(p_region, '')) > 120
     OR char_length(COALESCE(p_start_location_name, '')) > 200
     OR char_length(COALESCE(p_end_location_name, '')) > 200
     OR char_length(COALESCE(p_currency, '')) > 8
     OR p_hub_lat   IS NULL OR p_hub_lat   NOT BETWEEN -90 AND 90
     OR p_hub_lng   IS NULL OR p_hub_lng   NOT BETWEEN -180 AND 180
     OR p_start_lat IS NULL OR p_start_lat NOT BETWEEN -90 AND 90
     OR p_start_lng IS NULL OR p_start_lng NOT BETWEEN -180 AND 180
     OR p_end_lat   IS NULL OR p_end_lat   NOT BETWEEN -90 AND 90
     OR p_end_lng   IS NULL OR p_end_lng   NOT BETWEEN -180 AND 180
     OR COALESCE(p_duration_days, 1) NOT BETWEEN 1 AND 60
     OR COALESCE(cardinality(p_tags), 0) > 12
     OR (p_ai_itinerary IS NOT NULL
         AND (jsonb_typeof(p_ai_itinerary) <> 'object'
              OR octet_length(p_ai_itinerary::text) > 262144))
     OR (p_stops IS NOT NULL
         AND (jsonb_typeof(p_stops) <> 'array'
              OR jsonb_array_length(p_stops) > 40
              OR octet_length(p_stops::text) > 65536)) THEN
    RAISE EXCEPTION 'invalid plan content' USING ERRCODE = '22023';
  END IF;

  SELECT count(*) INTO v_recent
    FROM public.plan_template_promotions
   WHERE promoted_by = v_uid
     AND created_at > now() - interval '1 day';
  IF v_recent >= c_new_rows_per_day THEN
    RAISE EXCEPTION 'promotion rate limit reached' USING ERRCODE = 'P0001';
  END IF;

  INSERT INTO public.plan_templates (
    title, summary,
    hub_name, hub_lat, hub_lng, region,
    start_location_name, start_lat, start_lng,
    end_location_name, end_lat, end_lng,
    duration_days, distance_km, currency, tags, cover_image_url,
    ai_itinerary, stops,
    source, author_id, status, adoption_count, dedup_key
  ) VALUES (
    btrim(p_title), p_summary,
    btrim(p_hub_name), p_hub_lat, p_hub_lng, p_region,
    p_start_location_name, p_start_lat, p_start_lng,
    p_end_location_name, p_end_lat, p_end_lng,
    p_duration_days, p_distance_km, p_currency, COALESCE(p_tags, '{}'),
    public.safe_image_url(p_cover_image_url),
    public.sanitize_published_itinerary(public.strip_maps_api_key(p_ai_itinerary)),
    COALESCE(public.strip_maps_api_key(p_stops), '[]'::jsonb),
    -- No public author: the promoter goes to the private ledger below.
    'ai_generated', NULL, 'published', 0, p_dedup_key
  )
  ON CONFLICT (dedup_key) WHERE dedup_key IS NOT NULL DO NOTHING
  RETURNING id INTO v_id;

  IF v_id IS NULL THEN
    -- Lost a race with a concurrent promotion of the same city+theme.
    SELECT id INTO v_id FROM public.plan_templates WHERE dedup_key = p_dedup_key;
  ELSE
    INSERT INTO public.plan_template_promotions (template_id, promoted_by)
    VALUES (v_id, v_uid)
    ON CONFLICT (template_id) DO NOTHING;
  END IF;

  PERFORM public.record_template_adoption(v_id, v_uid);
  RETURN v_id;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.promote_plan_template(
  TEXT, TEXT, TEXT, DOUBLE PRECISION, DOUBLE PRECISION, TEXT,
  TEXT, DOUBLE PRECISION, DOUBLE PRECISION,
  TEXT, DOUBLE PRECISION, DOUBLE PRECISION,
  INT, DOUBLE PRECISION, TEXT, TEXT[], TEXT,
  JSONB, JSONB, TEXT
) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.promote_plan_template(
  TEXT, TEXT, TEXT, DOUBLE PRECISION, DOUBLE PRECISION, TEXT,
  TEXT, DOUBLE PRECISION, DOUBLE PRECISION,
  TEXT, DOUBLE PRECISION, DOUBLE PRECISION,
  INT, DOUBLE PRECISION, TEXT, TEXT[], TEXT,
  JSONB, JSONB, TEXT
) TO authenticated;

-- ────────────────────────────────────────────────────────────
-- 3. Community plans: edits only through the publish RPC
-- ────────────────────────────────────────────────────────────
DROP POLICY IF EXISTS plan_templates_author_update ON public.plan_templates;

-- Authors may take down their live plans, but not a flagged/rejected one:
-- deleting and re-publishing would wipe its reports.
DROP POLICY IF EXISTS plan_templates_author_delete ON public.plan_templates;
CREATE POLICY plan_templates_author_delete ON public.plan_templates
  FOR DELETE TO authenticated
  USING (
    author_id = (SELECT auth.uid())
    AND source = 'community'
    AND status IN ('published', 'draft')
  );

-- Defense in depth if a client UPDATE policy is ever added back: moderation,
-- attribution and popularity columns are server-managed.
CREATE OR REPLACE FUNCTION public.guard_plan_template_update()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF current_user IN ('anon', 'authenticated')
     AND (NEW.status           IS DISTINCT FROM OLD.status
       OR NEW.source           IS DISTINCT FROM OLD.source
       OR NEW.author_id        IS DISTINCT FROM OLD.author_id
       OR NEW.dedup_key        IS DISTINCT FROM OLD.dedup_key
       OR NEW.adoption_count   IS DISTINCT FROM OLD.adoption_count
       OR NEW.completion_count IS DISTINCT FROM OLD.completion_count
       OR NEW.rating_avg       IS DISTINCT FROM OLD.rating_avg
       OR NEW.rating_count     IS DISTINCT FROM OLD.rating_count
       OR NEW.upvotes          IS DISTINCT FROM OLD.upvotes
       OR NEW.save_count       IS DISTINCT FROM OLD.save_count
       OR NEW.review_count     IS DISTINCT FROM OLD.review_count
       OR NEW.sort_order       IS DISTINCT FROM OLD.sort_order
       OR NEW.created_at       IS DISTINCT FROM OLD.created_at) THEN
    RAISE EXCEPTION 'moderation and popularity fields are server-managed'
      USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_plan_templates_guard_update ON public.plan_templates;
CREATE TRIGGER trg_plan_templates_guard_update
  BEFORE UPDATE ON public.plan_templates
  FOR EACH ROW EXECUTE FUNCTION public.guard_plan_template_update();

-- Same signature as 014. Changes: attribution/ownership as before, plus
-- server-side privacy (start coarsened to 0.1°, GPS-labelled endpoints
-- coarsened, depart/arrive coordinates and custom_narrative stripped, Maps
-- keys removed), payload limits, a daily cap on new plans, and re-publishing
-- no longer clears a flagged/rejected status.
CREATE OR REPLACE FUNCTION public.publish_community_template(
  p_trip_id           UUID,
  p_title             TEXT,
  p_summary           TEXT,
  p_hub_name          TEXT,
  p_hub_lat           DOUBLE PRECISION,
  p_hub_lng           DOUBLE PRECISION,
  p_start_location_name TEXT,
  p_start_lat         DOUBLE PRECISION,
  p_start_lng         DOUBLE PRECISION,
  p_end_location_name TEXT,
  p_end_lat           DOUBLE PRECISION,
  p_end_lng           DOUBLE PRECISION,
  p_duration_days     INT,
  p_distance_km       DOUBLE PRECISION,
  p_currency          TEXT,
  p_tags              TEXT[],
  p_cover_image_url   TEXT,
  p_ai_itinerary      JSONB,
  p_stops             JSONB
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid       UUID := auth.uid();
  v_dedup_key TEXT;
  v_id        UUID;
  v_recent    INT;
  v_start_lat DOUBLE PRECISION;
  v_start_lng DOUBLE PRECISION;
  v_end_lat   DOUBLE PRECISION;
  v_end_lng   DOUBLE PRECISION;
  v_itinerary JSONB;
  v_stops     JSONB;
  v_cover     TEXT;
  c_new_plans_per_day CONSTANT INT := 10;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'authentication required';
  END IF;

  -- The trip being published must belong to the caller.
  IF NOT EXISTS (
    SELECT 1 FROM public.trips WHERE id = p_trip_id AND user_id = v_uid
  ) THEN
    RAISE EXCEPTION 'trip not found or not owned by caller';
  END IF;

  IF p_title IS NULL OR btrim(p_title) = '' THEN
    RAISE EXCEPTION 'title is required';
  END IF;

  IF char_length(btrim(p_title)) > 120
     OR char_length(COALESCE(p_summary, '')) > 1000
     OR p_hub_name IS NULL OR char_length(btrim(p_hub_name)) NOT BETWEEN 1 AND 200
     OR char_length(COALESCE(p_start_location_name, '')) > 200
     OR char_length(COALESCE(p_end_location_name, '')) > 200
     OR char_length(COALESCE(p_currency, '')) > 8
     OR p_hub_lat   IS NULL OR p_hub_lat   NOT BETWEEN -90 AND 90
     OR p_hub_lng   IS NULL OR p_hub_lng   NOT BETWEEN -180 AND 180
     OR p_start_lat IS NULL OR p_start_lat NOT BETWEEN -90 AND 90
     OR p_start_lng IS NULL OR p_start_lng NOT BETWEEN -180 AND 180
     OR p_end_lat   IS NULL OR p_end_lat   NOT BETWEEN -90 AND 90
     OR p_end_lng   IS NULL OR p_end_lng   NOT BETWEEN -180 AND 180
     OR COALESCE(cardinality(p_tags), 0) > 12
     OR (p_ai_itinerary IS NOT NULL
         AND (jsonb_typeof(p_ai_itinerary) <> 'object'
              OR octet_length(p_ai_itinerary::text) > 262144))
     OR (p_stops IS NOT NULL
         AND (jsonb_typeof(p_stops) <> 'array'
              OR jsonb_array_length(p_stops) > 60
              OR octet_length(p_stops::text) > 131072)) THEN
    RAISE EXCEPTION 'invalid plan content' USING ERRCODE = '22023';
  END IF;

  -- Never publish a precise start: it is usually where the author lives.
  -- 0.1° (~11 km) matches PlanPrivacy.coarse in the app. A GPS-labelled end
  -- (a round trip back home) is coarsened the same way.
  v_start_lat := round(p_start_lat::numeric, 1);
  v_start_lng := round(p_start_lng::numeric, 1);
  IF public.is_gps_location_label(p_end_location_name) THEN
    v_end_lat := round(p_end_lat::numeric, 1);
    v_end_lng := round(p_end_lng::numeric, 1);
  ELSE
    v_end_lat := p_end_lat;
    v_end_lng := p_end_lng;
  END IF;
  v_itinerary := public.sanitize_published_itinerary(
                   public.strip_maps_api_key(p_ai_itinerary));
  v_stops := COALESCE(public.strip_maps_api_key(p_stops), '[]'::jsonb);
  v_cover := public.safe_image_url(p_cover_image_url);

  v_dedup_key := public.community_dedup_key(v_uid, p_trip_id);

  SELECT id INTO v_id
    FROM public.plan_templates
    WHERE dedup_key = v_dedup_key;

  IF v_id IS NOT NULL THEN
    UPDATE public.plan_templates SET
      title               = btrim(p_title),
      summary             = p_summary,
      hub_name            = btrim(p_hub_name),
      hub_lat             = p_hub_lat,
      hub_lng             = p_hub_lng,
      start_location_name = p_start_location_name,
      start_lat           = v_start_lat,
      start_lng           = v_start_lng,
      end_location_name   = p_end_location_name,
      end_lat             = v_end_lat,
      end_lng             = v_end_lng,
      duration_days       = p_duration_days,
      distance_km         = p_distance_km,
      currency            = p_currency,
      tags                = COALESCE(p_tags, '{}'),
      cover_image_url     = v_cover,
      ai_itinerary        = v_itinerary,
      stops               = v_stops,
      -- A flagged or rejected plan stays hidden until a moderator acts.
      status              = CASE WHEN status IN ('flagged', 'rejected')
                                 THEN status ELSE 'published' END,
      updated_at          = now()
      WHERE id = v_id;
    RETURN v_id;
  END IF;

  SELECT count(*) INTO v_recent
    FROM public.plan_templates
   WHERE author_id = v_uid
     AND source = 'community'
     AND created_at > now() - interval '1 day';
  IF v_recent >= c_new_plans_per_day THEN
    RAISE EXCEPTION 'publish rate limit reached' USING ERRCODE = 'P0001';
  END IF;

  INSERT INTO public.plan_templates (
    title, summary,
    hub_name, hub_lat, hub_lng, region,
    start_location_name, start_lat, start_lng,
    end_location_name, end_lat, end_lng,
    duration_days, distance_km, currency, tags, cover_image_url,
    ai_itinerary, stops,
    source, author_id, status, dedup_key
  ) VALUES (
    btrim(p_title), p_summary,
    btrim(p_hub_name), p_hub_lat, p_hub_lng, NULL,
    p_start_location_name, v_start_lat, v_start_lng,
    p_end_location_name, v_end_lat, v_end_lng,
    p_duration_days, p_distance_km, p_currency, COALESCE(p_tags, '{}'), v_cover,
    v_itinerary, v_stops,
    'community', v_uid, 'published', v_dedup_key
  )
  RETURNING id INTO v_id;

  RETURN v_id;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.publish_community_template(
  UUID, TEXT, TEXT, TEXT, DOUBLE PRECISION, DOUBLE PRECISION,
  TEXT, DOUBLE PRECISION, DOUBLE PRECISION,
  TEXT, DOUBLE PRECISION, DOUBLE PRECISION,
  INT, DOUBLE PRECISION, TEXT, TEXT[], TEXT, JSONB, JSONB
) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.publish_community_template(
  UUID, TEXT, TEXT, TEXT, DOUBLE PRECISION, DOUBLE PRECISION,
  TEXT, DOUBLE PRECISION, DOUBLE PRECISION,
  TEXT, DOUBLE PRECISION, DOUBLE PRECISION,
  INT, DOUBLE PRECISION, TEXT, TEXT[], TEXT, JSONB, JSONB
) TO authenticated;

-- Back-fill: existing community plans get the same treatment.
UPDATE public.plan_templates
   SET start_lat    = round(start_lat::numeric, 1),
       start_lng    = round(start_lng::numeric, 1),
       end_lat      = CASE WHEN public.is_gps_location_label(end_location_name)
                           THEN round(end_lat::numeric, 1) ELSE end_lat END,
       end_lng      = CASE WHEN public.is_gps_location_label(end_location_name)
                           THEN round(end_lng::numeric, 1) ELSE end_lng END,
       ai_itinerary = public.sanitize_published_itinerary(ai_itinerary)
 WHERE source = 'community';

-- Old 'community:<uid>:<trip_id>' keys → the hashed form, so re-publishing
-- the same trip still updates its plan in place.
UPDATE public.plan_templates
   SET dedup_key = public.community_dedup_key(
                     split_part(dedup_key, ':', 2)::uuid,
                     split_part(dedup_key, ':', 3)::uuid)
 WHERE source = 'community'
   AND dedup_key ~* '^community:[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}:[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';

-- ────────────────────────────────────────────────────────────
-- 4. Reviews: authors edit the body only
-- ────────────────────────────────────────────────────────────
DROP POLICY IF EXISTS plan_template_reviews_own ON public.plan_template_reviews;

DROP POLICY IF EXISTS plan_template_reviews_insert_own ON public.plan_template_reviews;
CREATE POLICY plan_template_reviews_insert_own ON public.plan_template_reviews
  FOR INSERT TO authenticated
  WITH CHECK (user_id = (SELECT auth.uid()));

DROP POLICY IF EXISTS plan_template_reviews_update_own ON public.plan_template_reviews;
CREATE POLICY plan_template_reviews_update_own ON public.plan_template_reviews
  FOR UPDATE TO authenticated
  USING (user_id = (SELECT auth.uid()))
  WITH CHECK (user_id = (SELECT auth.uid()));

-- A flagged/removed review can't be deleted by its author: delete +
-- re-insert would wipe its reports and bring it back visible. (Account
-- deletion still removes it.)
DROP POLICY IF EXISTS plan_template_reviews_delete_own ON public.plan_template_reviews;
CREATE POLICY plan_template_reviews_delete_own ON public.plan_template_reviews
  FOR DELETE TO authenticated
  USING (user_id = (SELECT auth.uid()) AND status = 'visible');

CREATE OR REPLACE FUNCTION public.guard_plan_review_write()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF current_user NOT IN ('anon', 'authenticated') THEN
    RETURN NEW;
  END IF;

  IF TG_OP = 'INSERT' THEN
    NEW.status     := 'visible';
    NEW.created_at := now();
    NEW.updated_at := now();
    RETURN NEW;
  END IF;

  IF NEW.status      IS DISTINCT FROM OLD.status
     OR NEW.created_at  IS DISTINCT FROM OLD.created_at
     OR NEW.template_id IS DISTINCT FROM OLD.template_id
     OR NEW.user_id     IS DISTINCT FROM OLD.user_id THEN
    RAISE EXCEPTION 'review moderation fields are server-managed'
      USING ERRCODE = '42501';
  END IF;
  NEW.updated_at := now();
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_plan_reviews_guard_write ON public.plan_template_reviews;
CREATE TRIGGER trg_plan_reviews_guard_write
  BEFORE INSERT OR UPDATE ON public.plan_template_reviews
  FOR EACH ROW EXECUTE FUNCTION public.guard_plan_review_write();

-- ────────────────────────────────────────────────────────────
-- 5. Reports: resist throwaway accounts
-- ────────────────────────────────────────────────────────────
-- Every report is recorded (for manual review), but only reports from
-- accounts at least a day old count toward the auto-hide threshold, and
-- curated plans (seeds/editorial: no author and no promoter) are never
-- auto-hidden. A promoter may report the AI content of a plan they promoted
-- (they didn't write it, and the app can't tell them apart).
CREATE OR REPLACE FUNCTION public.report_plan_template(
  p_template_id UUID,
  p_reason      TEXT DEFAULT NULL
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid       UUID := auth.uid();
  v_author    UUID;
  v_promoted  BOOLEAN;
  v_count     INT;
  c_threshold CONSTANT INT := 3;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'authentication required';
  END IF;

  SELECT t.author_id, (pr.template_id IS NOT NULL)
    INTO v_author, v_promoted
    FROM public.plan_templates t
    LEFT JOIN public.plan_template_promotions pr ON pr.template_id = t.id
   WHERE t.id = p_template_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'template not found';
  END IF;
  IF v_author = v_uid THEN
    RAISE EXCEPTION 'cannot report your own plan';
  END IF;

  INSERT INTO public.plan_template_reports (template_id, reporter_id, reason)
  VALUES (p_template_id, v_uid, left(p_reason, 500))
  ON CONFLICT (template_id, reporter_id)
    DO UPDATE SET reason = EXCLUDED.reason, created_at = now();

  IF v_author IS NULL AND NOT v_promoted THEN
    RETURN;
  END IF;

  SELECT count(*) INTO v_count
    FROM public.plan_template_reports r
    JOIN public.profiles p ON p.id = r.reporter_id
   WHERE r.template_id = p_template_id
     AND p.created_at <= now() - interval '1 day';

  IF v_count >= c_threshold THEN
    UPDATE public.plan_templates
      SET status = 'flagged', updated_at = now()
      WHERE id = p_template_id AND status = 'published';
  END IF;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.report_plan_template(UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.report_plan_template(UUID, TEXT) TO authenticated;

CREATE OR REPLACE FUNCTION public.report_plan_review(
  p_review_id UUID,
  p_reason    TEXT DEFAULT NULL
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid       UUID := auth.uid();
  v_author    UUID;
  v_count     INT;
  c_threshold CONSTANT INT := 3;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'authentication required';
  END IF;

  SELECT user_id INTO v_author
    FROM public.plan_template_reviews WHERE id = p_review_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'review not found';
  END IF;
  IF v_author = v_uid THEN
    RAISE EXCEPTION 'cannot report your own review';
  END IF;

  INSERT INTO public.plan_template_review_reports (review_id, reporter_id, reason)
  VALUES (p_review_id, v_uid, left(p_reason, 500))
  ON CONFLICT (review_id, reporter_id)
    DO UPDATE SET reason = EXCLUDED.reason, created_at = now();

  SELECT count(*) INTO v_count
    FROM public.plan_template_review_reports r
    JOIN public.profiles p ON p.id = r.reporter_id
   WHERE r.review_id = p_review_id
     AND p.created_at <= now() - interval '1 day';

  IF v_count >= c_threshold THEN
    UPDATE public.plan_template_reviews
      SET status = 'flagged', updated_at = now()
      WHERE id = p_review_id AND status = 'visible';
  END IF;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.report_plan_review(UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.report_plan_review(UUID, TEXT) TO authenticated;
