-- ============================================================
-- Travelino — Self-Curating Popular Tier (Phase 3)
-- ============================================================
-- When a user auto-pilots a plan for any city, we promote that generated plan
-- into plan_templates so the next person in that city sees it under "Trending
-- near you". Plans are deduped by city+theme so repeated generations converge on
-- one row and bump its popularity instead of piling up.

-- ────────────────────────────────────────────────────────────
-- 1. Dedup key
-- ────────────────────────────────────────────────────────────
-- Form: "{citySlug}:{themeBucket}", e.g. "lisbon:food". NULL for the curated
-- seed rows (they predate promotion and are exempt from the uniqueness rule).
ALTER TABLE public.plan_templates
  ADD COLUMN dedup_key TEXT;

CREATE UNIQUE INDEX idx_plan_templates_dedup
  ON public.plan_templates(dedup_key)
  WHERE dedup_key IS NOT NULL;

-- ────────────────────────────────────────────────────────────
-- 2. Promotion RPC
-- ────────────────────────────────────────────────────────────
-- SECURITY DEFINER so an authenticated user can promote a generated plan
-- without a general write policy on plan_templates (RLS only allows SELECT of
-- published rows). The dedup-upsert + adoption bump are atomic.
--
-- - If a row already exists for p_dedup_key: bump adoption_count (revealed
--   popularity), backfill the cover image if missing, and return its id. The
--   first/proven content is kept — we don't overwrite it.
-- - Otherwise insert a new published, AI-generated row with adoption_count = 1.
--
-- This RPC owns the adoption bump for the auto-pilot path. The Phase-1
-- bump_template_adoption INSERT trigger still serves the curated-adopt path
-- (where trips.template_id is set at insert time).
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
LANGUAGE plpgsql SECURITY DEFINER AS $$
DECLARE
  v_id UUID;
BEGIN
  IF p_dedup_key IS NULL OR p_dedup_key = '' THEN
    RAISE EXCEPTION 'dedup_key is required';
  END IF;

  SELECT id INTO v_id
    FROM public.plan_templates
    WHERE dedup_key = p_dedup_key;

  IF v_id IS NOT NULL THEN
    UPDATE public.plan_templates
      SET adoption_count  = adoption_count + 1,
          cover_image_url = COALESCE(cover_image_url, p_cover_image_url),
          updated_at      = now()
      WHERE id = v_id;
    RETURN v_id;
  END IF;

  INSERT INTO public.plan_templates (
    title, summary,
    hub_name, hub_lat, hub_lng, region,
    start_location_name, start_lat, start_lng,
    end_location_name, end_lat, end_lng,
    duration_days, distance_km, currency, tags, cover_image_url,
    ai_itinerary, stops,
    source, status, adoption_count, dedup_key
  ) VALUES (
    p_title, p_summary,
    p_hub_name, p_hub_lat, p_hub_lng, p_region,
    p_start_location_name, p_start_lat, p_start_lng,
    p_end_location_name, p_end_lat, p_end_lng,
    p_duration_days, p_distance_km, p_currency, COALESCE(p_tags, '{}'), p_cover_image_url,
    p_ai_itinerary, COALESCE(p_stops, '[]'::jsonb),
    'ai_generated', 'published', 1, p_dedup_key
  )
  RETURNING id INTO v_id;

  RETURN v_id;
END;
$$;

GRANT EXECUTE ON FUNCTION public.promote_plan_template(
  TEXT, TEXT, TEXT, DOUBLE PRECISION, DOUBLE PRECISION, TEXT,
  TEXT, DOUBLE PRECISION, DOUBLE PRECISION,
  TEXT, DOUBLE PRECISION, DOUBLE PRECISION,
  INT, DOUBLE PRECISION, TEXT, TEXT[], TEXT,
  JSONB, JSONB, TEXT
) TO authenticated;
