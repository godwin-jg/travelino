-- ============================================================
-- Travelino — Social layer 3C: follows + following feed
-- ============================================================
-- Lets travellers follow creators and see a feed of plans from people they
-- follow. The follow graph itself stays private (own-rows RLS); follower counts
-- and the feed are exposed through SECURITY DEFINER RPCs so we don't have to
-- make the whole graph world-readable.

-- ────────────────────────────────────────────────────────────
-- 1. Follows
-- ────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.plan_author_follows (
  follower_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  author_id   UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (follower_id, author_id),
  CHECK (follower_id <> author_id)
);

CREATE INDEX IF NOT EXISTS idx_follows_author ON public.plan_author_follows(author_id);

ALTER TABLE public.plan_author_follows ENABLE ROW LEVEL SECURITY;
CREATE POLICY plan_author_follows_own ON public.plan_author_follows
  FOR ALL USING (follower_id = auth.uid()) WITH CHECK (follower_id = auth.uid());

-- ────────────────────────────────────────────────────────────
-- 1b. Ensure profiles_public_read policy exists (idempotent guard — migration
--     020 may not have been tracked yet when this runs).
-- ────────────────────────────────────────────────────────────
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'public'
      AND tablename  = 'profiles'
      AND policyname = 'profiles_public_read'
  ) THEN
    EXECUTE 'CREATE POLICY profiles_public_read ON public.profiles FOR SELECT USING (true)';
  END IF;
END;
$$;

-- ────────────────────────────────────────────────────────────
-- 2. author_profile — now with follower_count + is_following.
--    SECURITY DEFINER so it can count followers across the (private) graph;
--    auth.uid() still reflects the real caller.
-- ────────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.author_profile(p_user_id UUID)
RETURNS JSONB
LANGUAGE sql STABLE SECURITY DEFINER AS $$
  SELECT jsonb_build_object(
    'id', pr.id,
    'display_name', pr.display_name,
    'avatar_url', pr.avatar_url,
    'plan_count', COALESCE(stats.plan_count, 0),
    'total_adoptions', COALESCE(stats.total_adoptions, 0),
    'avg_rating', stats.avg_rating,
    'follower_count', (SELECT count(*) FROM public.plan_author_follows f
                         WHERE f.author_id = p_user_id),
    'is_following', (auth.uid() IS NOT NULL AND EXISTS (
                       SELECT 1 FROM public.plan_author_follows f
                       WHERE f.author_id = p_user_id AND f.follower_id = auth.uid()))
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
-- 3. following_feed — published plans by creators the caller follows.
-- ────────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.following_feed(
  p_limit  INT DEFAULT 30,
  p_offset INT DEFAULT 0
)
RETURNS SETOF JSONB
LANGUAGE sql STABLE SECURITY DEFINER AS $$
  SELECT to_jsonb(t)
       || jsonb_build_object(
            'author_name', pr.display_name,
            'author_avatar', pr.avatar_url
          )
  FROM public.plan_templates t
  JOIN public.plan_author_follows f
    ON f.author_id = t.author_id AND f.follower_id = auth.uid()
  LEFT JOIN public.profiles pr ON pr.id = t.author_id
  WHERE t.status = 'published'
  ORDER BY t.created_at DESC
  LIMIT greatest(1, least(p_limit, 50))
  OFFSET greatest(0, p_offset);
$$;

GRANT EXECUTE ON FUNCTION public.following_feed(INT, INT) TO authenticated;
