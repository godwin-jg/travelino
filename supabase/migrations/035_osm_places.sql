-- ============================================================
-- Travelino — Tourist places from OpenStreetMap (osm_places)
-- ============================================================
-- Route discovery, Explore and the trip map's nearby sheet read tourist
-- places from this table first, so most discovery costs no Google Places
-- call; Google Nearby Search stays the fallback where these rows are thin
-- (or where no country has been imported yet).
--
-- Rows are produced by tool/osm_import.py, one country at a time
-- (harvest from Overpass -> enrich from Wikidata and Wikimedia Commons ->
-- upload through osm_places_upsert, then osm_places_finish_run); see
-- docs/osm-places.md. Sources and licences:
--   OpenStreetMap  ODbL 1.0: the app shows "© OpenStreetMap contributors"
--                  (linking https://www.openstreetmap.org/copyright) wherever
--                  these places appear. This table is a Derivative Database;
--                  the import tool is the documented method that produces it.
--   Wikidata       CC0: sitelink count, English label and description.
--   Commons        one photo per place, kept only when its licence is CC0,
--                  public domain, CC BY or CC BY-SA, with the author, licence
--                  and file page the app shows as the photo credit.
-- Rows are lean (no tag dumps): the free plan's database is 500 MB.
--
-- Spatial lookups without PostGIS: cell = osm_cell(lat, lng) is a 0.1° grid
-- cell (btree). A search turns its circle (or each route point's circle) into
-- the covering cells (osm_cells_within), reads those rows, and keeps the ones
-- within the exact great-circle distance (haversine_m).
--
-- Read RPCs (SECURITY INVOKER, signed-in users; RLS read policy):
--   osm_places_nearby(p_lat, p_lng, p_radius_m, p_categories, p_limit)
--   osm_places_along_route(p_points, p_buffer_m, p_categories, p_limit)
-- Both return id, name, name_en, lat, lng, category, kind, sitelinks,
-- importance, description, image_url, image_page_url, image_author,
-- image_license, image_license_url, wikipedia, distance_m (along_route also
-- route_index), ordered by importance desc, distance asc.
--   name      the OSM name, as mapped locally (any script)
--   name_en   English name (OSM name:en, else the Wikidata English label);
--             NULL when unknown or identical to name
--   category  one of the stop categories (AppConstants.categories)
--   kind      finer kind for display: palace, fort, lake, zoo, temple, ...
--   p_categories matches category or kind; NULL or {} = everything.
--
-- Import RPCs (SECURITY DEFINER, service_role only):
--   osm_places_upsert(p_rows jsonb, p_run text) -> rows written
--   osm_places_finish_run(p_run, p_country_code, bbox optional) -> rows
--     deleted: the country's rows that the run did not write (places removed
--     from OSM). Rows of other countries are never touched, even where
--     country bounding boxes overlap (France/Switzerland, India/Nepal).
--
-- Access: RLS on; SELECT for authenticated (and service_role); nothing for
-- anon; no client writes.
--
-- Idempotent: safe to re-run.

-- ────────────────────────────────────────────────────────────
-- Geometry helpers
-- ────────────────────────────────────────────────────────────
-- 0.1° grid cell: row = floor((lat + 90) * 10), column = floor((lng + 180) * 10),
-- cell = row * 3600 + column. lng = 180 is the same meridian as -180 (column
-- 0) and lat = 90 joins the last row (1799), so every valid point has
-- exactly one cell and no two rows share a cell number.
CREATE OR REPLACE FUNCTION public.osm_cell(lat DOUBLE PRECISION, lng DOUBLE PRECISION)
RETURNS INT
LANGUAGE sql
IMMUTABLE
PARALLEL SAFE
SET search_path = ''
AS $$
  SELECT LEAST(floor((lat + 90) * 10)::int, 1799) * 3600
       + (floor((lng + 180) * 10)::int % 3600);
$$;

COMMENT ON FUNCTION public.osm_cell(DOUBLE PRECISION, DOUBLE PRECISION) IS
  '0.1° grid cell of a point: floor((lat + 90) * 10) * 3600 + floor((lng + 180) * 10) (lng 180 = column 0, lat 90 = row 1799).';

-- Great-circle distance in metres (haversine, mean Earth radius 6371 km, as
-- the app's own distance code).
CREATE OR REPLACE FUNCTION public.haversine_m(
  lat1 DOUBLE PRECISION,
  lng1 DOUBLE PRECISION,
  lat2 DOUBLE PRECISION,
  lng2 DOUBLE PRECISION
)
RETURNS DOUBLE PRECISION
LANGUAGE sql
IMMUTABLE
PARALLEL SAFE
SET search_path = ''
AS $$
  SELECT 2 * 6371000.0 * asin(LEAST(1.0, sqrt(
           power(sin(radians(lat2 - lat1) / 2), 2)
         + cos(radians(lat1)) * cos(radians(lat2))
           * power(sin(radians(lng2 - lng1) / 2), 2))));
$$;

COMMENT ON FUNCTION public.haversine_m(DOUBLE PRECISION, DOUBLE PRECISION, DOUBLE PRECISION, DOUBLE PRECISION) IS
  'Great-circle distance in metres between two lat/lng points (haversine, R = 6371 km).';

-- Every cell that can hold a point within p_radius_m (clamped to 50 km) of
-- (p_lat, p_lng). The circle's latitude span is ±θ (θ = radius / R) and its
-- widest longitude span asin(sin θ / cos lat); a circle reaching a pole
-- spans every longitude. Columns wrap across the antimeridian. A tiny margin
-- keeps points exactly on the circle. NULL/out-of-range input: no cells.
CREATE OR REPLACE FUNCTION public.osm_cells_within(
  p_lat      DOUBLE PRECISION,
  p_lng      DOUBLE PRECISION,
  p_radius_m DOUBLE PRECISION
)
RETURNS SETOF INT
LANGUAGE sql
IMMUTABLE
PARALLEL SAFE
ROWS 150
SET search_path = ''
AS $$
  WITH a AS (
    SELECT LEAST(GREATEST(p_radius_m, 0), 50000) / 6371000.0 AS theta
     WHERE p_lat BETWEEN -90 AND 90
       AND p_lng BETWEEN -180 AND 180
       AND p_radius_m IS NOT NULL
  ), b AS (
    SELECT degrees(a.theta) + 1e-6 AS dlat,
           CASE WHEN sin(a.theta) >= cos(radians(p_lat))
                THEN 180.0
                ELSE degrees(asin(sin(a.theta) / cos(radians(p_lat)))) + 1e-6
           END AS dlng
      FROM a
  )
  SELECT DISTINCT la * 3600 + ((lo % 3600) + 3600) % 3600
    FROM b,
         generate_series(GREATEST(floor((p_lat - b.dlat + 90) * 10)::int, 0),
                         LEAST(floor((p_lat + b.dlat + 90) * 10)::int, 1799)) AS la,
         generate_series(CASE WHEN b.dlng >= 180 THEN 0
                              ELSE floor((p_lng - b.dlng + 180) * 10)::int END,
                         CASE WHEN b.dlng >= 180 THEN 3599
                              ELSE floor((p_lng + b.dlng + 180) * 10)::int END) AS lo;
$$;

COMMENT ON FUNCTION public.osm_cells_within(DOUBLE PRECISION, DOUBLE PRECISION, DOUBLE PRECISION) IS
  'osm_cell numbers covering a circle (radius clamped to 50 km); wraps at the antimeridian, spans all longitudes at the poles.';

-- ────────────────────────────────────────────────────────────
-- Table
-- ────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.osm_places (
  id                TEXT PRIMARY KEY CHECK (id ~ '^osm:[nwr][1-9][0-9]{0,18}$'),
  name              TEXT NOT NULL CHECK (char_length(name) BETWEEN 1 AND 200),
  name_en           TEXT CHECK (char_length(name_en) BETWEEN 1 AND 200),
  lat               DOUBLE PRECISION NOT NULL CHECK (lat BETWEEN -90 AND 90),
  lng               DOUBLE PRECISION NOT NULL CHECK (lng BETWEEN -180 AND 180),
  cell              INT NOT NULL GENERATED ALWAYS AS (public.osm_cell(lat, lng)) STORED,
  category          TEXT NOT NULL CHECK (category IN (
                      'temple', 'mountain', 'beach', 'waterfall', 'museum',
                      'restaurant', 'cafe', 'hotel', 'petrol_station',
                      'ev_station', 'parking', 'viewpoint', 'park', 'market',
                      'other')),
  kind              TEXT CHECK (kind ~ '^[a-z][a-z0-9_]{0,39}$'),
  wikidata          TEXT CHECK (wikidata ~ '^Q[1-9][0-9]{0,11}$'),
  wikipedia         TEXT,
  sitelinks         INT  NOT NULL DEFAULT 0 CHECK (sitelinks >= 0),
  importance        REAL NOT NULL DEFAULT 0 CHECK (importance BETWEEN 0 AND 1),
  description       TEXT,
  image_url         TEXT,
  image_page_url    TEXT,
  image_author      TEXT,
  image_license     TEXT,
  image_license_url TEXT,
  country_code      TEXT CHECK (country_code ~ '^[A-Z]{2}$'),
  osm_version       INT,
  imported_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
  import_run        TEXT
);

COMMENT ON TABLE public.osm_places IS
  'Tourist places from OpenStreetMap (ODbL, © OpenStreetMap contributors) + Wikidata (CC0) + Wikimedia Commons photos (CC0/PD/CC BY/CC BY-SA, credited). Written only by tool/osm_import.py through osm_places_upsert / osm_places_finish_run.';
COMMENT ON COLUMN public.osm_places.id IS 'osm:n<id> / osm:w<id> / osm:r<id> (node, way, relation).';
COMMENT ON COLUMN public.osm_places.name_en IS 'English name (OSM name:en, else Wikidata English label); NULL when unknown or equal to name.';
COMMENT ON COLUMN public.osm_places.cell IS 'osm_cell(lat, lng), kept by the database.';
COMMENT ON COLUMN public.osm_places.importance IS '0..1: kind base + log-scaled Wikidata sitelinks (dominant) + photo + Wikipedia article.';
COMMENT ON COLUMN public.osm_places.wikipedia IS 'https URL of the Wikipedia article (English when Wikidata has one).';
COMMENT ON COLUMN public.osm_places.import_run IS 'Run id of the import that last wrote the row; osm_places_finish_run deletes a country''s rows from older runs.';

CREATE INDEX IF NOT EXISTS idx_osm_places_cell
  ON public.osm_places(cell);
CREATE INDEX IF NOT EXISTS idx_osm_places_wikidata
  ON public.osm_places(wikidata) WHERE wikidata IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_osm_places_import_run
  ON public.osm_places(import_run);
-- osm_places_finish_run works country by country.
CREATE INDEX IF NOT EXISTS idx_osm_places_country_run
  ON public.osm_places(country_code, import_run);

-- ────────────────────────────────────────────────────────────
-- RLS and privileges: read-only for signed-in users
-- ────────────────────────────────────────────────────────────
ALTER TABLE public.osm_places ENABLE ROW LEVEL SECURITY;

-- Drop any policy a hand-made table may carry, then the one read policy.
DO $$
DECLARE
  p RECORD;
BEGIN
  FOR p IN
    SELECT policyname FROM pg_policies
     WHERE schemaname = 'public' AND tablename = 'osm_places'
  LOOP
    EXECUTE format('DROP POLICY %I ON public.osm_places', p.policyname);
  END LOOP;
END;
$$;

CREATE POLICY osm_places_read ON public.osm_places
  FOR SELECT TO authenticated
  USING (true);

-- Supabase's default privileges grant every new table to anon,
-- authenticated and service_role; REVOKE ALL also clears column grants.
-- Writes go through the import RPCs only (service role).
REVOKE ALL ON TABLE public.osm_places FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.osm_places TO authenticated, service_role;

-- ────────────────────────────────────────────────────────────
-- osm_places_nearby
-- ────────────────────────────────────────────────────────────
-- Places within p_radius_m (clamped to 50 000 m) of (p_lat, p_lng), at most
-- p_limit rows (default 60, clamped to 0..200), most important first, then
-- nearest. p_categories filters on category or kind (NULL or {} = all).
-- NULL or out-of-range coordinates, or a radius <= 0: no rows.
CREATE OR REPLACE FUNCTION public.osm_places_nearby(
  p_lat        DOUBLE PRECISION,
  p_lng        DOUBLE PRECISION,
  p_radius_m   INT,
  p_categories TEXT[] DEFAULT NULL,
  p_limit      INT DEFAULT 60
)
RETURNS TABLE (
  id                TEXT,
  name              TEXT,
  name_en           TEXT,
  lat               DOUBLE PRECISION,
  lng               DOUBLE PRECISION,
  category          TEXT,
  kind              TEXT,
  sitelinks         INT,
  importance        REAL,
  description       TEXT,
  image_url         TEXT,
  image_page_url    TEXT,
  image_author      TEXT,
  image_license     TEXT,
  image_license_url TEXT,
  wikipedia         TEXT,
  distance_m        DOUBLE PRECISION
)
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = ''
AS $$
  WITH q AS (
    SELECT LEAST(p_radius_m, 50000)::DOUBLE PRECISION AS r,
           CASE WHEN cardinality(p_categories) > 0 THEN p_categories END AS cats
     WHERE p_lat BETWEEN -90 AND 90
       AND p_lng BETWEEN -180 AND 180
       AND p_radius_m > 0
  ), cells AS (
    SELECT c.cell
      FROM q, public.osm_cells_within(p_lat, p_lng, q.r) AS c(cell)
  )
  SELECT o.id, o.name, o.name_en, o.lat, o.lng, o.category, o.kind,
         o.sitelinks, o.importance, o.description, o.image_url,
         o.image_page_url, o.image_author, o.image_license,
         o.image_license_url, o.wikipedia, d.m
    FROM q
    JOIN cells ON true
    JOIN public.osm_places o ON o.cell = cells.cell
   CROSS JOIN LATERAL (SELECT public.haversine_m(p_lat, p_lng, o.lat, o.lng) AS m) d
   WHERE d.m <= q.r
     AND (q.cats IS NULL OR o.category = ANY (q.cats) OR o.kind = ANY (q.cats))
   ORDER BY o.importance DESC, d.m, o.id
   LIMIT LEAST(GREATEST(COALESCE(p_limit, 60), 0), 200);
$$;

COMMENT ON FUNCTION public.osm_places_nearby(DOUBLE PRECISION, DOUBLE PRECISION, INT, TEXT[], INT) IS
  'Tourist places within p_radius_m (<= 50 km) of a point, importance desc then distance; p_categories matches category or kind; limit <= 200.';

-- ────────────────────────────────────────────────────────────
-- osm_places_along_route
-- ────────────────────────────────────────────────────────────
-- Places within p_buffer_m (clamped to 30 000 m) of any route point.
-- p_points is [[lat, lng], ...] (objects {"lat":..,"lng":..} are accepted
-- too), sampled by the client every ~5 km; at most 300 points are used: a
-- longer list is thinned to 300 evenly spaced points (first and last kept).
-- Invalid points and points beyond ±85° latitude are skipped. Each place is
-- returned once, with distance_m to its nearest point and route_index = that
-- point's 0-based position in p_points (ties: the earlier point). At most
-- p_limit rows (default 150, clamped to 0..500), most important first, then
-- nearest. p_categories as in osm_places_nearby.
CREATE OR REPLACE FUNCTION public.osm_places_along_route(
  p_points     JSONB,
  p_buffer_m   INT,
  p_categories TEXT[] DEFAULT NULL,
  p_limit      INT DEFAULT 150
)
RETURNS TABLE (
  id                TEXT,
  name              TEXT,
  name_en           TEXT,
  lat               DOUBLE PRECISION,
  lng               DOUBLE PRECISION,
  category          TEXT,
  kind              TEXT,
  sitelinks         INT,
  importance        REAL,
  description       TEXT,
  image_url         TEXT,
  image_page_url    TEXT,
  image_author      TEXT,
  image_license     TEXT,
  image_license_url TEXT,
  wikipedia         TEXT,
  distance_m        DOUBLE PRECISION,
  route_index       INT
)
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = ''
AS $$
  WITH q AS (
    SELECT LEAST(p_buffer_m, 30000)::DOUBLE PRECISION AS r,
           LEAST(p_buffer_m, 30000) / 6371000.0 AS theta,
           CASE WHEN cardinality(p_categories) > 0 THEN p_categories END AS cats
     WHERE p_buffer_m > 0
       AND jsonb_typeof(p_points) = 'array'
  ), raw AS (
    SELECT (e.ord - 1)::INT AS idx,
           CASE WHEN jsonb_typeof(e.item) = 'array'
                 AND jsonb_typeof(e.item -> 0) = 'number'
                 AND jsonb_typeof(e.item -> 1) = 'number'
                THEN e.item -> 0
                WHEN jsonb_typeof(e.item) = 'object'
                 AND jsonb_typeof(e.item -> 'lat') = 'number'
                 AND jsonb_typeof(e.item -> 'lng') = 'number'
                THEN e.item -> 'lat'
           END::NUMERIC AS lat,
           CASE WHEN jsonb_typeof(e.item) = 'array'
                 AND jsonb_typeof(e.item -> 0) = 'number'
                 AND jsonb_typeof(e.item -> 1) = 'number'
                THEN e.item -> 1
                WHEN jsonb_typeof(e.item) = 'object'
                 AND jsonb_typeof(e.item -> 'lat') = 'number'
                 AND jsonb_typeof(e.item -> 'lng') = 'number'
                THEN e.item -> 'lng'
           END::NUMERIC AS lng
      FROM q, jsonb_array_elements(p_points) WITH ORDINALITY AS e(item, ord)
  ), n AS (
    SELECT count(*) AS total FROM raw
  ), pts AS (
    -- dlng: the widest longitude offset of the point's circle (360 when it
    -- reaches a pole), for the exact bounding-box prefilter below.
    SELECT r.idx, r.lat::DOUBLE PRECISION AS lat, r.lng::DOUBLE PRECISION AS lng,
           cos(radians(r.lat::DOUBLE PRECISION)) AS coslat,
           CASE WHEN sin(q.theta) >= cos(radians(r.lat::DOUBLE PRECISION)) THEN 360.0
                ELSE degrees(asin(sin(q.theta) / cos(radians(r.lat::DOUBLE PRECISION)))) + 1e-6
           END AS dlng
      FROM raw r, n, q
     WHERE r.lat BETWEEN -85 AND 85
       AND r.lng BETWEEN -180 AND 180
       AND (n.total <= 300
            OR r.idx IN (SELECT round(g * (n.total - 1) / 299.0)::INT
                           FROM generate_series(0, 299) AS g))
  ), pc AS (
    SELECT p.idx, p.lat, p.lng, p.coslat, p.dlng, c.cell
      FROM pts p, q, public.osm_cells_within(p.lat, p.lng, q.r) AS c(cell)
  ), cand AS (
    SELECT o.*, cos(radians(o.lat)) AS coslat
      FROM public.osm_places o, q
     WHERE o.cell IN (SELECT DISTINCT pc.cell FROM pc)
       AND (q.cats IS NULL OR o.category = ANY (q.cats) OR o.kind = ANY (q.cats))
  ), best AS (
    -- Every (place, point) pair in shared cells: a bounding-box prefilter
    -- (a superset of the circle), then the haversine distance, inlined
    -- (same formula as haversine_m; a function call per pair is ~6x slower
    -- on dense routes).
    SELECT DISTINCT ON (c.id) c.id, pc.idx, d.m
      FROM cand c
      JOIN pc ON pc.cell = c.cell
     CROSS JOIN q
     CROSS JOIN LATERAL (SELECT 2 * 6371000.0 * asin(LEAST(1.0, sqrt(
                  power(sin(radians(c.lat - pc.lat) / 2), 2)
                + pc.coslat * c.coslat * power(sin(radians(c.lng - pc.lng) / 2), 2)))) AS m) d
     WHERE abs(c.lat - pc.lat) <= degrees(q.theta) + 1e-6
       AND (abs(c.lng - pc.lng) <= pc.dlng OR abs(c.lng - pc.lng) >= 360 - pc.dlng)
       AND d.m <= q.r
     ORDER BY c.id, d.m, pc.idx
  )
  SELECT c.id, c.name, c.name_en, c.lat, c.lng, c.category, c.kind,
         c.sitelinks, c.importance, c.description, c.image_url,
         c.image_page_url, c.image_author, c.image_license,
         c.image_license_url, c.wikipedia, b.m, b.idx
    FROM best b
    JOIN cand c ON c.id = b.id
   ORDER BY c.importance DESC, b.m, c.id
   LIMIT LEAST(GREATEST(COALESCE(p_limit, 150), 0), 500);
$$;

COMMENT ON FUNCTION public.osm_places_along_route(JSONB, INT, TEXT[], INT) IS
  'Tourist places within p_buffer_m (<= 30 km) of route points [[lat,lng],...] (<= 300 used), each once with distance_m and route_index of its nearest point; limit <= 500.';

-- ────────────────────────────────────────────────────────────
-- Import helpers (internal: not callable through the API)
-- ────────────────────────────────────────────────────────────
-- A JSON string, control characters and runs of whitespace collapsed to one
-- space, trimmed, clamped to p_max characters; NULL for anything else or an
-- empty string.
CREATE OR REPLACE FUNCTION public.osm_jtext(p JSONB, p_max INT)
RETURNS TEXT
LANGUAGE sql
IMMUTABLE
PARALLEL SAFE
SET search_path = ''
AS $$
  SELECT CASE WHEN jsonb_typeof(p) = 'string' THEN
           NULLIF(btrim(left(btrim(regexp_replace(p #>> '{}', '[[:space:][:cntrl:]]+', ' ', 'g')),
                             p_max)), '')
         END;
$$;

-- A JSON number as numeric (no float overflow on huge values); NULL for
-- anything else.
CREATE OR REPLACE FUNCTION public.osm_jnum(p JSONB)
RETURNS NUMERIC
LANGUAGE sql
IMMUTABLE
PARALLEL SAFE
SET search_path = ''
AS $$
  SELECT CASE WHEN jsonb_typeof(p) = 'number' THEN p::NUMERIC END;
$$;

-- ────────────────────────────────────────────────────────────
-- osm_places_upsert (import: service role)
-- ────────────────────────────────────────────────────────────
-- Inserts or replaces up to 1000 rows by id, stamping imported_at = now()
-- and import_run = p_run; returns the number of rows written. Each row is an
-- object with the column names as keys; unknown keys are ignored and cell is
-- computed by the database. A row is skipped (not counted) unless it has
--   id            osm:n|w|r<digits>
--   name          non-empty string
--   lat, lng      numbers within -90..90 / -180..180
--   category      one of the stop categories
--   country_code  ISO 3166-1 alpha-2 (osm_places_finish_run works per country)
-- Optional values that don't validate are stored as NULL (sitelinks and
-- importance as 0): kind ([a-z0-9_]), wikidata (Q-id), wikipedia (https
-- Wikipedia article), sitelinks (>= 0), importance (clamped to 0..1),
-- osm_version (>= 1), text clamped (name/name_en 200, description 500,
-- image_author 120). The photo is kept only as a whole: an https Commons
-- image URL with a CC0 / Public domain / CC BY / CC BY-SA licence (and an
-- author for CC BY*); otherwise all image_* fields are NULL. A repeated id
-- in one call: the last one wins.
CREATE OR REPLACE FUNCTION public.osm_places_upsert(p_rows JSONB, p_run TEXT)
RETURNS INT
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_n INT;
  c_max_rows CONSTANT INT := 1000;
BEGIN
  IF p_run IS NULL OR p_run !~ '^[A-Za-z0-9][A-Za-z0-9._:-]{0,63}$' THEN
    RAISE EXCEPTION 'osm_places_upsert: invalid run id (letters, digits, . _ : -; at most 64)'
      USING ERRCODE = '22023';
  END IF;
  IF p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array' THEN
    RAISE EXCEPTION 'osm_places_upsert: p_rows must be a JSON array'
      USING ERRCODE = '22023';
  END IF;
  IF jsonb_array_length(p_rows) > c_max_rows THEN
    RAISE EXCEPTION 'osm_places_upsert: at most % rows per call', c_max_rows
      USING ERRCODE = '22023';
  END IF;

  WITH src AS (
    SELECT x.item AS j, x.ord
      FROM jsonb_array_elements(p_rows) WITH ORDINALITY AS x(item, ord)
     WHERE jsonb_typeof(x.item) = 'object'
  ), f AS (
    SELECT s.ord,
           public.osm_jtext(s.j -> 'id', 40)               AS id,
           public.osm_jtext(s.j -> 'name', 200)            AS name,
           public.osm_jtext(s.j -> 'name_en', 200)         AS name_en,
           public.osm_jnum(s.j -> 'lat')                   AS lat,
           public.osm_jnum(s.j -> 'lng')                   AS lng,
           public.osm_jtext(s.j -> 'category', 40)         AS category,
           public.osm_jtext(s.j -> 'kind', 40)             AS kind,
           public.osm_jtext(s.j -> 'wikidata', 20)         AS wikidata,
           public.osm_jtext(s.j -> 'wikipedia', 1024)      AS wikipedia,
           public.osm_jnum(s.j -> 'sitelinks')             AS sitelinks,
           public.osm_jnum(s.j -> 'importance')            AS importance,
           public.osm_jtext(s.j -> 'description', 500)     AS description,
           public.osm_jtext(s.j -> 'image_url', 1024)      AS image_url,
           public.osm_jtext(s.j -> 'image_page_url', 1024) AS image_page_url,
           public.osm_jtext(s.j -> 'image_author', 120)    AS image_author,
           public.osm_jtext(s.j -> 'image_license', 60)    AS image_license,
           public.osm_jtext(s.j -> 'image_license_url', 512) AS image_license_url,
           public.osm_jtext(s.j -> 'country_code', 2)      AS country_code,
           public.osm_jnum(s.j -> 'osm_version')           AS osm_version
      FROM src s
  ), ok AS (
    SELECT f.*,
           f.image_url ~ '^https://(upload|thumb)\.wikimedia\.org/[^[:space:]]+$'
           AND f.image_license ~* '^(CC0|Public domain|CC BY(-SA)? [1-4]\.[05]( [a-z-]{2,12})?)$'
           AND (f.image_license !~* '^CC BY' OR f.image_author IS NOT NULL) AS photo_ok
      FROM f
     WHERE f.id ~ '^osm:[nwr][1-9][0-9]{0,18}$'
       AND f.name IS NOT NULL
       AND f.lat BETWEEN -90 AND 90
       AND f.lng BETWEEN -180 AND 180
       AND f.category IN ('temple', 'mountain', 'beach', 'waterfall', 'museum',
                          'restaurant', 'cafe', 'hotel', 'petrol_station',
                          'ev_station', 'parking', 'viewpoint', 'park',
                          'market', 'other')
       AND f.country_code ~ '^[A-Z]{2}$'
  ), last AS (
    SELECT DISTINCT ON (ok.id) ok.*
      FROM ok
     ORDER BY ok.id, ok.ord DESC
  )
  INSERT INTO public.osm_places AS o (
    id, name, name_en, lat, lng, category, kind, wikidata, wikipedia,
    sitelinks, importance, description, image_url, image_page_url,
    image_author, image_license, image_license_url, country_code,
    osm_version, imported_at, import_run)
  SELECT l.id,
         l.name,
         NULLIF(l.name_en, l.name),
         l.lat::DOUBLE PRECISION,
         l.lng::DOUBLE PRECISION,
         l.category,
         CASE WHEN l.kind ~ '^[a-z][a-z0-9_]{0,39}$' THEN l.kind END,
         CASE WHEN l.wikidata ~ '^Q[1-9][0-9]{0,11}$' THEN l.wikidata END,
         CASE WHEN l.wikipedia ~ '^https://[a-z][a-z0-9-]{0,30}\.(m\.)?wikipedia\.org/wiki/[^[:space:]]+$'
              THEN l.wikipedia END,
         CASE WHEN l.sitelinks >= 0 THEN LEAST(trunc(l.sitelinks), 100000)::INT ELSE 0 END,
         CASE WHEN l.importance IS NULL THEN 0
              ELSE LEAST(GREATEST(l.importance, 0), 1)::REAL END,
         l.description,
         CASE WHEN l.photo_ok THEN l.image_url END,
         CASE WHEN l.photo_ok
               AND l.image_page_url ~ '^https://commons\.wikimedia\.org/wiki/[^[:space:]]+$'
              THEN l.image_page_url END,
         CASE WHEN l.photo_ok THEN l.image_author END,
         CASE WHEN l.photo_ok THEN l.image_license END,
         CASE WHEN l.photo_ok AND l.image_license_url ~ '^https?://[^[:space:]]+$'
              THEN l.image_license_url END,
         l.country_code,
         CASE WHEN l.osm_version BETWEEN 1 AND 2147483647 THEN trunc(l.osm_version)::INT END,
         now(),
         p_run
    FROM last l
  ON CONFLICT (id) DO UPDATE
    SET name              = EXCLUDED.name,
        name_en           = EXCLUDED.name_en,
        lat               = EXCLUDED.lat,
        lng               = EXCLUDED.lng,
        category          = EXCLUDED.category,
        kind              = EXCLUDED.kind,
        wikidata          = EXCLUDED.wikidata,
        wikipedia         = EXCLUDED.wikipedia,
        sitelinks         = EXCLUDED.sitelinks,
        importance        = EXCLUDED.importance,
        description       = EXCLUDED.description,
        image_url         = EXCLUDED.image_url,
        image_page_url    = EXCLUDED.image_page_url,
        image_author      = EXCLUDED.image_author,
        image_license     = EXCLUDED.image_license,
        image_license_url = EXCLUDED.image_license_url,
        country_code      = EXCLUDED.country_code,
        osm_version       = EXCLUDED.osm_version,
        imported_at       = EXCLUDED.imported_at,
        import_run        = EXCLUDED.import_run;

  GET DIAGNOSTICS v_n = ROW_COUNT;
  RETURN v_n;
END;
$$;

COMMENT ON FUNCTION public.osm_places_upsert(JSONB, TEXT) IS
  'Import (service role): upsert up to 1000 osm_places rows by id for run p_run; invalid rows are skipped; returns rows written.';

-- ────────────────────────────────────────────────────────────
-- osm_places_finish_run (import: service role)
-- ────────────────────────────────────────────────────────────
-- After a country's upload: deletes that country's rows (country_code =
-- p_country_code) whose import_run is not p_run, i.e. places the new import
-- no longer contains. Returns the number deleted. Only that country's rows
-- are ever considered, so neighbours whose bounding boxes overlap keep their
-- rows. An optional bbox (all four values) limits the clean-up to a partial
-- import of that area.
-- Refuses (and deletes nothing) when p_run wrote no row of that country in
-- the area (a typo'd run id would otherwise wipe the country), or when rows
-- of that country written after p_run's last write exist (finishing an old
-- run would delete a newer import).
CREATE OR REPLACE FUNCTION public.osm_places_finish_run(
  p_run          TEXT,
  p_country_code TEXT,
  p_min_lat      DOUBLE PRECISION DEFAULT NULL,
  p_min_lng      DOUBLE PRECISION DEFAULT NULL,
  p_max_lat      DOUBLE PRECISION DEFAULT NULL,
  p_max_lng      DOUBLE PRECISION DEFAULT NULL
)
RETURNS INT
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_bbox BOOLEAN;
  v_last TIMESTAMPTZ;
  v_n    INT;
BEGIN
  IF p_run IS NULL OR p_run !~ '^[A-Za-z0-9][A-Za-z0-9._:-]{0,63}$' THEN
    RAISE EXCEPTION 'osm_places_finish_run: invalid run id' USING ERRCODE = '22023';
  END IF;
  IF p_country_code IS NULL OR p_country_code !~ '^[A-Z]{2}$' THEN
    RAISE EXCEPTION 'osm_places_finish_run: p_country_code must be an ISO 3166-1 alpha-2 code'
      USING ERRCODE = '22023';
  END IF;

  v_bbox := p_min_lat IS NOT NULL OR p_min_lng IS NOT NULL
         OR p_max_lat IS NOT NULL OR p_max_lng IS NOT NULL;
  IF v_bbox AND NOT COALESCE(
       p_min_lat BETWEEN -90 AND 90 AND p_max_lat BETWEEN -90 AND 90
       AND p_min_lng BETWEEN -180 AND 180 AND p_max_lng BETWEEN -180 AND 180
       AND p_min_lat <= p_max_lat AND p_min_lng <= p_max_lng, false) THEN
    RAISE EXCEPTION 'osm_places_finish_run: bbox needs all four values, in range, min <= max'
      USING ERRCODE = '22023';
  END IF;

  SELECT max(o.imported_at) INTO v_last
    FROM public.osm_places o
   WHERE o.country_code = p_country_code
     AND o.import_run = p_run
     AND (NOT v_bbox OR (o.lat BETWEEN p_min_lat AND p_max_lat
                         AND o.lng BETWEEN p_min_lng AND p_max_lng));
  IF v_last IS NULL THEN
    RAISE EXCEPTION 'osm_places_finish_run: run % wrote no % rows%; nothing deleted',
      p_run, p_country_code, CASE WHEN v_bbox THEN ' in this bbox' ELSE '' END
      USING ERRCODE = 'P0002';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.osm_places o
     WHERE o.country_code = p_country_code
       AND o.import_run IS DISTINCT FROM p_run
       AND o.imported_at > v_last
       AND (NOT v_bbox OR (o.lat BETWEEN p_min_lat AND p_max_lat
                           AND o.lng BETWEEN p_min_lng AND p_max_lng))
  ) THEN
    RAISE EXCEPTION 'osm_places_finish_run: % has rows imported after run %; finish the newest run instead',
      p_country_code, p_run
      USING ERRCODE = '55000';
  END IF;

  DELETE FROM public.osm_places o
   WHERE o.country_code = p_country_code
     AND o.import_run IS DISTINCT FROM p_run
     AND (NOT v_bbox OR (o.lat BETWEEN p_min_lat AND p_max_lat
                         AND o.lng BETWEEN p_min_lng AND p_max_lng));
  GET DIAGNOSTICS v_n = ROW_COUNT;
  RETURN v_n;
END;
$$;

COMMENT ON FUNCTION public.osm_places_finish_run(TEXT, TEXT, DOUBLE PRECISION, DOUBLE PRECISION, DOUBLE PRECISION, DOUBLE PRECISION) IS
  'Import (service role): delete a country''s rows not written by run p_run (optionally only inside a bbox); returns rows deleted.';

-- ────────────────────────────────────────────────────────────
-- Function privileges
-- ────────────────────────────────────────────────────────────
-- Supabase's default privileges let anon/authenticated/service_role (and
-- PUBLIC) execute every new function; start from nothing, then grant.
REVOKE ALL ON FUNCTION public.osm_cell(DOUBLE PRECISION, DOUBLE PRECISION)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.haversine_m(DOUBLE PRECISION, DOUBLE PRECISION, DOUBLE PRECISION, DOUBLE PRECISION)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.osm_cells_within(DOUBLE PRECISION, DOUBLE PRECISION, DOUBLE PRECISION)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.osm_places_nearby(DOUBLE PRECISION, DOUBLE PRECISION, INT, TEXT[], INT)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.osm_places_along_route(JSONB, INT, TEXT[], INT)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.osm_jtext(JSONB, INT)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.osm_jnum(JSONB)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.osm_places_upsert(JSONB, TEXT)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.osm_places_finish_run(TEXT, TEXT, DOUBLE PRECISION, DOUBLE PRECISION, DOUBLE PRECISION, DOUBLE PRECISION)
  FROM PUBLIC, anon, authenticated, service_role;

-- The read RPCs run as the caller, so the caller also needs the helpers.
GRANT EXECUTE ON FUNCTION public.osm_cell(DOUBLE PRECISION, DOUBLE PRECISION)
  TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.haversine_m(DOUBLE PRECISION, DOUBLE PRECISION, DOUBLE PRECISION, DOUBLE PRECISION)
  TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.osm_cells_within(DOUBLE PRECISION, DOUBLE PRECISION, DOUBLE PRECISION)
  TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.osm_places_nearby(DOUBLE PRECISION, DOUBLE PRECISION, INT, TEXT[], INT)
  TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.osm_places_along_route(JSONB, INT, TEXT[], INT)
  TO authenticated, service_role;

-- Import: the owner's tool, with the service-role key.
GRANT EXECUTE ON FUNCTION public.osm_places_upsert(JSONB, TEXT) TO service_role;
GRANT EXECUTE ON FUNCTION public.osm_places_finish_run(TEXT, TEXT, DOUBLE PRECISION, DOUBLE PRECISION, DOUBLE PRECISION, DOUBLE PRECISION)
  TO service_role;
