-- ============================================================
-- Travelino — Curated Plan Templates (Phase 1)
-- ============================================================
-- Pre-built, curated tourist plans surfaced on the home screen. Each row
-- carries a cached AI itinerary (same shape as trips.ai_itinerary). Users
-- "adopt" a template, which clones it into a personal trip. Popularity is
-- tracked automatically via adoption/completion counts maintained by triggers
-- on the trips table.

-- ────────────────────────────────────────────────────────────
-- 1. plan_templates
-- ────────────────────────────────────────────────────────────
CREATE TABLE public.plan_templates (
  id                  UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  title               TEXT NOT NULL,
  summary             TEXT,

  -- The city/area the plan is "near" — used for distance ranking on home.
  hub_name            TEXT NOT NULL,
  hub_lat             DOUBLE PRECISION NOT NULL,
  hub_lng             DOUBLE PRECISION NOT NULL,
  region              TEXT,

  -- The plan's canonical endpoints (mirror trips). Kept as-is on adopt so the
  -- cached itinerary stays valid; origin personalization is a later phase.
  start_location_name TEXT NOT NULL,
  start_lat           DOUBLE PRECISION NOT NULL,
  start_lng           DOUBLE PRECISION NOT NULL,
  end_location_name   TEXT NOT NULL,
  end_lat             DOUBLE PRECISION NOT NULL,
  end_lng             DOUBLE PRECISION NOT NULL,

  duration_days       INT,
  distance_km         DOUBLE PRECISION,
  currency            TEXT,
  tags                TEXT[] DEFAULT '{}',
  cover_image_url     TEXT,

  -- Cached AI itinerary, identical shape to trips.ai_itinerary.
  ai_itinerary        JSONB,
  -- Enriched anchor stops [{name,lat,lng,place_id,photo_url,category}] used to
  -- seed placeId/photo lookups when adopting. May be [] (e.g. hand-seed).
  stops               JSONB DEFAULT '[]',

  source              TEXT NOT NULL DEFAULT 'editorial'
                        CHECK (source IN ('editorial', 'ai_generated', 'community')),
  author_id           UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
  status              TEXT NOT NULL DEFAULT 'published'
                        CHECK (status IN ('draft', 'published', 'flagged', 'rejected')),

  -- Popularity signals (maintained by triggers on trips).
  adoption_count      INT NOT NULL DEFAULT 0,
  completion_count    INT NOT NULL DEFAULT 0,

  -- Reserved for Phase 2/3 (ratings, social proof). Unused in Phase 1.
  rating_avg          NUMERIC(3, 2),
  rating_count        INT NOT NULL DEFAULT 0,
  upvotes             INT NOT NULL DEFAULT 0,

  sort_order          INT DEFAULT 0,
  created_at          TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at          TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TRIGGER trg_plan_templates_updated_at
  BEFORE UPDATE ON public.plan_templates
  FOR EACH ROW EXECUTE FUNCTION public.update_updated_at();

CREATE INDEX idx_plan_templates_status ON public.plan_templates(status);
CREATE INDEX idx_plan_templates_region ON public.plan_templates(region);
CREATE INDEX idx_plan_templates_hub    ON public.plan_templates(hub_lat, hub_lng);

-- ────────────────────────────────────────────────────────────
-- 2. Link adopted trips back to their source template
-- ────────────────────────────────────────────────────────────
ALTER TABLE public.trips
  ADD COLUMN template_id UUID REFERENCES public.plan_templates(id) ON DELETE SET NULL;

CREATE INDEX idx_trips_template_id ON public.trips(template_id);

-- ────────────────────────────────────────────────────────────
-- 3. Popularity counters (server-side, via triggers on trips)
-- ────────────────────────────────────────────────────────────
-- SECURITY DEFINER so a normal user's insert/update on their own trip can
-- update the shared plan_templates row without a direct write policy.

CREATE OR REPLACE FUNCTION public.bump_template_adoption()
RETURNS TRIGGER AS $$
BEGIN
  IF NEW.template_id IS NOT NULL THEN
    UPDATE public.plan_templates
      SET adoption_count = adoption_count + 1
      WHERE id = NEW.template_id;
  END IF;
  RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

CREATE TRIGGER trg_trips_template_adoption
  AFTER INSERT ON public.trips
  FOR EACH ROW EXECUTE FUNCTION public.bump_template_adoption();

CREATE OR REPLACE FUNCTION public.bump_template_completion()
RETURNS TRIGGER AS $$
BEGIN
  IF NEW.template_id IS NOT NULL
     AND NEW.status = 'completed'
     AND COALESCE(OLD.status, '') <> 'completed' THEN
    UPDATE public.plan_templates
      SET completion_count = completion_count + 1
      WHERE id = NEW.template_id;
  END IF;
  RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

CREATE TRIGGER trg_trips_template_completion
  AFTER UPDATE ON public.trips
  FOR EACH ROW EXECUTE FUNCTION public.bump_template_completion();

-- ────────────────────────────────────────────────────────────
-- 4. Nearby ranking RPC
-- ────────────────────────────────────────────────────────────
-- Orders published templates by great-circle distance from (p_lat, p_lng),
-- with editorial boost and adoption as tie-breakers. Null location falls back
-- to a popularity ordering. Client computes display distance from hub coords.
CREATE OR REPLACE FUNCTION public.nearby_plan_templates(
  p_lat   DOUBLE PRECISION DEFAULT NULL,
  p_lng   DOUBLE PRECISION DEFAULT NULL,
  p_limit INT DEFAULT 10
)
RETURNS SETOF public.plan_templates
LANGUAGE sql STABLE AS $$
  SELECT *
  FROM public.plan_templates t
  WHERE t.status = 'published'
  ORDER BY
    CASE
      WHEN p_lat IS NULL OR p_lng IS NULL THEN 0
      ELSE 6371 * acos(greatest(-1, least(1,
        cos(radians(p_lat)) * cos(radians(t.hub_lat)) *
        cos(radians(t.hub_lng) - radians(p_lng)) +
        sin(radians(p_lat)) * sin(radians(t.hub_lat))
      )))
    END ASC,
    t.sort_order DESC,
    t.adoption_count DESC,
    t.created_at DESC
  LIMIT p_limit;
$$;

GRANT EXECUTE ON FUNCTION public.nearby_plan_templates(DOUBLE PRECISION, DOUBLE PRECISION, INT)
  TO authenticated, anon;

-- ────────────────────────────────────────────────────────────
-- 5. Row-Level Security
-- ────────────────────────────────────────────────────────────
ALTER TABLE public.plan_templates ENABLE ROW LEVEL SECURITY;

-- Anyone may read published templates. Writes happen via SQL migrations /
-- service role (which bypass RLS). Community authoring arrives in Phase 2.
CREATE POLICY plan_templates_read ON public.plan_templates
  FOR SELECT USING (status = 'published');
