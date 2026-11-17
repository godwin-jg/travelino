# Tourist places from OpenStreetMap (`osm_places`)

Route discovery, Explore and the trip map's nearby sheet read tourist places
from our own Postgres table first, built from **OpenStreetMap** (places),
**Wikidata** (fame, English name and description) and **Wikimedia Commons**
(one freely licensed photo). Google Nearby Search stays the fallback only
where these rows are thin, or in countries not imported yet. So most
discovery costs no Google Places call and needs no Google photo.

- Table + RPCs: `supabase/migrations/035_osm_places.sql`
- Import tool (Python 3.9+, standard library only, the owner runs it):
  `tool/osm_import.py`, tests `tool/osm_import_test.py`
- App side: `lib/core/services/osm_places_service.dart`,
  `lib/shared/widgets/osm_attribution.dart`

The import works for any country (`--country IN`, `--countries IN,NP,FR`,
`--countries @file`, `--countries all`). India is the first import and the
worked example below; it is not the only target.

## How it works

```
harvest   Overpass API ──► <CC>.harvest.osm.jsonl    named tourist features of one country
enrich    Wikidata + Commons ──► <CC>.enriched.osm.jsonl   + fame, English name, photo, importance
upload    Supabase RPCs ──► public.osm_places          upsert by id, then remove places gone from OSM
```

Every network request is cached under the work dir (`tool/.osm_work/`,
git-ignored, like `*.osm.jsonl`). Re-running a command that stopped (network,
Ctrl-C, a busy server) resumes from the cache; finished countries are rebuilt
from it in seconds. Cached answers older than 20 days are fetched again
(`--cache-days`), so a monthly refresh always gets fresh data.

### What is kept

A feature needs a `name` and one of:

| OSM tags | kept | category / kind |
|---|---|---|
| `tourism` = attraction, viewpoint, museum, gallery, zoo, aquarium, theme_park | always | viewpoint/attraction, viewpoint/viewpoint, museum/museum, museum/gallery, park/zoo, museum/aquarium, other/theme_park; a bare attraction with a religion tag, or whose name ends in Temple/Church/Mosque/… ("Chennakesava Temple", not "Temple Bar"), is temple/<worship kind> |
| `historic` = fort, castle, palace, monument, ruins, archaeological_site | always | viewpoint / fort, castle (palace or fort by `castle_type`), palace, monument, ruins, archaeological_site; a religious one (religion tag or "temple" in the name) is temple/temple |
| `historic=memorial` | with wikidata | viewpoint/memorial |
| `natural` = waterfall, beach, cave_entrance, hot_spring; **`waterway=waterfall`** | always | waterfall/waterfall, beach/beach, mountain/cave, other/hot_spring |
| `natural=peak` | with wikidata | mountain/peak |
| `leisure=nature_reserve`, `boundary` = national_park, protected_area | always (not protect_class 11–19: water/soil protection zones) | park / national_park, wildlife_sanctuary ("sanctuary"/"WLS" in the name), nature_reserve, protected_area |
| `leisure` = park, garden | with wikidata | park/park, park/garden |
| `amenity=place_of_worship` | with wikidata, or a tourism/historic/heritage tag | temple / temple, church, mosque, gurudwara, synagogue, monastery, shrine, dargah, place_of_worship |
| `natural=water` + `water` = lake, reservoir | with wikidata | viewpoint/lake, viewpoint/reservoir |
| `man_made=lighthouse`; `man_made=tower` + `tower:type=observation` | always | viewpoint/lighthouse, viewpoint/observation_tower |

`category` is always one of the stop categories (`AppConstants.categories`);
`kind` is the finer label the app shows. When a feature matches several
rows, the more specific kind wins (waterfall > beach > … > place of worship >
heritage > museum > protected area > lake > park > viewpoint > attraction).
Ways and relations use Overpass's `center`.

Duplicates are merged: features sharing a Wikidata item within 10 km (50 km
for parks and lakes), or with the same name (Unicode-normalised) within
150 m. The merged place keeps the best-located member (a Wikidata-tagged or
tourism-tagged node first) and the most specific kind; for example
Ranganathittu's visitor node and its protected-area relation become one
`park / wildlife_sanctuary` at the node.

### Enrichment and importance

