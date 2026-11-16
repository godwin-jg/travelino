-- ============================================================
-- Travelino — Leave a trip; server-derived budget_spent; private story
-- ============================================================
-- 1. Collaborators could not leave a shared trip: only the trip owner had a
--    DELETE policy on trip_collaborators (001), so the app's "Leave trip"
--    (CollaborationRepository.leaveTrip) matched 0 rows. A collaborator may
--    now delete their own membership row. The owner's policy is unchanged,
--    and rotate_trip_share_code stays owner-only (023).
--    Leaving must not be a way to change role: members can read the trip's
--    share_code, and join_trip_by_share_code made every new member an
--    editor, so a viewer could leave and rejoin as an editor. The role a
--    member had when they left (or were removed) is now remembered, and
--    rejoining restores it; first-time joiners are still editors.
-- 2. trips.budget_spent ("Spent") was written by the client from whatever
--    copy of the stops it held, so it drifted whenever another screen or a
--    collaborator changed a stop. The app no longer writes it; a trigger on
--    stops now keeps it equal to the sum of the selected stops' entry_fee
--    (the app's selectedEntryFees). Existing trips are back-filled.
--    trip_preview_by_share_code (023) still blanks it.
-- 3. The journal saves its AI trip story in trips.ai_itinerary['ai_narrative'].
--    sanitize_published_itinerary (025) dropped only custom_narrative, so a
--    published plan could carry the author's story. Both keys are now
--    dropped, and existing plan_templates rows are scrubbed.
--
-- Idempotent: safe to re-run.

-- ────────────────────────────────────────────────────────────
-- 1. trip_collaborators: a collaborator may leave
-- ────────────────────────────────────────────────────────────
-- DELETE ... RETURNING also needs the row to be readable: collab_self_select
-- (001) covers it.
DROP POLICY IF EXISTS collab_self_delete ON public.trip_collaborators;
CREATE POLICY collab_self_delete ON public.trip_collaborators
  FOR DELETE TO authenticated
  USING (user_id = (SELECT auth.uid()));

-- Role at departure, per (trip, user). Server-only: RLS on, no policies.
CREATE TABLE IF NOT EXISTS public.trip_collaborator_departures (
  trip_id UUID NOT NULL REFERENCES public.trips(id) ON DELETE CASCADE,
  user_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  role    TEXT NOT NULL CHECK (role IN ('editor', 'viewer')),
  left_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (trip_id, user_id)
);

ALTER TABLE public.trip_collaborator_departures ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.trip_collaborator_departures FROM PUBLIC, anon, authenticated;

-- For the profiles cascade (the primary key covers trip_id).
CREATE INDEX IF NOT EXISTS idx_trip_collaborator_departures_user_id
  ON public.trip_collaborator_departures(user_id);

-- Any removal is remembered: leaving, and the owner removing someone (the
-- app rotates the code after a removal, but if that fails the old code
-- would otherwise readmit a removed viewer as an editor).
-- Nothing is recorded when the trip or the account is being deleted (the
-- cascade reaches this row after the parent is gone). The parents are
-- locked FOR KEY SHARE SKIP LOCKED, never waited for: a concurrent trip
-- delete holds the trip and waits for this membership row, so waiting here
-- would deadlock. Only a delete (or a share-code change, which retires the
-- code the member had) holds a lock that conflicts; profiles have no other
-- key column. The lock also covers the departure row's FK checks.
CREATE OR REPLACE FUNCTION public.remember_collaborator_departure()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  PERFORM 1 FROM public.trips t
   WHERE t.id = OLD.trip_id
     FOR KEY SHARE SKIP LOCKED;
  IF NOT FOUND THEN
    RETURN NULL;
  END IF;

  PERFORM 1 FROM public.profiles p
   WHERE p.id = OLD.user_id
     FOR KEY SHARE SKIP LOCKED;
  IF NOT FOUND THEN
    RETURN NULL;
  END IF;

  INSERT INTO public.trip_collaborator_departures (trip_id, user_id, role, left_at)
  VALUES (OLD.trip_id, OLD.user_id, OLD.role, now())
  ON CONFLICT (trip_id, user_id)
  DO UPDATE SET role = EXCLUDED.role, left_at = EXCLUDED.left_at;

  RETURN NULL;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.remember_collaborator_departure() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_trip_collaborators_departure ON public.trip_collaborators;
CREATE TRIGGER trg_trip_collaborators_departure
  AFTER DELETE ON public.trip_collaborators
  FOR EACH ROW EXECUTE FUNCTION public.remember_collaborator_departure();

-- Same signature and behaviour as 023, except that a returning member gets
-- the role they left with (a first-time joiner is still an editor). A
-- current member keeps their role (ON CONFLICT), as before.
CREATE OR REPLACE FUNCTION public.join_trip_by_share_code(p_share_code TEXT)
RETURNS public.trip_collaborators
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_trip_id UUID;
  v_user_id UUID;
  v_role TEXT;
  v_collaborator public.trip_collaborators;
BEGIN
  v_user_id := auth.uid();
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'not_authenticated';
  END IF;

  SELECT id INTO v_trip_id
  FROM public.trips
  WHERE share_code = lower(btrim(p_share_code))
  LIMIT 1;

  IF v_trip_id IS NULL THEN
    RAISE EXCEPTION 'invalid_share_code';
  END IF;

  IF public.is_trip_owner(v_trip_id) THEN
    RAISE EXCEPTION 'trip_owner_cannot_join';
  END IF;

  SELECT d.role INTO v_role
    FROM public.trip_collaborator_departures d
   WHERE d.trip_id = v_trip_id
     AND d.user_id = v_user_id;

  INSERT INTO public.trip_collaborators (trip_id, user_id, role)
  VALUES (v_trip_id, v_user_id, COALESCE(v_role, 'editor'))
  ON CONFLICT (trip_id, user_id)
  DO UPDATE SET role = public.trip_collaborators.role
  RETURNING * INTO v_collaborator;

  DELETE FROM public.trip_collaborator_departures d
   WHERE d.trip_id = v_trip_id
     AND d.user_id = v_user_id;

  RETURN v_collaborator;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.join_trip_by_share_code(TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.join_trip_by_share_code(TEXT) TO authenticated;

-- ────────────────────────────────────────────────────────────
-- 2. trips.budget_spent derived from the selected stops
-- ────────────────────────────────────────────────────────────
-- Recomputes budget_spent for the given trips. Internal: runs as definer so
-- an editor's (or a cascade's) stop change updates the owner's trip row.
-- The trip rows are locked first, so concurrent stop writes on one trip are
-- serialized and the sum (read by the next statement, i.e. after any earlier
-- writer committed) can't be overwritten by a stale one. NO KEY UPDATE, not
-- UPDATE: inserting a stop holds KEY SHARE on its trip (FK check), which
-- FOR UPDATE would conflict with (deadlock between two concurrent inserts).
-- A trip deleted earlier in the same statement (cascade) is simply skipped.
-- Accepted risk: a stop write that changes the total (it holds the stop
-- rows, then waits here for the trip) racing a concurrent DELETE of the same
-- trip (it holds the trip, then its cascade waits for those stops) is a
-- deadlock; Postgres aborts one with 40P01 and the app shows the error. The
-- window is a few milliseconds and retrying works. SKIP LOCKED would avoid it
-- but would also skip when the lock holder is another editor's stop write,
-- whose total can't see this one's uncommitted change, so the total would
-- silently drift.
CREATE OR REPLACE FUNCTION public.refresh_trip_budget_spent(p_trip_ids UUID[])
RETURNS VOID
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  PERFORM 1
     FROM public.trips t
    WHERE t.id = ANY (p_trip_ids)
    ORDER BY t.id
      FOR NO KEY UPDATE;
  IF NOT FOUND THEN
    RETURN;
  END IF;

  UPDATE public.trips t
     SET budget_spent = x.spent
    FROM (
      SELECT tr.id,
             (SELECT COALESCE(sum(s.entry_fee), 0)
                FROM public.stops s
               WHERE s.trip_id = tr.id
                 AND s.is_selected) AS spent
        FROM public.trips tr
       WHERE tr.id = ANY (p_trip_ids)
    ) x
   WHERE t.id = x.id
     AND t.budget_spent IS DISTINCT FROM x.spent;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.refresh_trip_budget_spent(UUID[]) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.sync_trip_budget_spent()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    PERFORM public.refresh_trip_budget_spent(ARRAY[NEW.trip_id]);
  ELSIF TG_OP = 'DELETE' THEN
    PERFORM public.refresh_trip_budget_spent(ARRAY[OLD.trip_id]);
  ELSE
    -- A stop moved to another trip changes both totals.
    PERFORM public.refresh_trip_budget_spent(ARRAY[OLD.trip_id, NEW.trip_id]);
  END IF;
  RETURN NULL;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.sync_trip_budget_spent() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_stops_budget_spent ON public.stops;
CREATE TRIGGER trg_stops_budget_spent
  AFTER INSERT OR DELETE ON public.stops
  FOR EACH ROW EXECUTE FUNCTION public.sync_trip_budget_spent();

-- Only when a value that feeds the sum actually changed (an upsert that
-- rewrites every column, a reorder or a photo update doesn't recompute).
DROP TRIGGER IF EXISTS trg_stops_budget_spent_update ON public.stops;
CREATE TRIGGER trg_stops_budget_spent_update
  AFTER UPDATE OF is_selected, entry_fee, trip_id ON public.stops
  FOR EACH ROW
  WHEN (OLD.is_selected IS DISTINCT FROM NEW.is_selected
        OR OLD.entry_fee IS DISTINCT FROM NEW.entry_fee
        OR OLD.trip_id IS DISTINCT FROM NEW.trip_id)
  EXECUTE FUNCTION public.sync_trip_budget_spent();

-- Back-fill. Not a user edit: updated_at stays, so trips don't jump to the
-- top of "Recent trips". One DO block = one statement, so the trigger is
-- never left disabled.
DO $$
BEGIN
  ALTER TABLE public.trips DISABLE TRIGGER trg_trips_updated_at;

  UPDATE public.trips t
     SET budget_spent = x.spent
    FROM (
      SELECT tr.id,
             (SELECT COALESCE(sum(s.entry_fee), 0)
                FROM public.stops s
               WHERE s.trip_id = tr.id
                 AND s.is_selected) AS spent
        FROM public.trips tr
    ) x
   WHERE t.id = x.id
     AND t.budget_spent IS DISTINCT FROM x.spent;

  ALTER TABLE public.trips ENABLE TRIGGER trg_trips_updated_at;
END;
$$;

-- ────────────────────────────────────────────────────────────
-- 3. Published itineraries never carry the trip story
-- ────────────────────────────────────────────────────────────
-- Same signature as 025; also drops ai_narrative.
CREATE OR REPLACE FUNCTION public.sanitize_published_itinerary(p JSONB)
RETURNS JSONB
LANGUAGE sql
IMMUTABLE
SET search_path = ''
AS $$
  SELECT CASE
    WHEN p IS NULL OR jsonb_typeof(p) <> 'object' THEN p
    WHEN jsonb_typeof(p -> 'timeline') = 'array' THEN
      (p - 'custom_narrative' - 'ai_narrative')
      || jsonb_build_object('timeline', (
           SELECT COALESCE(jsonb_agg(
                    CASE
                      WHEN jsonb_typeof(x.e) = 'object'
                           AND x.e ->> 'type' IN ('depart', 'arrive')
                      THEN x.e - 'lat' - 'lng'
                      ELSE x.e
                    END
                    ORDER BY x.ord), '[]'::jsonb)
           FROM jsonb_array_elements(p -> 'timeline') WITH ORDINALITY AS x(e, ord)))
    ELSE p - 'custom_narrative' - 'ai_narrative'
  END;
$$;

REVOKE EXECUTE ON FUNCTION public.sanitize_published_itinerary(JSONB) FROM PUBLIC, anon, authenticated;

-- Scrub rows already published (any source: 025 back-filled only community
-- rows, and only custom_narrative). updated_at stays.
DO $$
BEGIN
  ALTER TABLE public.plan_templates DISABLE TRIGGER trg_plan_templates_updated_at;

  UPDATE public.plan_templates
     SET ai_itinerary = ai_itinerary - 'ai_narrative' - 'custom_narrative'
   WHERE jsonb_typeof(ai_itinerary) = 'object'
     AND ai_itinerary ?| ARRAY['ai_narrative', 'custom_narrative'];

  ALTER TABLE public.plan_templates ENABLE TRIGGER trg_plan_templates_updated_at;
END;
$$;
