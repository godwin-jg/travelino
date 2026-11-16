-- ============================================================
-- Travelino — Remove stored Maps API keys; stable keys for seeded plans
-- ============================================================
-- 1. Place Photo URLs used to be stored with `&key=AIza…`, in rows every user
--    (and, for plan_templates, the anon role) could read. That leaked the key
--    and broke every stored image the moment the key is rotated or
--    restricted. The app now stores key-less URLs and adds the key at
--    download time; this strips the key from everything already stored.
--    After this has run, rotate the key (see the release notes).
-- 2. Seeded plans (009/018) had no natural key, so the seed generator
--    re-seeded with DELETE + INSERT — which now cascades to users' ratings,
--    saves, reviews and reports and unlinks adopted trips. Existing seed rows
--    get a stable dedup_key 'seed:<hub slug>' so tool/seed_plan_templates.dart
--    can upsert them in place.
--
-- Idempotent: safe to re-run.

-- ────────────────────────────────────────────────────────────
-- 1. Strip keys
-- ────────────────────────────────────────────────────────────
-- Not a user edit: the updated_at triggers are off for these UPDATEs, so
-- old trips don't jump to the top of "Recent trips" (ordered by
-- updated_at). One DO block = one statement, so if anything fails the
-- triggers are never left disabled, whether or not the migration runner
-- wraps this file in a transaction.
DO $$
BEGIN
  ALTER TABLE public.stops DISABLE TRIGGER trg_stops_updated_at;
  ALTER TABLE public.trips DISABLE TRIGGER trg_trips_updated_at;
  ALTER TABLE public.plan_templates DISABLE TRIGGER trg_plan_templates_updated_at;

  UPDATE public.stops
     SET photo_urls = (
           SELECT array_agg(public.strip_maps_api_key(x.u) ORDER BY x.ord)
             FROM unnest(photo_urls) WITH ORDINALITY AS x(u, ord))
   WHERE array_to_string(photo_urls, ' ') ~ 'key=AIza';

  UPDATE public.plan_templates
     SET cover_image_url = public.strip_maps_api_key(cover_image_url),
         stops           = public.strip_maps_api_key(stops),
         ai_itinerary    = public.strip_maps_api_key(ai_itinerary)
   WHERE cover_image_url ~ 'key=AIza'
      OR stops::text ~ 'key=AIza'
      OR ai_itinerary::text ~ 'key=AIza';

  UPDATE public.trips
     SET ai_itinerary = public.strip_maps_api_key(ai_itinerary)
   WHERE ai_itinerary::text ~ 'key=AIza';

  ALTER TABLE public.stops ENABLE TRIGGER trg_stops_updated_at;
  ALTER TABLE public.trips ENABLE TRIGGER trg_trips_updated_at;
  ALTER TABLE public.plan_templates ENABLE TRIGGER trg_plan_templates_updated_at;
END;
$$;

UPDATE public.city_teasers
   SET teasers = public.strip_maps_api_key(teasers)
 WHERE teasers::text ~ 'key=AIza';

-- ────────────────────────────────────────────────────────────
-- 2. Stable keys for seeded plans
-- ────────────────────────────────────────────────────────────
-- Slug = lower(hub_name) with runs of non [a-z0-9] collapsed to '_', trimmed
-- (same as the generator). If two seeds share a hub, the highest sort_order
-- one gets the key; the generator retires the rest.
UPDATE public.plan_templates t
   SET dedup_key = 'seed:' || s.slug
  FROM (
    SELECT id,
           btrim(regexp_replace(lower(hub_name), '[^a-z0-9]+', '_', 'g'), '_') AS slug,
           row_number() OVER (
             PARTITION BY btrim(regexp_replace(lower(hub_name), '[^a-z0-9]+', '_', 'g'), '_')
             ORDER BY sort_order DESC NULLS LAST, created_at, id
           ) AS rn
      FROM public.plan_templates
     WHERE source IN ('editorial', 'ai_generated')
       AND dedup_key IS NULL
       AND author_id IS NULL
  ) s
 WHERE t.id = s.id
   AND s.rn = 1
   AND s.slug <> ''
   AND NOT EXISTS (
     SELECT 1 FROM public.plan_templates x WHERE x.dedup_key = 'seed:' || s.slug
   );
