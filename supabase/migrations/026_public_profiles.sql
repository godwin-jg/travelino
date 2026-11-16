-- ============================================================
-- Travelino — Scope profile visibility
-- ============================================================
-- profiles_public_read (020/021) was `USING (true)` for every role, so the
-- anon key shipped in the app could dump every account's name, avatar,
-- preferred vehicle and signup time — including users who never published
-- anything.
--
-- Now:
--   * anon has no access to profiles at all;
--   * a signed-in user reads their own row (001) and the rows of people they
--     share a trip with (owner + collaborators — the collaborator list);
--   * public creator identity (display name + avatar only) is served by the
--     SECURITY DEFINER plan RPCs below, and only for community plans and
--     visible reviews, i.e. content the person chose to publish.
-- Every existing client query keeps its shape.
--
-- Also: the paginated plan RPCs get a unique final sort key (t.id), so
-- OFFSET pages can't repeat or skip rows that tie on the sort columns.
--
-- Idempotent: safe to re-run.

-- ────────────────────────────────────────────────────────────
-- 1. profiles table access
-- ────────────────────────────────────────────────────────────
DROP POLICY IF EXISTS profiles_public_read ON public.profiles;
REVOKE ALL ON public.profiles FROM anon;

-- Everyone the caller shares a trip with (owners and collaborators of every
-- trip the caller owns or collaborates on). Evaluated once per query when
-- used as `id IN (SELECT public.my_trip_member_ids())`.
CREATE OR REPLACE FUNCTION public.my_trip_member_ids()
RETURNS SETOF UUID
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  WITH my_trips AS (
    SELECT t.id FROM public.trips t WHERE t.user_id = auth.uid()
    UNION
    SELECT c.trip_id FROM public.trip_collaborators c WHERE c.user_id = auth.uid()
  )
  SELECT t.user_id
    FROM public.trips t
    JOIN my_trips m ON m.id = t.id
  UNION
  SELECT c.user_id
    FROM public.trip_collaborators c
    JOIN my_trips m ON m.id = c.trip_id;
$$;

REVOKE EXECUTE ON FUNCTION public.my_trip_member_ids() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.my_trip_member_ids() TO authenticated;

DROP POLICY IF EXISTS profiles_trip_member_read ON public.profiles;
CREATE POLICY profiles_trip_member_read ON public.profiles
  FOR SELECT TO authenticated
  USING (id IN (SELECT public.my_trip_member_ids()));

-- ────────────────────────────────────────────────────────────
-- 2. plan_templates reads: signed-in users only (the app requires login)
-- ────────────────────────────────────────────────────────────
DROP POLICY IF EXISTS plan_templates_read ON public.plan_templates;
CREATE POLICY plan_templates_read ON public.plan_templates
  FOR SELECT TO authenticated
  USING (status = 'published');

REVOKE EXECUTE ON FUNCTION public.nearby_plan_templates(DOUBLE PRECISION, DOUBLE PRECISION, INT)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.nearby_plan_templates(DOUBLE PRECISION, DOUBLE PRECISION, INT)
  TO authenticated;

-- ────────────────────────────────────────────────────────────
-- 3. Plan RPCs: SECURITY DEFINER, author identity for community plans only
-- ────────────────────────────────────────────────────────────
-- These joined profiles as the caller and relied on profiles_public_read.
-- Only community plans have a public byline. (Promoters of ai_generated
-- plans are recorded in the private plan_template_promotions ledger, not in
-- author_id; the source = 'community' join condition is defense in depth.)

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
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT to_jsonb(t)
       || jsonb_build_object(
            'author_name', pr.display_name,
            'author_avatar', pr.avatar_url
          )
  FROM public.plan_templates t
  LEFT JOIN public.profiles pr
    ON pr.id = t.author_id AND t.source = 'community'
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
    t.created_at DESC,
    t.id
  LIMIT greatest(1, least(p_limit, 50))
  OFFSET greatest(0, p_offset);
$$;

CREATE OR REPLACE FUNCTION public.my_saved_plan_templates(
  p_limit  INT DEFAULT 50,
  p_offset INT DEFAULT 0
)
RETURNS SETOF JSONB
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT to_jsonb(t)
       || jsonb_build_object(
            'author_name', pr.display_name,
            'author_avatar', pr.avatar_url,
            'saved_at', s.created_at
          )
  FROM public.plan_template_saves s
  JOIN public.plan_templates t ON t.id = s.template_id
  LEFT JOIN public.profiles pr
    ON pr.id = t.author_id AND t.source = 'community'
  WHERE s.user_id = auth.uid()
    AND t.status = 'published'
  ORDER BY s.created_at DESC, t.id
  LIMIT greatest(1, least(p_limit, 100))
  OFFSET greatest(0, p_offset);
