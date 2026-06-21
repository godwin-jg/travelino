-- ============================================================
-- Travelino — Social layer 3B: public author profiles
-- ============================================================
-- Going social means creators are visible. Until now profiles were readable
-- only by their owner (001: profiles_select USING id = auth.uid()), so the
-- author name/avatar joined by search_plan_templates / my_saved_plan_templates
-- came back NULL for everyone else's plans. This exposes profiles for public
-- read (display name + avatar are public identity) and adds author-profile RPCs.

-- ────────────────────────────────────────────────────────────
-- 1. Public read of profiles (fixes author identity everywhere)
-- ────────────────────────────────────────────────────────────
-- Additive: the existing owner-only SELECT/UPDATE policies remain; multiple
-- permissive SELECT policies are OR'd, so this simply makes rows world-readable.
CREATE POLICY profiles_public_read ON public.profiles
  FOR SELECT USING (true);

-- ────────────────────────────────────────────────────────────
-- 2. author_profile — identity + aggregate stats for /u/:id
-- ────────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.author_profile(p_user_id UUID)
RETURNS JSONB
LANGUAGE sql STABLE AS $$
  SELECT jsonb_build_object(
    'id', pr.id,
    'display_name', pr.display_name,
    'avatar_url', pr.avatar_url,
    'plan_count', COALESCE(stats.plan_count, 0),
    'total_adoptions', COALESCE(stats.total_adoptions, 0),
    'avg_rating', stats.avg_rating
  )
  FROM public.profiles pr
  LEFT JOIN LATERAL (
    SELECT count(*)                                              AS plan_count,
           sum(t.adoption_count)                                 AS total_adoptions,
           round(avg(t.rating_avg) FILTER (WHERE t.rating_count > 0), 2)
                                                                 AS avg_rating
    FROM public.plan_templates t
    WHERE t.author_id = p_user_id AND t.status = 'published'
  ) stats ON true
  WHERE pr.id = p_user_id;
$$;

GRANT EXECUTE ON FUNCTION public.author_profile(UUID) TO authenticated, anon;

-- ────────────────────────────────────────────────────────────
-- 3. author_published_templates — that creator's published plans
-- ────────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.author_published_templates(
  p_user_id UUID,
  p_limit   INT DEFAULT 30,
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
  WHERE t.author_id = p_user_id
    AND t.status = 'published'
  ORDER BY (t.adoption_count + t.completion_count) DESC, t.created_at DESC
  LIMIT greatest(1, least(p_limit, 50))
  OFFSET greatest(0, p_offset);
$$;

GRANT EXECUTE ON FUNCTION public.author_published_templates(UUID, INT, INT)
  TO authenticated, anon;
