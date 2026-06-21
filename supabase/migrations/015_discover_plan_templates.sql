-- ============================================================
-- Travelino — Plan discovery (search / filter / sort / paginate)
-- ============================================================
-- Powers the "browse all community plans" catalog. The plan_templates table
-- already carries everything we need (title, summary, hub_name, region, tags,
-- source, adoption/completion counts, author_id, created_at); this migration
-- adds the search indexes and a single flexible RPC the client paginates.

-- ────────────────────────────────────────────────────────────
-- 1. Search indexes
-- ────────────────────────────────────────────────────────────
-- Full-text over the human-readable fields. 'simple' (no stemming) keeps
-- place names like "Hampi" intact.
CREATE INDEX IF NOT EXISTS idx_plan_templates_fts
  ON public.plan_templates
  USING GIN (to_tsvector('simple',
    coalesce(title, '') || ' ' || coalesce(summary, '') || ' ' ||
    coalesce(hub_name, '') || ' ' || coalesce(region, '')));

-- Array membership for tag filters.
CREATE INDEX IF NOT EXISTS idx_plan_templates_tags_gin
  ON public.plan_templates USING GIN (tags);

-- Popularity / recency ordering.
CREATE INDEX IF NOT EXISTS idx_plan_templates_created_at
  ON public.plan_templates (created_at DESC);

-- ────────────────────────────────────────────────────────────
-- 2. search_plan_templates RPC
-- ────────────────────────────────────────────────────────────
-- Returns one JSONB object per matching published template, enriched with the
-- author's display name + avatar (LEFT JOIN profiles). JSONB avoids enumerating
-- every column and lets the client reuse PlanTemplate.fromJson directly.
--
--   p_query  : free text (title/summary/hub/region). '' or NULL = no text filter.
--   p_tags   : require ANY of these tags (array overlap). NULL/empty = no filter.
--   p_source : 'community' | 'editorial' | 'ai_generated'. NULL = all sources.
--   p_sort   : 'popular' | 'newest' | 'nearby' | 'relevance'.
--   p_lat/p_lng : required only for 'nearby'.
CREATE OR REPLACE FUNCTION public.search_plan_templates(
  p_query   TEXT DEFAULT NULL,
  p_tags    TEXT[] DEFAULT NULL,
  p_source  TEXT DEFAULT NULL,
  p_sort    TEXT DEFAULT 'popular',
  p_lat     DOUBLE PRECISION DEFAULT NULL,
  p_lng     DOUBLE PRECISION DEFAULT NULL,
  p_limit   INT DEFAULT 20,
  p_offset  INT DEFAULT 0
)
RETURNS SETOF JSONB
LANGUAGE sql STABLE AS $$
  SELECT to_jsonb(t)
       || jsonb_build_object(
            'author_name', pr.display_name,
            'author_avatar', pr.avatar_url
          )
  FROM public.plan_templates t
  LEFT JOIN public.profiles pr ON pr.id = t.author_id
  WHERE t.status = 'published'
    AND (p_source IS NULL OR t.source = p_source)
    AND (p_tags IS NULL OR array_length(p_tags, 1) IS NULL OR t.tags && p_tags)
    AND (
      p_query IS NULL OR btrim(p_query) = ''
      OR to_tsvector('simple',
           coalesce(t.title, '') || ' ' || coalesce(t.summary, '') || ' ' ||
           coalesce(t.hub_name, '') || ' ' || coalesce(t.region, ''))
         @@ plainto_tsquery('simple', p_query)
      OR t.title ILIKE '%' || p_query || '%'
      OR t.hub_name ILIKE '%' || p_query || '%'
    )
  ORDER BY
    -- Only the column matching p_sort is non-null, so it drives the order;
    -- the trailing tie-breakers keep results stable for the rest.
    CASE WHEN p_sort = 'relevance' AND coalesce(btrim(p_query), '') <> ''
      THEN ts_rank(
        to_tsvector('simple',
          coalesce(t.title, '') || ' ' || coalesce(t.summary, '') || ' ' ||
          coalesce(t.hub_name, '') || ' ' || coalesce(t.region, '')),
        plainto_tsquery('simple', p_query))
    END DESC NULLS LAST,
    CASE WHEN p_sort = 'nearby' AND p_lat IS NOT NULL AND p_lng IS NOT NULL
      THEN 6371 * acos(greatest(-1, least(1,
             cos(radians(p_lat)) * cos(radians(t.hub_lat)) *
             cos(radians(t.hub_lng) - radians(p_lng)) +
             sin(radians(p_lat)) * sin(radians(t.hub_lat)))))
    END ASC NULLS LAST,
    CASE WHEN p_sort = 'popular'
      THEN (t.adoption_count + t.completion_count) END DESC NULLS LAST,
    CASE WHEN p_sort = 'newest'
      THEN extract(epoch FROM t.created_at) END DESC NULLS LAST,
    t.adoption_count DESC,
    t.created_at DESC
  LIMIT greatest(1, least(p_limit, 50))
  OFFSET greatest(0, p_offset);
$$;

GRANT EXECUTE ON FUNCTION public.search_plan_templates(
  TEXT, TEXT[], TEXT, TEXT, DOUBLE PRECISION, DOUBLE PRECISION, INT, INT
) TO authenticated, anon;
