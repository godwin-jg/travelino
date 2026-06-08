-- Ensure journal photo bucket exists and is public (app uses getPublicUrl).
INSERT INTO storage.buckets (id, name, public)
VALUES ('journal-photos', 'journal-photos', true)
ON CONFLICT (id) DO UPDATE
SET public = EXCLUDED.public;

-- Folder convention in app: "<trip_id>/<file_name>".
-- Permissions mirror journal entry rules (trip owner or trip editor).

DROP POLICY IF EXISTS journal_photos_insert ON storage.objects;
CREATE POLICY journal_photos_insert
ON storage.objects
FOR INSERT
TO authenticated
WITH CHECK (
  bucket_id = 'journal-photos'
  AND (storage.foldername(name))[1] IS NOT NULL
  AND (storage.foldername(name))[1] ~* '^[0-9a-f-]{36}$'
  AND (
    public.is_trip_owner(((storage.foldername(name))[1])::uuid)
    OR public.is_trip_editor(((storage.foldername(name))[1])::uuid)
  )
);

DROP POLICY IF EXISTS journal_photos_update ON storage.objects;
CREATE POLICY journal_photos_update
ON storage.objects
FOR UPDATE
TO authenticated
USING (
  bucket_id = 'journal-photos'
  AND (storage.foldername(name))[1] IS NOT NULL
  AND (storage.foldername(name))[1] ~* '^[0-9a-f-]{36}$'
  AND (
    public.is_trip_owner(((storage.foldername(name))[1])::uuid)
    OR public.is_trip_editor(((storage.foldername(name))[1])::uuid)
  )
)
WITH CHECK (
  bucket_id = 'journal-photos'
  AND (storage.foldername(name))[1] IS NOT NULL
  AND (storage.foldername(name))[1] ~* '^[0-9a-f-]{36}$'
  AND (
    public.is_trip_owner(((storage.foldername(name))[1])::uuid)
    OR public.is_trip_editor(((storage.foldername(name))[1])::uuid)
  )
);

DROP POLICY IF EXISTS journal_photos_delete ON storage.objects;
CREATE POLICY journal_photos_delete
ON storage.objects
FOR DELETE
TO authenticated
USING (
  bucket_id = 'journal-photos'
  AND (storage.foldername(name))[1] IS NOT NULL
  AND (storage.foldername(name))[1] ~* '^[0-9a-f-]{36}$'
  AND (
    public.is_trip_owner(((storage.foldername(name))[1])::uuid)
    OR public.is_trip_editor(((storage.foldername(name))[1])::uuid)
  )
);

-- Optional authenticated read via API client. Public bucket URLs also work.
DROP POLICY IF EXISTS journal_photos_select ON storage.objects;
CREATE POLICY journal_photos_select
ON storage.objects
FOR SELECT
TO authenticated
USING (bucket_id = 'journal-photos');
