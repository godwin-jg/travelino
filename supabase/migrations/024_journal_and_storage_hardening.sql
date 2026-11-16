-- ============================================================
-- Travelino — Journal + Storage hardening
-- ============================================================
-- 1. journal_entries: insert/update ignored user_id (an editor could forge
--    authorship or rewrite the owner's entries), and the delete policy (003)
--    checked only user_id, so a trip owner's delete of a collaborator's entry
--    silently matched 0 rows.
-- 2. journal-photos: journal_photos_select (006) let every signed-in user
--    list the whole bucket — every trip folder and file name. Listing is now
--    limited to members of the trip whose folder the object is in; members
--    may delete only what they uploaded, the trip owner may delete anything
--    in the trip.
--    NOTE: the bucket is still public, so anyone holding an object URL can
--    still fetch it. The full fix is a private bucket + signed URLs.
-- 3. avatars: avatars_select let anyone enumerate every user's folder.
-- 4. Bucket size / MIME limits.
-- 5. Safety net: deleting a trip removes its journal-photo objects, which the
--    owner can no longer delete once the trip row (the policy's ownership
--    check) is gone.
--
-- Idempotent: safe to re-run.

-- ────────────────────────────────────────────────────────────
-- 1. journal_entries
-- ────────────────────────────────────────────────────────────
DROP POLICY IF EXISTS journal_owner_insert  ON public.journal_entries;
DROP POLICY IF EXISTS journal_editor_insert ON public.journal_entries;
DROP POLICY IF EXISTS journal_owner_update  ON public.journal_entries;
DROP POLICY IF EXISTS journal_editor_update ON public.journal_entries;

-- Owner and editors write entries, always as themselves.
DROP POLICY IF EXISTS journal_member_insert ON public.journal_entries;
CREATE POLICY journal_member_insert ON public.journal_entries
  FOR INSERT TO authenticated
  WITH CHECK (
    user_id = (SELECT auth.uid())
    AND (public.is_trip_owner(trip_id) OR public.is_trip_editor(trip_id))
  );

-- Editors edit their own entries; the trip owner may edit any entry of the
-- trip (e.g. add an AI summary). Authorship can't change (trigger below).
DROP POLICY IF EXISTS journal_member_update ON public.journal_entries;
CREATE POLICY journal_member_update ON public.journal_entries
  FOR UPDATE TO authenticated
  USING (
    public.is_trip_owner(trip_id)
    OR (user_id = (SELECT auth.uid()) AND public.is_trip_editor(trip_id))
  )
  WITH CHECK (
    public.is_trip_owner(trip_id)
    OR (user_id = (SELECT auth.uid()) AND public.is_trip_editor(trip_id))
  );

-- Authors already delete their own entries (003). The trip owner may also
-- delete any entry of the trip.
DROP POLICY IF EXISTS journal_owner_delete ON public.journal_entries;
CREATE POLICY journal_owner_delete ON public.journal_entries
  FOR DELETE TO authenticated
  USING (public.is_trip_owner(trip_id));

CREATE OR REPLACE FUNCTION public.guard_journal_entry_update()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF current_user IN ('anon', 'authenticated')
     AND (NEW.user_id IS DISTINCT FROM OLD.user_id
          OR NEW.trip_id IS DISTINCT FROM OLD.trip_id) THEN
    RAISE EXCEPTION 'a journal entry''s author and trip cannot be changed'
      USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_journal_entries_guard_update ON public.journal_entries;
CREATE TRIGGER trg_journal_entries_guard_update
  BEFORE UPDATE ON public.journal_entries
  FOR EACH ROW EXECUTE FUNCTION public.guard_journal_entry_update();

-- ────────────────────────────────────────────────────────────
-- 2. journal-photos storage policies
-- ────────────────────────────────────────────────────────────
-- Trip id from an object path "<trip_id>/<file>", or NULL for any other
-- shape. Never raises, unlike casting storage.foldername(name)[1] to uuid
-- inline (Postgres doesn't promise to evaluate a regex guard first).
CREATE OR REPLACE FUNCTION public.storage_trip_folder(p_name TEXT)
RETURNS UUID
LANGUAGE sql
IMMUTABLE
STRICT
SET search_path = ''
AS $$
  SELECT CASE
    WHEN p_name ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/'
    THEN split_part(p_name, '/', 1)::uuid
  END;
$$;

-- Trips the caller owns or collaborates on. Used in policies as
-- `x = ANY (ARRAY(SELECT public.my_trip_ids()))`, which Postgres evaluates
-- once per statement (an InitPlan) rather than once per row.
CREATE OR REPLACE FUNCTION public.my_trip_ids()
RETURNS SETOF UUID
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT t.id FROM public.trips t WHERE t.user_id = auth.uid()
  UNION
  SELECT c.trip_id FROM public.trip_collaborators c WHERE c.user_id = auth.uid();
$$;

REVOKE EXECUTE ON FUNCTION public.my_trip_ids() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.my_trip_ids() TO authenticated;

-- Members of the trip see its photos; an uploader always sees their own
-- uploads (Postgres also applies SELECT policies to DELETE ... RETURNING, so
-- without this an ex-member could not remove what they uploaded).
-- Storage's list/search filter by name with LIKE, which isn't leakproof, so
-- this policy runs on every object in the bucket before the prefix filter:
-- it must stay cheap per row (no per-row membership queries).
DROP POLICY IF EXISTS journal_photos_select ON storage.objects;
CREATE POLICY journal_photos_select
ON storage.objects
FOR SELECT
TO authenticated
USING (
  bucket_id = 'journal-photos'
  AND (
    owner_id = (SELECT auth.uid())::text
    OR public.storage_trip_folder(name) = ANY (ARRAY(SELECT public.my_trip_ids()))
  )
);

DROP POLICY IF EXISTS journal_photos_insert ON storage.objects;
CREATE POLICY journal_photos_insert
ON storage.objects
FOR INSERT
TO authenticated
WITH CHECK (
  bucket_id = 'journal-photos'
  AND (
    public.is_trip_owner(public.storage_trip_folder(name))
    OR public.is_trip_editor(public.storage_trip_folder(name))
  )
);

-- Overwrite (upload with upsert): the trip owner, or an editor replacing
-- their own upload.
DROP POLICY IF EXISTS journal_photos_update ON storage.objects;
CREATE POLICY journal_photos_update
ON storage.objects
FOR UPDATE
TO authenticated
USING (
  bucket_id = 'journal-photos'
  AND (
    public.is_trip_owner(public.storage_trip_folder(name))
    OR (owner_id = (SELECT auth.uid())::text
        AND public.is_trip_editor(public.storage_trip_folder(name)))
  )
)
WITH CHECK (
  bucket_id = 'journal-photos'
  AND (
    public.is_trip_owner(public.storage_trip_folder(name))
    OR (owner_id = (SELECT auth.uid())::text
        AND public.is_trip_editor(public.storage_trip_folder(name)))
  )
);

-- Delete: the trip owner deletes anything in the trip; anyone deletes what
-- they uploaded (also after leaving the trip).
DROP POLICY IF EXISTS journal_photos_delete ON storage.objects;
CREATE POLICY journal_photos_delete
ON storage.objects
FOR DELETE
TO authenticated
USING (
  bucket_id = 'journal-photos'
  AND (
    public.is_trip_owner(public.storage_trip_folder(name))
    OR owner_id = (SELECT auth.uid())::text
  )
);

-- ────────────────────────────────────────────────────────────
-- 3. avatars: list/read only your own folder (public URLs still render)
-- ────────────────────────────────────────────────────────────
DROP POLICY IF EXISTS avatars_select ON storage.objects;
CREATE POLICY avatars_select
ON storage.objects
FOR SELECT
TO authenticated
USING (
  bucket_id = 'avatars'
  AND (storage.foldername(name))[1] = (SELECT auth.uid())::text
);

-- ────────────────────────────────────────────────────────────
-- 4. Bucket limits
-- ────────────────────────────────────────────────────────────
-- Avatars are picked at 512 px, journal photos at 1920 px (quality 85), so
-- these caps leave ample headroom. Uploads infer the MIME type from the file
-- extension (photo_<ms>.jpg / avatar.<ext>).
UPDATE storage.buckets
   SET file_size_limit = 5242880, -- 5 MB
       allowed_mime_types = ARRAY[
         'image/jpeg', 'image/png', 'image/webp',
         'image/heic', 'image/heif', 'image/gif'
       ]
 WHERE id = 'avatars';

UPDATE storage.buckets
   SET file_size_limit = 10485760, -- 10 MB
       allowed_mime_types = ARRAY[
         'image/jpeg', 'image/png', 'image/webp',
         'image/heic', 'image/heif'
       ]
 WHERE id = 'journal-photos';

-- ────────────────────────────────────────────────────────────
-- 5. Remove a deleted trip's journal photos
-- ────────────────────────────────────────────────────────────
-- The app deletes the photos through the Storage API before deleting the
-- trip; this catches every other path (cascades from account deletion,
-- dashboard/scripts). Removing the objects row makes the public URL 404; the
-- underlying blob is left for Storage to garbage-collect. Best-effort: a
-- failure here must never block deleting the trip.
CREATE OR REPLACE FUNCTION public.cleanup_trip_journal_photos()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  BEGIN
    -- Newer Storage versions reject direct deletes unless this is set.
    PERFORM set_config('storage.allow_delete_query', 'true', true);
    DELETE FROM storage.objects
     WHERE bucket_id = 'journal-photos'
       AND name LIKE OLD.id::text || '/%';
    PERFORM set_config('storage.allow_delete_query', 'false', true);
  EXCEPTION WHEN OTHERS THEN
    RAISE WARNING 'journal photo cleanup for trip % failed: %', OLD.id, SQLERRM;
  END;
  RETURN OLD;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.cleanup_trip_journal_photos() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_trips_cleanup_journal_photos ON public.trips;
CREATE TRIGGER trg_trips_cleanup_journal_photos
  AFTER DELETE ON public.trips
  FOR EACH ROW EXECUTE FUNCTION public.cleanup_trip_journal_photos();
