-- ============================================================
-- Travelino — Clear runtime ai_generated pollution
-- ============================================================
-- During development the autopilot promoted many trips into plan_templates,
-- almost all anchored to one test city (Bengaluru), which dominated discovery.
-- This removes those *runtime* promotions while preserving everything curated:
--
--   * Runtime autopilot promotions set a dedup_key (citySlug:themeBucket) via
--     promote_plan_template  → DELETED here.
--   * Migration-seeded worldwide rows (008/009) have dedup_key IS NULL         → kept.
--   * Editorial seeds and ALL community contributions                          → kept.
--
-- trips.template_id is ON DELETE SET NULL, so any trips adopted from a removed
-- template simply lose the link — the trips themselves are untouched.

DELETE FROM public.plan_templates
WHERE source = 'ai_generated'
  AND dedup_key IS NOT NULL;

-- After this, the carousel (016, per-hub capped) and the discovery catalog show
-- the curated worldwide set + real community plans. As real users autopilot
-- trips again, fresh, correctly-located ai_generated rows re-accumulate.