- **Wikidata** (`wbgetentities`, 50 ids per call): sitelink count, English
  label, English description, image (P18). An item is used only if its
  coordinate (P625) is within 25 km of the place (100 km for big areas).
  OSM sometimes links a statue to the deity or a temple to its saint; those
  items' fame and photos are not the place's (in Mysuru the Mahishasura statue
  links to the mythological figure, with 34 sitelinks).
- **name_en**: OSM `name:en`, else the Wikidata English label; NULL when
  unknown or equal to `name`. `name` stays the local OSM name.
- **wikipedia**: the English article (from Wikidata) as an https URL, else
  the article named by the OSM `wikipedia` tag (any language).
- **Photo** (Commons `imageinfo`, 50 titles per call): the first acceptable
  file among the item's P18 images (preferred rank first), then the OSM
  `wikimedia_commons=File:` / `image=` tag. Kept only for **CC0, public
  domain, CC BY x.x, CC BY-SA x.x** (GFDL-only and anything else is dropped).
  Stored: 800 px thumbnail URL, file page URL, author (plain text, at most
  120 characters), licence short name and URL. CC BY/BY-SA photos without an
  author are dropped (they can't be credited).
- **importance** (0–1) = kind base (0.06–0.20; waterfalls, palaces and
  national parks highest) + 0.60 × log-scaled sitelinks (saturating at 80; the
  dominant term) + 0.12 with a photo + 0.08 with a Wikipedia article. A place
  Wikidata doesn't know stays at or below 0.40; Mysore Palace (29 sitelinks)
  is 0.86, a small unlisted temple 0.10. The app treats sitelinks ≥ 10 or
  importance ≥ 0.6 as must-visit and sitelinks ≤ 2 as local.

Politeness: one request at a time; at least 2 s between Overpass queries
and 0.5 s between Wikidata/Commons calls; `maxlag=5` (Wikidata often reports
a higher lag, which mostly reflects its query-service backlog, a signal meant
for editing bots. These calls only read, so after every 3 refusals the
tool waits `Retry-After` and asks for 5 s more, up to 30). Busy Overpass
servers (429/502/503/504, "server too busy") are retried with exponential
backoff on the next endpoint (overpass-api.de, overpass.private.coffee,
overpass.kumi.systems), up to 12 times (about 75 minutes) before the command
stops (run it again to resume); an endpoint that doesn't answer in time is
skipped for 15 minutes. A tile that Overpass itself reports as too heavy (timeout,
out of memory) is split into four, down to 1/16°.

### Tiles and density

A country is harvested in tiles with the Overpass area filter
`area["ISO3166-1"="<CC>"][admin_level=2]`, so neighbours never leak in.
Starting tile size depends on how dense OSM data is: 0.5° for dense
countries (most of western/central Europe, Japan, Korea, Taiwan, Singapore),
1° for the rest of Europe, the US and dense parts of Asia, 2° elsewhere
(India: the spec's 2° grid over 6.5,68.0,37.2,97.5 = 240 tiles). Tiles
then split on their own where Overpass times out. A country whose bounding
box sprawls (France with its overseas regions, the US and Russia across the
antimeridian) starts with ≤ 100 coarse tiles that are probed for any place
of that country and refined only where it has land. `--tile-deg` overrides.

### The database

`public.osm_places` (one row per place, lean: no tag dumps): `id`
(`osm:n123` / `osm:w456` / `osm:r789`), `name`, `name_en`, `lat`, `lng`,
`cell` (0.1° grid cell, kept by the database), `category`, `kind`,
`wikidata`, `wikipedia`, `sitelinks`, `importance`, `description`,
`image_url`, `image_page_url`, `image_author`, `image_license`,
`image_license_url`, `country_code`, `osm_version` (NULL: `out center tags`
carries no version), `imported_at`, `import_run`.

RLS is on. Signed-in users can read (SELECT + the two read RPCs), anon gets
nothing, and clients can't write. No PostGIS: candidate cells come from the
search circle, then an exact haversine filter.

| RPC | who | what |
|---|---|---|
| `osm_places_nearby(p_lat, p_lng, p_radius_m, p_categories text[] = NULL, p_limit = 60)` | authenticated | places within the radius (≤ 50 km), importance desc then distance; limit ≤ 200 |
| `osm_places_along_route(p_points jsonb, p_buffer_m, p_categories = NULL, p_limit = 150)` | authenticated | places within the buffer (≤ 30 km) of `[[lat,lng],…]` (≤ 300 points used; more are thinned evenly), each once with `distance_m` and `route_index` (0-based nearest point); limit ≤ 500 |
| `osm_places_upsert(p_rows jsonb, p_run text) → int` | service_role | up to 1000 rows per call by id; invalid rows skipped; returns rows written |
| `osm_places_finish_run(p_run, p_country_code, p_min_lat…p_max_lng = NULL) → int` | service_role | deletes that country's rows the run didn't write (optionally only inside a bbox); returns rows deleted |

Both read RPCs return `id, name, name_en, lat, lng, category, kind,
sitelinks, importance, description, image_url, image_page_url, image_author,
image_license, image_license_url, wikipedia, distance_m` (+ `route_index`).
`p_categories` matches `category` or `kind` (`{'temple'}`, `{'fort','palace'}`).

Speed (Postgres 14 test harness): `nearby` 50 km in 2–40 ms. `along_route`,
300 points with a 30 km buffer: ~75 ms at India-like density (60k places),
~0.5 s in a worst case of Luxembourg-like density along the whole 1,500 km
route (300k places). Supabase cuts signed-in queries off at 8 s.

`osm_places_finish_run` only ever touches rows of the given country, so
neighbours whose bounding boxes overlap (France/Switzerland, India/Nepal)
keep theirs. It refuses, deleting nothing, when the run wrote no row of
that country (a typo in the run id would otherwise wipe it), or when rows of
that country were written after the run (finishing an old run would delete
the newer import).

## Licences and attribution: what we must do

**OpenStreetMap: ODbL 1.0.** The table is a *Derivative Database* of OSM,
and what the app shows from it is a *Produced Work*.
- Show **"© OpenStreetMap contributors"**, linking to
  <https://www.openstreetmap.org/copyright>, wherever OSM places appear:
  under every list, sheet or map overlay that contains them
  (`OsmAttribution` widget). Keep it legible; don't hide it in a menu.
- Mention OpenStreetMap (ODbL) in the app's licences/about screen and the
  store listing's data credits.
- Share-alike: because we publicly use a Derivative Database, we must be
  able to offer it, or **the method that produces it**, under ODbL to anyone
  who asks. Our method is `tool/osm_import.py` plus this document: keep both
  in the repo, versioned with the data. Don't mix Google Places content (or
  any other non-ODbL data) into `osm_places`; Google's terms forbid storing it
  anyway.

**Wikidata: CC0.** No attribution required (crediting is still welcome).

**Wikimedia Commons photos: per-file licence** (CC0, public domain, CC BY,
CC BY-SA only).
- Wherever a photo is shown large enough to read text, show
  **"Photo: <author>, <licence> · Wikimedia Commons"**, linking to the file
  page (`image_page_url`). Where it's too small (thumbnails in a list), show
  the credit in the detail view the thumbnail opens.
- Don't crop away or alter the image in a way that misrepresents it; scaling
  is fine. CC BY-SA's share-alike applies only to edited versions of the
  photo, not to the app.
- Photos load straight from Wikimedia's servers (`upload.wikimedia.org` /
  `thumb.wikimedia.org`) through `CachedNetworkImage`: no key and no cost.
  Don't hammer them: the app's image cache keeps each one.

