-- ============================================================
-- Travelino — Missing foreign-key / filter indexes
-- ============================================================
-- Tables whose composite primary key leads with template_id were filtered by
-- user_id alone (the "Want to go" list, "my rating"), and several FKs with
-- ON DELETE actions had no index, so deleting a stop/trip/user scanned whole
-- tables. idx_trips_share_code duplicated the UNIQUE constraint's index.
--
-- Idempotent: safe to re-run.

CREATE INDEX IF NOT EXISTS idx_plan_template_saves_user
  ON public.plan_template_saves(user_id, created_at DESC);

CREATE INDEX IF NOT EXISTS idx_plan_template_ratings_user
  ON public.plan_template_ratings(user_id);

CREATE INDEX IF NOT EXISTS idx_plan_template_reviews_user
  ON public.plan_template_reviews(user_id);

CREATE INDEX IF NOT EXISTS idx_plan_template_reports_reporter
  ON public.plan_template_reports(reporter_id);

CREATE INDEX IF NOT EXISTS idx_plan_template_review_reports_reporter
  ON public.plan_template_review_reports(reporter_id);

CREATE INDEX IF NOT EXISTS idx_journal_entries_stop_id
  ON public.journal_entries(stop_id);

CREATE INDEX IF NOT EXISTS idx_journal_entries_user_id
  ON public.journal_entries(user_id);

CREATE INDEX IF NOT EXISTS idx_plan_templates_author_id
  ON public.plan_templates(author_id)
  WHERE author_id IS NOT NULL;

CREATE INDEX IF NOT EXISTS idx_trips_vehicle_id
  ON public.trips(vehicle_id)
  WHERE vehicle_id IS NOT NULL;

CREATE INDEX IF NOT EXISTS idx_vehicles_user_id
  ON public.vehicles(user_id);

-- trips.share_code is UNIQUE (001), which already creates an index.
DROP INDEX IF EXISTS public.idx_trips_share_code;
