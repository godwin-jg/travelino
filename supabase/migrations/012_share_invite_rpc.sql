-- RLS-safe invite helpers.
-- Invitees are not trip collaborators yet, so direct SELECT/INSERT policies
-- cannot support previewing and joining by share_code without either exposing
-- all shared trips or opening collaborator inserts too broadly.

CREATE OR REPLACE FUNCTION public.trip_preview_by_share_code(p_share_code TEXT)
RETURNS SETOF public.trips
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT *
  FROM public.trips
  WHERE share_code = p_share_code
  LIMIT 1;
$$;

GRANT EXECUTE ON FUNCTION public.trip_preview_by_share_code(TEXT) TO authenticated;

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
  WHERE share_code = p_share_code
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

GRANT EXECUTE ON FUNCTION public.join_trip_by_share_code(TEXT) TO authenticated;