$$;

-- A creator's page lists the plans they published to the community.
CREATE OR REPLACE FUNCTION public.author_published_templates(
  p_user_id UUID,
  p_limit   INT DEFAULT 30,
  p_offset  INT DEFAULT 0
)
RETURNS SETOF JSONB
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT to_jsonb(t)
       || jsonb_build_object(
            'author_name', pr.display_name,
            'author_avatar', pr.avatar_url
          )
  FROM public.plan_templates t
  LEFT JOIN public.profiles pr ON pr.id = t.author_id
  WHERE t.author_id = p_user_id
    AND t.source = 'community'
    AND t.status = 'published'
  ORDER BY (t.adoption_count + t.completion_count) DESC, t.created_at DESC, t.id
  LIMIT greatest(1, least(p_limit, 50))
  OFFSET greatest(0, p_offset);
$$;

-- Identity + stats for /u/:id. Only for people with public content (a
-- published community plan or a visible review), or the caller themself;
-- anyone else is "not found".
CREATE OR REPLACE FUNCTION public.author_profile(p_user_id UUID)
RETURNS JSONB
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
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
    WHERE t.author_id = p_user_id
      AND t.source = 'community'
      AND t.status = 'published'
  ) stats ON true
  WHERE pr.id = p_user_id
    AND (
      p_user_id = auth.uid()
      OR EXISTS (SELECT 1 FROM public.plan_templates t
                  WHERE t.author_id = p_user_id
                    AND t.source = 'community'
                    AND t.status = 'published')
      OR EXISTS (SELECT 1 FROM public.plan_template_reviews r
                  WHERE r.user_id = p_user_id
                    AND r.status = 'visible')
    );
$$;

-- Community plans by creators the caller follows (never their auto-pilot
-- promotions, which would leak where they travel).
CREATE OR REPLACE FUNCTION public.following_feed(
  p_limit  INT DEFAULT 30,
  p_offset INT DEFAULT 0
)
RETURNS SETOF JSONB
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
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
    AND t.source = 'community'
  ORDER BY t.created_at DESC, t.id
  LIMIT greatest(1, least(p_limit, 50))
  OFFSET greatest(0, p_offset);
$$;

CREATE OR REPLACE FUNCTION public.reviews_for_template(
  p_template_id UUID,
  p_limit       INT DEFAULT 30,
  p_offset      INT DEFAULT 0
)
RETURNS SETOF JSONB
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT jsonb_build_object(
    'id', rv.id,
    'template_id', rv.template_id,
    'user_id', rv.user_id,
    'body', rv.body,
    'created_at', rv.created_at,
    'updated_at', rv.updated_at,
    'author_name', pr.display_name,
    'author_avatar', pr.avatar_url,
    'rating', rt.rating
  )
  FROM public.plan_template_reviews rv
  LEFT JOIN public.profiles pr ON pr.id = rv.user_id
  LEFT JOIN public.plan_template_ratings rt
    ON rt.template_id = rv.template_id AND rt.user_id = rv.user_id
  WHERE rv.template_id = p_template_id
    AND rv.status = 'visible'
  ORDER BY rv.created_at DESC, rv.id
  LIMIT greatest(1, least(p_limit, 100))
  OFFSET greatest(0, p_offset);
$$;

-- The app calls all of these signed in; nothing needs anon.
REVOKE EXECUTE ON FUNCTION public.search_plan_templates(
  TEXT, TEXT[], TEXT, TEXT, DOUBLE PRECISION, DOUBLE PRECISION, INT, INT
) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.search_plan_templates(
  TEXT, TEXT[], TEXT, TEXT, DOUBLE PRECISION, DOUBLE PRECISION, INT, INT
) TO authenticated;

REVOKE EXECUTE ON FUNCTION public.my_saved_plan_templates(INT, INT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.my_saved_plan_templates(INT, INT) TO authenticated;

REVOKE EXECUTE ON FUNCTION public.author_published_templates(UUID, INT, INT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.author_published_templates(UUID, INT, INT) TO authenticated;

REVOKE EXECUTE ON FUNCTION public.author_profile(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.author_profile(UUID) TO authenticated;

REVOKE EXECUTE ON FUNCTION public.following_feed(INT, INT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.following_feed(INT, INT) TO authenticated;

REVOKE EXECUTE ON FUNCTION public.reviews_for_template(UUID, INT, INT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.reviews_for_template(UUID, INT, INT) TO authenticated;
