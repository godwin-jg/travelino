-- ============================================================
-- Travelino — Trip sharing hardening
-- ============================================================
-- 1. Ownership guard. trips_collaborator_update (001) checks only
--    is_trip_editor(id), with no column limits, and every share-link joiner is
--    an editor. An editor could set user_id to themselves, become the owner
--    (locking the real owner out) and then delete the trip. A BEFORE trigger
--    now pins the ownership and sharing columns for direct client writes.
-- 2. Share codes. The client wrote 8 hex chars (32 bits), which is
--    brute-forceable. Codes are now 12 characters from a 32-letter alphabet
--    (60 bits), minted only server-side by rotate_trip_share_code. Existing
--    weak codes are invalidated; owners re-share to get a new link.
-- 3. trip_preview_by_share_code returned the whole trips row (budget, exact
--    coordinates, itinerary) and was callable with the anon key. It now
--    requires a signed-in caller and blanks everything the join screen
--    doesn't need.
--
-- Idempotent: safe to re-run.

-- ────────────────────────────────────────────────────────────
-- 1. Guard ownership / sharing columns on direct client writes
-- ────────────────────────────────────────────────────────────
-- PostgREST runs client requests as `anon` / `authenticated`. SECURITY
-- DEFINER functions (rotate_trip_share_code), the service role and migrations
-- run as other roles and are not restricted here.
CREATE OR REPLACE FUNCTION public.guard_trip_write()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF current_user NOT IN ('anon', 'authenticated') THEN
    RETURN NEW;
  END IF;

  IF TG_OP = 'INSERT' THEN
    -- A new trip is never shared; codes come only from rotate_trip_share_code.
    NEW.share_code := NULL;
    RETURN NEW;
  END IF;

  IF NEW.user_id IS DISTINCT FROM OLD.user_id THEN
    RAISE EXCEPTION 'trip ownership cannot be changed'
      USING ERRCODE = '42501';
  END IF;

  -- The owner may switch sharing off (NULL). Any new code must be minted by
  -- rotate_trip_share_code.
  IF NEW.share_code IS DISTINCT FROM OLD.share_code
     AND NOT (NEW.share_code IS NULL AND OLD.user_id = auth.uid()) THEN
    RAISE EXCEPTION 'share codes can only be changed with rotate_trip_share_code'
      USING ERRCODE = '42501';
  END IF;

  -- template_id drives shared popularity counters; only the owner links it.
  IF NEW.template_id IS DISTINCT FROM OLD.template_id
     AND OLD.user_id IS DISTINCT FROM auth.uid() THEN
    RAISE EXCEPTION 'only the trip owner can change its plan template'
      USING ERRCODE = '42501';
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_trips_guard_write ON public.trips;
CREATE TRIGGER trg_trips_guard_write
  BEFORE INSERT OR UPDATE ON public.trips
  FOR EACH ROW EXECUTE FUNCTION public.guard_trip_write();

-- ────────────────────────────────────────────────────────────
-- 2. Strong share codes
-- ────────────────────────────────────────────────────────────
-- Alphabet: a-z without l/o, plus 2-9 (no 0/1) = 32 symbols, so one random
-- byte maps to one symbol without modulo bias. 12 symbols = 60 bits.
UPDATE public.trips
   SET share_code = NULL
 WHERE share_code IS NOT NULL
   AND share_code !~ '^[a-km-np-z2-9]{12}$';

ALTER TABLE public.trips DROP CONSTRAINT IF EXISTS trips_share_code_format;
ALTER TABLE public.trips
  ADD CONSTRAINT trips_share_code_format
  CHECK (share_code IS NULL OR share_code ~ '^[a-km-np-z2-9]{12}$');