**Google** results keep their own attribution rules; nothing Google returns
is stored in `osm_places`.

## Running the import (India first)

Prerequisites: Python 3.9+; for upload, the repo's `.env` with
`SUPABASE_URL`, and either `SUPABASE_SERVICE_ROLE_KEY` in the environment or
a logged-in Supabase CLI (`supabase login`; the tool then runs
`supabase projects api-keys` itself). The key stays in memory and is never
printed; the tool prints counts only. Apply migration 035 first
(`supabase db push`).

Add your own contact to the User-Agent: Wikimedia asks bulk clients for one.
Never put the app's name in it; the tool's default (`osm-poi-import/1.0`)
is generic.

```sh
# 1. Harvest India from Overpass  ->  tool/.osm_work/data/IN.harvest.osm.jsonl
python3 tool/osm_import.py harvest --country IN --contact you@example.org

# 2. Wikidata + Commons           ->  tool/.osm_work/data/IN.enriched.osm.jsonl
python3 tool/osm_import.py enrich --country IN --contact you@example.org

# 3. Upload to Supabase (writes the live table)
python3 tool/osm_import.py upload --country IN --run 2026-11
```

The spec's single-file form works too:
`harvest --region india --out india.osm.jsonl`,
`enrich --in india.osm.jsonl --out india.enriched.osm.jsonl`,
`upload --in india.enriched.osm.jsonl --run 2026-11`.

