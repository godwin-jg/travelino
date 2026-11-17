-- Read-only: shape of the hand-made public.city_teasers table, so migration
-- 027 can be checked against it before `supabase db push`. Paste into the
-- Supabase SQL Editor and run. It reads catalogs and counts rows only.
SELECT 'column' AS kind,
       column_name || ' ' || data_type ||
       CASE WHEN data_type = 'ARRAY' THEN ' of ' || udt_name ELSE '' END ||
       CASE WHEN is_nullable = 'NO' THEN ' not null' ELSE '' END ||
       coalesce(' default ' || column_default, '') AS detail
  FROM information_schema.columns
 WHERE table_schema = 'public' AND table_name = 'city_teasers'
UNION ALL
SELECT 'constraint', conname || ': ' || pg_get_constraintdef(oid)
  FROM pg_constraint WHERE conrelid = 'public.city_teasers'::regclass
UNION ALL
SELECT 'index', indexdef
  FROM pg_indexes WHERE schemaname = 'public' AND tablename = 'city_teasers'
UNION ALL
SELECT 'policy', policyname || ' (' || cmd || ') roles=' || array_to_string(roles, ',')
  FROM pg_policies WHERE schemaname = 'public' AND tablename = 'city_teasers'
UNION ALL
SELECT 'trigger', tgname
  FROM pg_trigger WHERE tgrelid = 'public.city_teasers'::regclass AND NOT tgisinternal
UNION ALL
SELECT 'grant', grantee || ': ' || string_agg(privilege_type, ',' ORDER BY privilege_type)
  FROM information_schema.role_table_grants
 WHERE table_schema = 'public' AND table_name = 'city_teasers'
   AND grantee IN ('anon', 'authenticated', 'PUBLIC')
 GROUP BY grantee
UNION ALL
SELECT 'rows', count(*)::text FROM public.city_teasers
UNION ALL
SELECT 'rls', CASE WHEN relrowsecurity THEN 'enabled' ELSE 'disabled' END
  FROM pg_class WHERE oid = 'public.city_teasers'::regclass
UNION ALL
SELECT 'functions', coalesce(string_agg(proname, ', '), 'none')
  FROM pg_proc
 WHERE pronamespace = 'public'::regnamespace
   AND proname IN ('upsert_city_teaser', 'sanitize_city_teaser', 'strip_maps_api_key')
ORDER BY 1, 2;