-- Mints a fresh code for a trip the caller owns and returns it. Rotating
-- invalidates the previous link, so the owner calls this after removing a
-- collaborator (otherwise the removed user could simply re-join).
CREATE OR REPLACE FUNCTION public.rotate_trip_share_code(p_trip_id UUID)
RETURNS TEXT
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
-- gen_random_bytes lives in the `extensions` schema on Supabase.
SET search_path = public, extensions
AS $$
DECLARE
  c_alphabet CONSTANT TEXT := 'abcdefghijkmnpqrstuvwxyz23456789';
  v_bytes    BYTEA;
  v_code     TEXT;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'not_authenticated' USING ERRCODE = '42501';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.trips
    WHERE id = p_trip_id AND user_id = auth.uid()
  ) THEN
    RAISE EXCEPTION 'not_trip_owner' USING ERRCODE = '42501';
  END IF;

  FOR attempt IN 1..5 LOOP
    v_bytes := gen_random_bytes(12);
    v_code := '';
    FOR i IN 0..11 LOOP
      v_code := v_code || substr(c_alphabet, get_byte(v_bytes, i) % 32 + 1, 1);
    END LOOP;

    BEGIN
      UPDATE public.trips SET share_code = v_code WHERE id = p_trip_id;
      RETURN v_code;
    EXCEPTION WHEN unique_violation THEN
      NULL; -- astronomically unlikely; draw again
    END;
  END LOOP;

  RAISE EXCEPTION 'could not generate a unique share code';
END;
$$;

REVOKE EXECUTE ON FUNCTION public.rotate_trip_share_code(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.rotate_trip_share_code(UUID) TO authenticated;

-- ────────────────────────────────────────────────────────────
-- 3. Invite preview: signed-in callers only, no private columns
-- ────────────────────────────────────────────────────────────
-- Same signature and row type as 012, so Trip.fromJson keeps working. The
-- join screen renders title, endpoint names, status and vibe tags, and
-- compares user_id with the caller; Trip.fromJson also requires the
-- coordinates and timestamps. Coordinates are coarsened to 0.1° (~11 km)
-- and everything else an invitee shouldn't see before joining is blanked.
CREATE OR REPLACE FUNCTION public.trip_preview_by_share_code(p_share_code TEXT)
RETURNS SETOF public.trips
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_trip public.trips;
BEGIN
  IF auth.uid() IS NULL OR p_share_code IS NULL THEN
    RETURN;
  END IF;

  SELECT * INTO v_trip
    FROM public.trips
   WHERE share_code = lower(btrim(p_share_code));
  IF NOT FOUND THEN
    RETURN;
  END IF;

  v_trip.start_lat    := round(v_trip.start_lat::numeric, 1);
  v_trip.start_lng    := round(v_trip.start_lng::numeric, 1);
  v_trip.end_lat      := round(v_trip.end_lat::numeric, 1);
  v_trip.end_lng      := round(v_trip.end_lng::numeric, 1);
  v_trip.budget       := NULL;
  v_trip.budget_spent := NULL;
  v_trip.vehicle_id   := NULL;
  v_trip.ai_itinerary := NULL;
  v_trip.share_code   := NULL;
  v_trip.template_id  := NULL;
  v_trip.started_at   := NULL;
  v_trip.completed_at := NULL;

  RETURN NEXT v_trip;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.trip_preview_by_share_code(TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.trip_preview_by_share_code(TEXT) TO authenticated;

-- ────────────────────────────────────────────────────────────
-- 4. Join: same signature; accepts codes typed with stray case/whitespace
-- ────────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.join_trip_by_share_code(p_share_code TEXT)
RETURNS public.trip_collaborators
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_trip_id UUID;
  v_user_id UUID;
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

  INSERT INTO public.trip_collaborators (trip_id, user_id, role)
  VALUES (v_trip_id, v_user_id, 'editor')
  ON CONFLICT (trip_id, user_id)
  DO UPDATE SET role = public.trip_collaborators.role
  RETURNING * INTO v_collaborator;

  RETURN v_collaborator;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.join_trip_by_share_code(TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.join_trip_by_share_code(TEXT) TO authenticated;
