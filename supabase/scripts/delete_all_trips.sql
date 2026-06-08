-- Deletes every trip and dependent rows (CASCADE from schema):
-- stops, trip_collaborators, journal_entries; stop_visits via stops.
-- Run in Supabase Dashboard → SQL Editor (postgres role), or psql with DB URL.
DELETE FROM public.trips;
