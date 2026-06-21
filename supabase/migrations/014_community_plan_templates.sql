-- ============================================================
-- Travelino — Community Plan Templates (Phase 2)
-- ============================================================
-- Lets a signed-in user publish one of their own trips into the shared
-- "Trending near you" carousel as a community template. The plan_templates
-- table was built for this from day one: `source = 'community'`,
-- `author_id`, and a moderation `status`.
--
-- Moderation model: POST-moderation. A published community plan is visible
-- immediately (so the section fills from real plans), but anyone can report
-- it, and a plan auto-hides (status -> 'flagged') once it crosses a small
-- distinct-report threshold. To switch to PRE-moderation later, change the
-- inserted status in publish_community_template from 'published' to 'draft'
-- and approve rows out of band.

-- ────────────────────────────────────────────────────────────
-- 1. Reports table
-- ────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.plan_template_reports (
  id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  template_id  UUID NOT NULL REFERENCES public.plan_templates(id) ON DELETE CASCADE,
  reporter_id  UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  reason       TEXT,
  created_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
  -- One report per user per template (re-reporting just updates the reason).
  UNIQUE (template_id, reporter_id)
);

CREATE INDEX IF NOT EXISTS idx_plan_template_reports_template
  ON public.plan_template_reports(template_id);

ALTER TABLE public.plan_template_reports ENABLE ROW LEVEL SECURITY;

-- A user may insert/update/read only their own reports. They never see who
-- else reported. Moderation logic runs in a SECURITY DEFINER function below.
CREATE POLICY plan_template_reports_own ON public.plan_template_reports
  FOR ALL
  USING (reporter_id = auth.uid())
  WITH CHECK (reporter_id = auth.uid());

-- ────────────────────────────────────────────────────────────
-- 2. Author-scoped RLS on plan_templates
-- ────────────────────────────────────────────────────────────
-- Existing policy (007) lets anyone read 'published' rows. Add:
--   * authors can read their OWN rows in any status (to see a flagged plan),
--   * authors can update/delete their OWN community rows (edit / take down).
CREATE POLICY plan_templates_author_read ON public.plan_templates
  FOR SELECT USING (author_id = auth.uid());

CREATE POLICY plan_templates_author_update ON public.plan_templates
  FOR UPDATE
  USING (author_id = auth.uid() AND source = 'community')
  WITH CHECK (author_id = auth.uid() AND source = 'community');

CREATE POLICY plan_templates_author_delete ON public.plan_templates
  FOR DELETE
  USING (author_id = auth.uid() AND source = 'community');

-- ────────────────────────────────────────────────────────────
-- 3. publish_community_template RPC
-- ────────────────────────────────────────────────────────────
-- Publishes the caller's trip as a community template. Idempotent per
-- (author, trip): re-publishing the same trip updates the existing row
-- instead of creating duplicates, and resets it to 'published' so an author
-- can re-submit after fixing a flagged plan.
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
LANGUAGE plpgsql SECURITY DEFINER AS $$
DECLARE
  v_uid       UUID := auth.uid();
  v_dedup_key TEXT;
  v_id        UUID;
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

  v_dedup_key := 'community:' || v_uid::text || ':' || p_trip_id::text;

  SELECT id INTO v_id
    FROM public.plan_templates
    WHERE dedup_key = v_dedup_key;

  IF v_id IS NOT NULL THEN
    UPDATE public.plan_templates SET
      title               = p_title,
      summary             = p_summary,
      hub_name            = p_hub_name,
      hub_lat             = p_hub_lat,
      hub_lng             = p_hub_lng,
      start_location_name = p_start_location_name,
      start_lat           = p_start_lat,
      start_lng           = p_start_lng,
      end_location_name   = p_end_location_name,
      end_lat             = p_end_lat,
      end_lng             = p_end_lng,
      duration_days       = p_duration_days,
      distance_km         = p_distance_km,
      currency            = p_currency,
      tags                = COALESCE(p_tags, '{}'),
      cover_image_url     = p_cover_image_url,
      ai_itinerary        = p_ai_itinerary,
      stops               = COALESCE(p_stops, '[]'::jsonb),
      status              = 'published',
      updated_at          = now()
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
    source, author_id, status, dedup_key
  ) VALUES (
    p_title, p_summary,
    p_hub_name, p_hub_lat, p_hub_lng, NULL,
    p_start_location_name, p_start_lat, p_start_lng,
    p_end_location_name, p_end_lat, p_end_lng,
    p_duration_days, p_distance_km, p_currency, COALESCE(p_tags, '{}'), p_cover_image_url,
    p_ai_itinerary, COALESCE(p_stops, '[]'::jsonb),
    'community', v_uid, 'published', v_dedup_key
  )
  RETURNING id INTO v_id;

  RETURN v_id;
END;
$$;

-- ────────────────────────────────────────────────────────────
-- 4. report_plan_template RPC (post-moderation)
-- ────────────────────────────────────────────────────────────
-- Records a report and auto-hides the plan once it has been reported by
-- enough distinct users. Authors cannot report their own plans. Threshold is
-- intentionally low for an early community; raise it as volume grows.
CREATE OR REPLACE FUNCTION public.report_plan_template(
  p_template_id UUID,
  p_reason      TEXT DEFAULT NULL
)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER AS $$
DECLARE
  v_uid       UUID := auth.uid();
  v_author    UUID;
  v_count     INT;
  c_threshold CONSTANT INT := 3;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'authentication required';
  END IF;

  SELECT author_id INTO v_author
    FROM public.plan_templates WHERE id = p_template_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'template not found';
  END IF;
  IF v_author = v_uid THEN
    RAISE EXCEPTION 'cannot report your own plan';
  END IF;

  INSERT INTO public.plan_template_reports (template_id, reporter_id, reason)
  VALUES (p_template_id, v_uid, p_reason)
  ON CONFLICT (template_id, reporter_id)
    DO UPDATE SET reason = EXCLUDED.reason, created_at = now();

  SELECT count(*) INTO v_count
    FROM public.plan_template_reports
    WHERE template_id = p_template_id;

  IF v_count >= c_threshold THEN
    UPDATE public.plan_templates
      SET status = 'flagged', updated_at = now()
      WHERE id = p_template_id AND status = 'published';
  END IF;
END;
$$;

-- ────────────────────────────────────────────────────────────
-- 5. Lock execution to authenticated users only
-- ────────────────────────────────────────────────────────────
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

REVOKE EXECUTE ON FUNCTION public.report_plan_template(UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.report_plan_template(UUID, TEXT) TO authenticated;
