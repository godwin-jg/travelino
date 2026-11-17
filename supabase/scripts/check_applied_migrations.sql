-- Read-only: which migrations 005–034 are already present in this database?
-- Paste into the Supabase SQL Editor and run. It only reads catalog tables.
-- `present` = every object that migration creates exists.
WITH checks(migration, what, present) AS (
  VALUES
  ('005', 'trips.currency column',
     EXISTS (SELECT 1 FROM information_schema.columns
             WHERE table_schema = 'public' AND table_name = 'trips' AND column_name = 'currency')),
  ('006', 'journal_photos_* storage policies',
     (SELECT count(*) = 4 FROM pg_policies
      WHERE schemaname = 'storage' AND tablename = 'objects'
        AND policyname IN ('journal_photos_select', 'journal_photos_insert',
                           'journal_photos_update', 'journal_photos_delete'))),
  ('007', 'plan_templates table + nearby_plan_templates()',
     to_regclass('public.plan_templates') IS NOT NULL
     AND EXISTS (SELECT 1 FROM pg_proc WHERE proname = 'nearby_plan_templates')),
  ('010', 'plan_templates.dedup_key + promote_plan_template()',
     EXISTS (SELECT 1 FROM information_schema.columns
             WHERE table_schema = 'public' AND table_name = 'plan_templates' AND column_name = 'dedup_key')
     AND EXISTS (SELECT 1 FROM pg_proc WHERE proname = 'promote_plan_template')),
  ('011', 'promote_plan_template() has the auth guard',
     EXISTS (SELECT 1 FROM pg_proc WHERE proname = 'promote_plan_template'
             AND prosrc ILIKE '%auth.uid()%')),
  ('012', 'join_trip_by_share_code() + trip_preview_by_share_code()',
     (SELECT count(DISTINCT proname) = 2 FROM pg_proc
      WHERE proname IN ('join_trip_by_share_code', 'trip_preview_by_share_code'))),
  ('013', 'avatars_* storage policies',
     (SELECT count(*) = 4 FROM pg_policies
      WHERE schemaname = 'storage' AND tablename = 'objects'
        AND policyname IN ('avatars_select', 'avatars_insert', 'avatars_update', 'avatars_delete'))),
  ('014', 'plan_template_reports + publish_community_template()',
     to_regclass('public.plan_template_reports') IS NOT NULL
     AND EXISTS (SELECT 1 FROM pg_proc WHERE proname = 'publish_community_template')),
  ('015', 'search_plan_templates() + FTS index',
     EXISTS (SELECT 1 FROM pg_proc WHERE proname = 'search_plan_templates')
     AND to_regclass('public.idx_plan_templates_fts') IS NOT NULL),
  ('016', 'nearby_plan_templates() caps per hub',
     EXISTS (SELECT 1 FROM pg_proc WHERE proname = 'nearby_plan_templates'
             AND prosrc ILIKE '%PARTITION BY t.hub_name%')),
  ('019', 'ratings + saves tables, save_count',
     to_regclass('public.plan_template_ratings') IS NOT NULL
     AND to_regclass('public.plan_template_saves') IS NOT NULL
     AND EXISTS (SELECT 1 FROM information_schema.columns
                 WHERE table_schema = 'public' AND table_name = 'plan_templates' AND column_name = 'save_count')),
  ('020', 'author_profile() + author_published_templates()',
     (SELECT count(DISTINCT proname) = 2 FROM pg_proc
      WHERE proname IN ('author_profile', 'author_published_templates'))),
  ('021', 'plan_author_follows + following_feed()',
     to_regclass('public.plan_author_follows') IS NOT NULL
     AND EXISTS (SELECT 1 FROM pg_proc WHERE proname = 'following_feed')),
  ('022', 'reviews tables + reviews_for_template()',
     to_regclass('public.plan_template_reviews') IS NOT NULL
     AND to_regclass('public.plan_template_review_reports') IS NOT NULL
     AND EXISTS (SELECT 1 FROM pg_proc WHERE proname = 'reviews_for_template')),
  -- These should all be false (written on this branch, never applied):
  ('023', 'rotate_trip_share_code()',
     EXISTS (SELECT 1 FROM pg_proc WHERE proname = 'rotate_trip_share_code')),
  ('027', 'city_teasers table',
     to_regclass('public.city_teasers') IS NOT NULL),
  ('028', 'delete_user()',
     EXISTS (SELECT 1 FROM pg_proc WHERE proname = 'delete_user')),
  ('034', 'consume_api_quota()',
     EXISTS (SELECT 1 FROM pg_proc WHERE proname = 'consume_api_quota'))
)
SELECT migration, what, present FROM checks
UNION ALL
-- Data-only migrations (008, 009, 017, 018) leave no schema trace; these
-- counts show whether the seed plans exist.
SELECT '0' || '08/009/018', 'plan_templates rows by source: ' ||
       coalesce((SELECT string_agg(source || '=' || n, ', ' ORDER BY source)
                 FROM (SELECT source, count(*) n FROM public.plan_templates GROUP BY source) s), 'none'),
       NULL
WHERE to_regclass('public.plan_templates') IS NOT NULL
ORDER BY 1;