The upload prints e.g. `IN: 31250 rows sent, 31250 written, 0 rejected, 0 old
rows removed`. "rejected" rows failed the RPC's validation (e.g. a bad
category) and are worth a look. Batches are recorded under
`tool/.osm_work/upload_state/`, so a failed upload continues where it
stopped. A harvest limited with `--bbox` is uploaded with the same bbox, so
its clean-up only removes stale rows inside that box.

Check the result in the SQL editor:

```sql
SELECT country_code, import_run, count(*), count(image_url) AS with_photo,
       pg_size_pretty(pg_total_relation_size('public.osm_places')) AS table_size
  FROM public.osm_places GROUP BY 1, 2 ORDER BY 1, 2;
SELECT name, name_en, kind, importance, sitelinks
  FROM public.osm_places_nearby(12.3052, 76.6552, 20000) LIMIT 10;   -- as a signed-in user
```

### How long it takes

Measured on the public servers (November 2026):

| step | Mysuru test box (0.7° × 0.7°) | Luxembourg (whole country) | India (estimate) |
|---|---|---|---|
| harvest | 1 query: 48 s, or 113 s with one "at capacity" retry → 65 features → 61 places | 4 tiles of 0.5°, 41–50 s each when the server was free; one tile took 20 min of retries → 1,125 features → 1,102 places | 240 tiles of 2° at ~45–120 s: **3–4 h** when the servers are free, **5–8 h** on a busy day |
| enrich | 19 s (1 Wikidata + 1 Commons call, with maxlag waits) | 159 s (13 Wikidata + 14 Commons calls, incl. one 429 each) | ~6,000 Wikidata items, ~4,000 files: **10–20 min** |
| upload | 1 call | 3 calls | 30–50 calls of 500 rows: **1–3 min** |

