-- ============================================================
-- Travelino — In-app account deletion (delete_user)
-- ============================================================
-- Called by AuthRepository.deleteAccount (rpc('delete_user')). Deletes the
-- caller's account and data:
--   * Storage: their avatar(s), every journal photo in their trips, and every
--     journal photo they uploaded to someone else's trip;
--   * their community plans (with the ratings/saves/reviews/reports on them);
--   * auth.users, which cascades through profiles to trips (stops,
--     collaborators, journal entries), vehicles, trip memberships, journal
--     entries in other people's trips, ratings, saves, reviews, reports,
--     follows and engagement rows.
-- AI-generated plans they promoted are not personal content and stay; their
-- private promoter record (plan_template_promotions) loses the user id.
--
-- Storage rows are deleted with SQL, which makes their URLs 404 at once; the
-- blobs are left for Storage to clean up. The delete runs twice: first with
-- the caller's own rights (the storage policies let a user delete their
-- avatar folder, everything in trips they own and anything they uploaded —
-- this works whatever the definer role's RLS rights on storage.objects),
-- then as definer inside delete_user_account, which also covers a direct
-- call of that function. Both passes are best-effort: a Storage-side
-- failure is logged as a WARNING (look for "delete_user storage") and never
-- blocks deleting the account itself.
--
-- Security model: delete_user() (the RPC the app calls) is SECURITY INVOKER
-- so its storage pass runs under the caller's storage policies; it then
-- calls delete_user_account(), which is SECURITY DEFINER and does the rest.
-- Both act only on auth.uid(); anon can call neither.

-- Replaces any hand-made version (whatever its return type).
DROP FUNCTION IF EXISTS public.delete_user();

-- Objects that belong to p_uid's account.
CREATE OR REPLACE FUNCTION public.delete_user_storage_objects(p_uid UUID)
RETURNS VOID
LANGUAGE plpgsql
VOLATILE
SECURITY INVOKER
SET search_path = public
AS $$
BEGIN
  BEGIN
    -- Newer Storage versions reject direct deletes unless this is set.
    PERFORM set_config('storage.allow_delete_query', 'true', true);
    DELETE FROM storage.objects o
     WHERE (o.bucket_id = 'avatars'
            AND (split_part(o.name, '/', 1) = p_uid::text
                 OR o.owner_id = p_uid::text))
        OR (o.bucket_id = 'journal-photos'
            AND (o.owner_id = p_uid::text
                 OR public.storage_trip_folder(o.name) IN (
                      SELECT t.id FROM public.trips t WHERE t.user_id = p_uid)));
    PERFORM set_config('storage.allow_delete_query', 'false', true);
  EXCEPTION WHEN OTHERS THEN
    RAISE WARNING 'delete_user storage (definer pass) for % failed: %', p_uid, SQLERRM;
  END;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.delete_user_storage_objects(UUID) FROM PUBLIC, anon, authenticated;

-- Definer half: storage (again), published content, the auth user.
CREATE OR REPLACE FUNCTION public.delete_user_account()
RETURNS VOID
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid UUID := auth.uid();
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not_authenticated' USING ERRCODE = '42501';
  END IF;

  PERFORM public.delete_user_storage_objects(v_uid);

  -- author_id is ON DELETE SET NULL, which would keep their community plans
  -- (and start points) online. Any other attributed row stays, unattributed
  -- (promotions are in plan_template_promotions: promoted_by is SET NULL by
  -- the cascade).
  DELETE FROM public.plan_templates
   WHERE author_id = v_uid AND source = 'community';
  UPDATE public.plan_templates
     SET author_id = NULL
   WHERE author_id = v_uid;

  -- The account itself; everything else cascades.
  DELETE FROM auth.users WHERE id = v_uid;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.delete_user_account() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.delete_user_account() TO authenticated;

-- The RPC the app calls. Runs as the caller so the first storage pass uses
-- the caller's storage policies, then hands over to the definer half.
CREATE FUNCTION public.delete_user()
RETURNS VOID
LANGUAGE plpgsql
VOLATILE
SECURITY INVOKER
SET search_path = public
AS $$
DECLARE
  v_uid UUID := auth.uid();
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not_authenticated' USING ERRCODE = '42501';
  END IF;

  -- Inlined (not delete_user_storage_objects) so it runs with the caller's
  -- EXECUTE rights; same predicate.
  BEGIN
    PERFORM set_config('storage.allow_delete_query', 'true', true);
    DELETE FROM storage.objects o
     WHERE (o.bucket_id = 'avatars'
            AND (split_part(o.name, '/', 1) = v_uid::text
                 OR o.owner_id = v_uid::text))
        OR (o.bucket_id = 'journal-photos'
            AND (o.owner_id = v_uid::text
                 OR public.storage_trip_folder(o.name) IN (
                      SELECT t.id FROM public.trips t WHERE t.user_id = v_uid)));
    PERFORM set_config('storage.allow_delete_query', 'false', true);
  EXCEPTION WHEN OTHERS THEN
    RAISE WARNING 'delete_user storage (caller pass) for % failed: %', v_uid, SQLERRM;
  END;

  PERFORM public.delete_user_account();
END;
$$;

REVOKE EXECUTE ON FUNCTION public.delete_user() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.delete_user() TO authenticated;
