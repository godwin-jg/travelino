-- ============================================================
-- Travelino — Reports on AI-generated content outside plan_templates
-- ============================================================
-- Google Play's AI-generated content policy requires an in-app way to report
-- offensive AI output. Plans already go through report_plan_template; this
-- covers the rest (home teaser ideas, generated itineraries and journal
-- stories, landmark Q&A answers), called by
-- PlanTemplateRepository.reportAiContent. Reports are a moderation queue:
-- only the service role / dashboard reads them.
--
-- Idempotent: safe to re-run.

CREATE TABLE IF NOT EXISTS public.ai_content_reports (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  reporter_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  kind        TEXT NOT NULL CHECK (kind IN ('teaser', 'itinerary', 'landmark_qa')),
  subject     TEXT NOT NULL CHECK (char_length(subject) BETWEEN 1 AND 200),
  content     JSONB NOT NULL,
  reason      TEXT CHECK (reason IS NULL OR char_length(reason) <= 500),
  status      TEXT NOT NULL DEFAULT 'open'
                CHECK (status IN ('open', 'actioned', 'dismissed')),
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Re-runs on a database created by an earlier draft of this file pick up the
-- current list of kinds.
ALTER TABLE public.ai_content_reports
  DROP CONSTRAINT IF EXISTS ai_content_reports_kind_check;
ALTER TABLE public.ai_content_reports
  ADD CONSTRAINT ai_content_reports_kind_check
  CHECK (kind IN ('teaser', 'itinerary', 'landmark_qa'));

CREATE INDEX IF NOT EXISTS idx_ai_content_reports_reporter
  ON public.ai_content_reports(reporter_id, created_at);
CREATE INDEX IF NOT EXISTS idx_ai_content_reports_open
  ON public.ai_content_reports(created_at)
  WHERE status = 'open';

ALTER TABLE public.ai_content_reports ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.ai_content_reports FROM anon, authenticated;

CREATE OR REPLACE FUNCTION public.report_ai_content(
  p_kind    TEXT,
  p_subject TEXT,
  p_content JSONB,
  p_reason  TEXT DEFAULT NULL
)
RETURNS VOID
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid    UUID := auth.uid();
  v_recent INT;
  c_reports_per_day CONSTANT INT := 30;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'authentication required' USING ERRCODE = '42501';
  END IF;

  IF p_kind IS NULL OR p_kind NOT IN ('teaser', 'itinerary', 'landmark_qa')
     OR p_subject IS NULL OR char_length(p_subject) NOT BETWEEN 1 AND 200
     OR p_content IS NULL OR octet_length(p_content::text) > 65536 THEN
    RAISE EXCEPTION 'invalid report' USING ERRCODE = '22023';
  END IF;

  SELECT count(*) INTO v_recent
    FROM public.ai_content_reports
   WHERE reporter_id = v_uid
     AND created_at > now() - interval '1 day';
  IF v_recent >= c_reports_per_day THEN
    RAISE EXCEPTION 'report limit reached' USING ERRCODE = 'P0001';
  END IF;

  INSERT INTO public.ai_content_reports (reporter_id, kind, subject, content, reason)
  VALUES (v_uid, p_kind, p_subject, p_content, left(p_reason, 500));
END;
$$;

REVOKE EXECUTE ON FUNCTION public.report_ai_content(TEXT, TEXT, JSONB, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.report_ai_content(TEXT, TEXT, JSONB, TEXT) TO authenticated;
