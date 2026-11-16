-- ============================================================
-- Travelino — Atomic stop reordering
-- ============================================================
-- StopRepository.reorderStops: sets order_index = position (0-based) in
-- p_stop_ids for the stops of p_trip_id, in one statement, so a dropped
-- connection can't leave the trip half re-indexed. SECURITY INVOKER: the
-- stops RLS policies apply (trip owner and editors may update). Ids that are
-- not stops of p_trip_id are ignored.

CREATE OR REPLACE FUNCTION public.reorder_stops(
  p_trip_id  UUID,
  p_stop_ids UUID[]
)
RETURNS VOID
LANGUAGE sql
VOLATILE
SECURITY INVOKER
SET search_path = public
AS $$
  UPDATE public.stops s
     SET order_index = o.ord - 1
    FROM unnest(p_stop_ids) WITH ORDINALITY AS o(stop_id, ord)
   WHERE s.id = o.stop_id
     AND s.trip_id = p_trip_id
     AND s.order_index IS DISTINCT FROM (o.ord - 1)::int;
$$;

REVOKE EXECUTE ON FUNCTION public.reorder_stops(UUID, UUID[]) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.reorder_stops(UUID, UUID[]) TO authenticated;
