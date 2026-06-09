-- ============================================================
-- Travelino — Harden promote_plan_template (Phase 3 follow-up)
-- ============================================================
-- 010 created promote_plan_template as SECURITY DEFINER. Postgres grants EXECUTE
-- to PUBLIC by default on new functions, so the anon role (whose key ships in
-- the app) could call this insert and bypass RLS. This migration:
--   1. Cleans up a probe row created during verification.
--   2. Adds an in-function auth guard (defense in depth).
--   3. Restricts EXECUTE to authenticated only.

-- ────────────────────────────────────────────────────────────
-- 1. Remove the verification probe row
-- ────────────────────────────────────────────────────────────
DELETE FROM public.plan_templates WHERE dedup_key = '__probe__';

-- ────────────────────────────────────────────────────────────
-- 2. Re-create the function with an auth guard
-- ────────────────────────────────────────────────────────────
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
  -- Defense in depth: only signed-in users may promote, even if EXECUTE grants
  -- are ever misconfigured. SECURITY DEFINER still exposes the caller's JWT, so
  -- auth.uid() reflects the real caller (null for anon).
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'authentication required';
  END IF;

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

-- ────────────────────────────────────────────────────────────
-- 3. Lock execution to authenticated users only
-- ────────────────────────────────────────────────────────────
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
