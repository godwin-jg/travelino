-- ============================================================
-- Travelino — Social layer 3D: reviews
-- ============================================================
-- The final piece of the Letterboxd loop: written reviews on a plan. A review
-- is one paragraph of free text per user per plan (editable), shown alongside
-- that reviewer's star rating if they left one. Reviews are world-readable;
-- writes are own-rows. Moderation mirrors community plans: anyone can report a
-- review and it auto-hides (status -> 'flagged') past a small distinct-report
-- threshold.

-- ────────────────────────────────────────────────────────────
-- 1. Reviews
-- ────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.plan_template_reviews (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  template_id UUID NOT NULL REFERENCES public.plan_templates(id) ON DELETE CASCADE,
  user_id     UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  body        TEXT NOT NULL CHECK (length(btrim(body)) BETWEEN 1 AND 2000),
  status      TEXT NOT NULL DEFAULT 'visible'
                CHECK (status IN ('visible', 'flagged', 'removed')),
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  -- One review per user per plan; re-reviewing updates the existing row.
  UNIQUE (template_id, user_id)
);

CREATE INDEX IF NOT EXISTS idx_plan_reviews_template
  ON public.plan_template_reviews(template_id, created_at DESC);

ALTER TABLE public.plan_template_reviews ENABLE ROW LEVEL SECURITY;

-- Public read of visible reviews; an author always sees their own (even if
-- flagged, so they know it was hidden).
CREATE POLICY plan_template_reviews_read ON public.plan_template_reviews
  FOR SELECT USING (status = 'visible' OR user_id = auth.uid());

-- Authors write only their own reviews.
CREATE POLICY plan_template_reviews_own ON public.plan_template_reviews
  FOR ALL USING (user_id = auth.uid()) WITH CHECK (user_id = auth.uid());

-- ────────────────────────────────────────────────────────────
-- 2. Denormalized review_count on plan_templates (visible reviews only)
-- ────────────────────────────────────────────────────────────
ALTER TABLE public.plan_templates
  ADD COLUMN IF NOT EXISTS review_count INT NOT NULL DEFAULT 0;

CREATE OR REPLACE FUNCTION public.recompute_template_review_count()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER AS $$
DECLARE v_template UUID := COALESCE(NEW.template_id, OLD.template_id);
BEGIN
  UPDATE public.plan_templates t
    SET review_count = (SELECT count(*) FROM public.plan_template_reviews r
                          WHERE r.template_id = v_template
                            AND r.status = 'visible')
  WHERE t.id = v_template;
  RETURN NULL;
END; $$;

CREATE TRIGGER trg_recompute_template_review_count
  AFTER INSERT OR UPDATE OR DELETE ON public.plan_template_reviews
  FOR EACH ROW EXECUTE FUNCTION public.recompute_template_review_count();

-- ────────────────────────────────────────────────────────────
-- 3. Review reports (post-moderation, mirrors plan reports)
-- ────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.plan_template_review_reports (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  review_id   UUID NOT NULL REFERENCES public.plan_template_reviews(id) ON DELETE CASCADE,
  reporter_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  reason      TEXT,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (review_id, reporter_id)
);

ALTER TABLE public.plan_template_review_reports ENABLE ROW LEVEL SECURITY;
CREATE POLICY plan_template_review_reports_own ON public.plan_template_review_reports
  FOR ALL USING (reporter_id = auth.uid()) WITH CHECK (reporter_id = auth.uid());

CREATE OR REPLACE FUNCTION public.report_plan_review(
  p_review_id UUID,
  p_reason    TEXT DEFAULT NULL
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

  SELECT user_id INTO v_author
    FROM public.plan_template_reviews WHERE id = p_review_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'review not found';
  END IF;
  IF v_author = v_uid THEN
    RAISE EXCEPTION 'cannot report your own review';
  END IF;

  INSERT INTO public.plan_template_review_reports (review_id, reporter_id, reason)
  VALUES (p_review_id, v_uid, p_reason)
  ON CONFLICT (review_id, reporter_id)
    DO UPDATE SET reason = EXCLUDED.reason, created_at = now();

  SELECT count(*) INTO v_count
    FROM public.plan_template_review_reports
    WHERE review_id = p_review_id;

  IF v_count >= c_threshold THEN
    UPDATE public.plan_template_reviews
      SET status = 'flagged', updated_at = now()
      WHERE id = p_review_id AND status = 'visible';
  END IF;
END;
$$;

-- ────────────────────────────────────────────────────────────
-- 4. reviews_for_template — visible reviews, newest first, enriched with the
--    reviewer's identity and (if present) their star rating.
-- ────────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.reviews_for_template(
  p_template_id UUID,
  p_limit       INT DEFAULT 30,
  p_offset      INT DEFAULT 0
)
RETURNS SETOF JSONB
LANGUAGE sql STABLE SECURITY DEFINER AS $$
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
  ORDER BY rv.created_at DESC
  LIMIT greatest(1, least(p_limit, 100))
  OFFSET greatest(0, p_offset);
$$;

GRANT EXECUTE ON FUNCTION public.reviews_for_template(UUID, INT, INT)
  TO authenticated, anon;
REVOKE EXECUTE ON FUNCTION public.report_plan_review(UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.report_plan_review(UUID, TEXT) TO authenticated;