The public Overpass servers are often at capacity (we saw HTTP 502 "at
capacity" and endpoints that didn't answer). The tool just waits and
retries, so a run can take longer; leave it running, or stop it and run the
same command later. Off-peak hours (night in Europe) are faster.

**Overpass fair use:** one query at a time (the tool never runs two), under
10,000 queries and 1 GB a day per user. India is ~250–400 queries. A
worldwide import is roughly 5,000–10,000 queries (dense Europe needs the
most), which is days of continuous running on the public servers. Spread it
over a few weeks, country by country in the order below, or point
`--overpass-url` at a private Overpass instance.

## Monthly refresh

OSM changes daily; refresh monthly with a new run id:

```sh
python3 tool/osm_import.py harvest --countries @tool/countries.txt --contact you@example.org
python3 tool/osm_import.py enrich  --countries @tool/countries.txt --contact you@example.org
python3 tool/osm_import.py upload  --countries @tool/countries.txt --run 2026-12
```

(`tool/countries.txt` is your list, one code per line, `#` comments allowed;
create it locally.) Cached answers older than 20 days are refetched, so
there's nothing to clean first. Each country's upload ends with
`osm_places_finish_run`, which removes that country's places that are no
longer in OSM (or no longer pass the filter). A country you don't re-import
keeps its old rows.

Each refresh rewrites every row (new `import_run`), and autovacuum then
reuses the old versions' space. The table settles at about twice its fresh
size (see below). To shrink it back after a refresh, run
`VACUUM FULL public.osm_places;` in the SQL editor. That takes seconds for
India but locks the table while it runs; on a big worldwide table, use
`pg_repack` instead.

## Worldwide

`python3 tool/osm_import.py countries` lists the ISO codes OSM has country
borders for. `--countries all` harvests every one of them (alphabetically,
resumable across countries); enrich/upload with `all` take every
country file in the data dir. Output is one file per country
(`<CC>.harvest.osm.jsonl`, `<CC>.enriched.osm.jsonl`), and the clean-up is
per country.

**Recommended import order: where the users are first.** Discovery falls
back to Google wherever a country is missing, so start with the countries
users actually plan trips in, and check the order again each month:

1. **IN**, the app's home market.
2. Short-haul trips from India: NP, LK, BT, MV, AE, TH, SG, MY, ID, VN.
3. The rest by demand. Rank countries by where trips and stops are, e.g.
   `SELECT round(lat::numeric) AS lat, round(lng::numeric) AS lng, count(*)
   FROM stops GROUP BY 1, 2 ORDER BY 3 DESC LIMIT 50;` (or the analytics
   events of discovery runs), then map the top cells to countries. Typical
   next: GB, FR, IT, CH, ES, DE, US, JP, AU.

### Storage

Measured by loading real enriched rows into Postgres (heap + TOAST + all
five indexes):

| per row | Mysuru rows (21 % with a photo) | Luxembourg rows (52 % with a photo) |
|---|---|---|
| freshly loaded | **353 B** | **419 B** |
| steady state with monthly refreshes (autovacuum, no VACUUM FULL) | ~675 B | ~815 B |
| after `VACUUM FULL` | 323 B | 397 B |

Indexes are ~85 B of that; a row without a photo is ~150 B of data, one
with a photo 0.5–0.65 KB (the URLs are most of it).

| scope | places | fresh | steady state |
|---|---|---|---|
| Mysuru test box | 61 (measured) | 22 KB | 41 KB |
| Luxembourg | 1,102 (measured; one of the densest-mapped countries: 0.43 places/km², ~5× Europe's average) | 0.46 MB | 0.9 MB |
| India | 15,000–25,000 (Geofabrik taginfo counts for India; Mysuru is a tourist hub at ~2.4× India's density) | 5–9 MB | 10–17 MB |
| Europe (Geofabrik extract) | 0.75–0.85 M (taginfo: 1.07 M rule matches, minus overlaps and duplicates; churches with a Wikidata item alone are ~200 k) | 310–360 MB | 0.6–0.7 GB |
| world | **1.25–1.4 M** (taginfo: 1.77 M rule matches; Europe is 60 % of them) | **0.45–0.6 GB** | **0.9–1.15 GB** |

**Supabase plans:** the Free plan's database is limited to **500 MB** (above
it the project goes read-only), and the app's other tables share it. India
and its neighbours are a few tens of MB. Everything outside Europe together
is ~0.5 M places (~0.2 GB fresh, ~0.4 GB steady): already tight. Europe
alone outgrows Free once refreshes double it, and the world doesn't fit even
fresh. On Free, add countries by demand (largest first by users, not by
size), keep ~100 MB headroom, and run `VACUUM FULL public.osm_places;`
after refreshes. Pro includes **8 GB** of disk per project
(then about $0.125 per GB-month; check current pricing), which holds the
world with room to spare. Before each new batch of countries, check:
`SELECT pg_size_pretty(pg_database_size(current_database()));`.

## Design note (not built): lazy tile fill

For coverage beyond the imported countries without importing the world, the
table could fill itself where users actually go:

- A `osm_tiles(tile int primary key, country text, status text, fetched_at,
  last_used_at)` table on a 1° grid. The read RPCs note `last_used_at`. When a
  search hits a tile with no row (never fetched) the client keeps using Google
  for now, and the RPC (or the client) enqueues the tile.
- A scheduled Edge Function (or a small worker with the service role) takes
  queued tiles one at a time: it runs the same Overpass query for that tile,
  then the Wikidata/Commons enrichment, upserts with `import_run = 'lazy'`, and
  marks the tile `done`. It must stay inside Overpass fair use (one query at
  a time, a daily cap, backoff) and the 150 s Edge Function wall clock: small
  tiles, and enrichment in later passes.
- The monthly refresh re-fetches only tiles used in the last 90 days.
  Tiles unused for a year are evicted, so the table tracks real demand and
  stays inside the plan's storage.
- Same licence duties (ODbL attribution and share-alike via the documented
  method; photo credits). The tool's functions (`overpass_query`, `keep`,
  `classify`, `dedupe`, `enrich_features`) are the reference to port.
- Risk: a burst of new users in a new region queues many tiles at once.
  Cap the queue per day and let Google cover the gap.

## Troubleshooting

- `overpass: … HTTP 502 / no answer in time; retry …` means busy public
  servers. Wait, or stop it and run the same command later (nothing is lost).
- `www.wikidata.org: still lagging; asking for maxlag=…`: see Politeness
  above.
- `upload … HTTP 401/403`: wrong or missing service-role key
  (`SUPABASE_SERVICE_ROLE_KEY`, or `supabase login`).
- `osm_places_finish_run: run … wrote no IN rows; nothing deleted`: wrong
  run id or country, or the upload wrote nothing.
- `… has rows imported after run …`: you're finishing an older run; finish
  the newest one.
- Tests: `python3 -m unittest tool/osm_import_test.py` (no network; fixtures
  in `tool/osm_fixtures/` are cut from real answers for the Mysuru box).
