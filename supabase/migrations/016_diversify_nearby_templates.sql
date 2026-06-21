-- ============================================================
-- Travelino — Diversify the "Trending near you" carousel
-- ============================================================
-- The original nearby_plan_templates (007) ordered purely by great-circle
-- distance, so a user whose corpus is dominated by one city (e.g. lots of
-- Bengaluru ai_generated rows) only ever saw that city. This recreates the RPC
-- to cap how many plans any single hub can contribute, so the carousel always
-- surfaces a variety of destinations — while staying distance-first.
--
-- The full, uncapped local list is still available via search_plan_templates
-- (the /plans/discover catalog, "Nearby" sort).

CREATE OR REPLACE FUNCTION public.nearby_plan_templates(
  p_lat   DOUBLE PRECISION DEFAULT NULL,
  p_lng   DOUBLE PRECISION DEFAULT NULL,
  p_limit INT DEFAULT 10
)
RETURNS SETOF public.plan_templates
LANGUAGE sql STABLE AS $$
  WITH ranked AS (
    SELECT
      t AS rec,
      CASE
        WHEN p_lat IS NULL OR p_lng IS NULL THEN NULL
        ELSE 6371 * acos(greatest(-1, least(1,
          cos(radians(p_lat)) * cos(radians(t.hub_lat)) *
          cos(radians(t.hub_lng) - radians(p_lng)) +
          sin(radians(p_lat)) * sin(radians(t.hub_lat)))))
      END AS dist_km,
      -- Best plan per hub first, so the cap keeps each city's strongest entries.
      row_number() OVER (
        PARTITION BY t.hub_name
        ORDER BY (t.adoption_count + t.completion_count) DESC,
                 t.sort_order DESC,
                 t.created_at DESC
      ) AS hub_rank
    FROM public.plan_templates t
    WHERE t.status = 'published'
  )
  SELECT (rec).*
  FROM ranked
  WHERE hub_rank <= 2          -- at most 2 plans per city in the carousel
  ORDER BY
    dist_km ASC NULLS LAST,    -- still nearest-first (popularity when no GPS)
    (rec).sort_order DESC,
    ((rec).adoption_count + (rec).completion_count) DESC,
    (rec).created_at DESC
  LIMIT greatest(1, p_limit);
$$;

-- CREATE OR REPLACE preserves the existing GRANTs from 007 (authenticated, anon).
