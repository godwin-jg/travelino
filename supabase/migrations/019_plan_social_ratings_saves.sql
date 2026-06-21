-- ============================================================
-- Travelino — Social layer 3A: ratings + saves
-- ============================================================
-- Lets travellers rate published plans (1-5 stars) and save them to a personal
-- "Want to go" list. Denormalized aggregates (rating_avg/rating_count already
-- exist on plan_templates; save_count added here) are maintained by triggers so
-- cards/detail can show social proof without extra queries.

ALTER TABLE public.plan_templates
  ADD COLUMN IF NOT EXISTS save_count INT NOT NULL DEFAULT 0;

-- ────────────────────────────────────────────────────────────
-- 1. Ratings
-- ────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.plan_template_ratings (
  template_id UUID NOT NULL REFERENCES public.plan_templates(id) ON DELETE CASCADE,
  user_id     UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  rating      INT  NOT NULL CHECK (rating BETWEEN 1 AND 5),
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (template_id, user_id)
);

ALTER TABLE public.plan_template_ratings ENABLE ROW LEVEL SECURITY;
CREATE POLICY plan_template_ratings_own ON public.plan_template_ratings
  FOR ALL USING (user_id = auth.uid()) WITH CHECK (user_id = auth.uid());

-- ────────────────────────────────────────────────────────────
-- 2. Saves ("Want to go")
-- ────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.plan_template_saves (
  template_id UUID NOT NULL REFERENCES public.plan_templates(id) ON DELETE CASCADE,
  user_id     UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (template_id, user_id)
);

ALTER TABLE public.plan_template_saves ENABLE ROW LEVEL SECURITY;
CREATE POLICY plan_template_saves_own ON public.plan_template_saves
  FOR ALL USING (user_id = auth.uid()) WITH CHECK (user_id = auth.uid());

-- ────────────────────────────────────────────────────────────
-- 3. Aggregate-maintaining triggers (SECURITY DEFINER → bypass RLS on the
--    shared plan_templates row, same pattern as bump_template_adoption).
-- ────────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.recompute_template_rating()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER AS $$
DECLARE v_template UUID := COALESCE(NEW.template_id, OLD.template_id);
BEGIN
  UPDATE public.plan_templates t SET
    rating_count = (SELECT count(*) FROM public.plan_template_ratings r
                      WHERE r.template_id = v_template),
    rating_avg   = (SELECT round(avg(rating)::numeric, 2) FROM public.plan_template_ratings r
                      WHERE r.template_id = v_template),
    updated_at   = now()
  WHERE t.id = v_template;
  RETURN NULL;
END; $$;

CREATE TRIGGER trg_recompute_template_rating
  AFTER INSERT OR UPDATE OR DELETE ON public.plan_template_ratings
  FOR EACH ROW EXECUTE FUNCTION public.recompute_template_rating();

CREATE OR REPLACE FUNCTION public.bump_template_save_count()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER AS $$
DECLARE v_template UUID := COALESCE(NEW.template_id, OLD.template_id);
BEGIN
  UPDATE public.plan_templates t
    SET save_count = (SELECT count(*) FROM public.plan_template_saves s
                        WHERE s.template_id = v_template)
  WHERE t.id = v_template;
  RETURN NULL;
END; $$;

CREATE TRIGGER trg_bump_template_save_count
  AFTER INSERT OR DELETE ON public.plan_template_saves
  FOR EACH ROW EXECUTE FUNCTION public.bump_template_save_count();

-- ────────────────────────────────────────────────────────────
-- 4. "Want to go" list RPC — saved published plans, newest save first,
--    enriched with author identity (same JSONB shape as search).
-- ────────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.my_saved_plan_templates(
  p_limit  INT DEFAULT 50,
  p_offset INT DEFAULT 0
)
RETURNS SETOF JSONB
LANGUAGE sql STABLE AS $$
  SELECT to_jsonb(t)
       || jsonb_build_object(
            'author_name', pr.display_name,
            'author_avatar', pr.avatar_url,
            'saved_at', s.created_at
          )
  FROM public.plan_template_saves s
  JOIN public.plan_templates t ON t.id = s.template_id
  LEFT JOIN public.profiles pr ON pr.id = t.author_id
  WHERE s.user_id = auth.uid()
    AND t.status = 'published'
  ORDER BY s.created_at DESC
  LIMIT greatest(1, least(p_limit, 100))
  OFFSET greatest(0, p_offset);
$$;

GRANT EXECUTE ON FUNCTION public.my_saved_plan_templates(INT, INT)
  TO authenticated;
