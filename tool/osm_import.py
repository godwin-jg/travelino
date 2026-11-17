#!/usr/bin/env python3
"""Build the app's tourist-places table (public.osm_places) from OpenStreetMap.

  harvest  Overpass API -> named tourist features of one or more countries
  enrich   + Wikidata (sitelinks, English label/description, image) and
           Wikimedia Commons (photo URL, author, licence), + importance
  upload   -> Supabase RPCs osm_places_upsert / osm_places_finish_run
  countries  list the ISO 3166-1 codes OpenStreetMap has country borders for

Python 3 standard library only. Every network request is cached under the
work dir (default tool/.osm_work/, git-ignored), so an interrupted command
resumes where it stopped when it is run again. See docs/osm-places.md.

Data licences: OpenStreetMap data is ODbL 1.0 (show "© OpenStreetMap
contributors"); Wikidata is CC0; each Commons photo keeps its own licence
(only CC0, public domain, CC BY and CC BY-SA photos are kept, with credit).
"""

from __future__ import annotations

import argparse
import gzip
import hashlib
import html.parser
import http.client
import json
import math
import os
import random
import re
import socket
import subprocess
import sys
import time
import unicodedata
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

TOOL_DIR = Path(__file__).resolve().parent
REPO_DIR = TOOL_DIR.parent
DEFAULT_WORK_DIR = TOOL_DIR / ".osm_work"
DEFAULT_USER_AGENT = "osm-poi-import/1.0"

OVERPASS_ENDPOINTS = (
    "https://overpass-api.de/api/interpreter",
    "https://overpass.private.coffee/api/interpreter",
    "https://overpass.kumi.systems/api/interpreter",
)
WIKIDATA_API = "https://www.wikidata.org/w/api.php"
COMMONS_API = "https://commons.wikimedia.org/w/api.php"

OVERPASS_GAP_S = 2.0      # minimum pause between two Overpass queries
WIKI_GAP_S = 1.0          # ... between two Wikidata/Commons calls (0.5 s drew 429s)
WIKI_BATCH = 50           # ids / titles per Wikidata/Commons call
# MediaWiki maxlag: start at 5 s as Wikimedia asks of bots. Wikidata's lag
# also counts its query-service backlog (meant to slow down editing bots) and
# often sits above 5 for hours; these are read-only calls, so after every 3
# maxlag refusals in a row the tool waits Retry-After and asks for 5 s more,
# up to MAXLAG_CAP.
MAXLAG_START = 5
MAXLAG_CAP = 30
MAXLAG_WAITS = 40         # maxlag refusals tolerated for one request
UPLOAD_BATCH = 500        # rows per osm_places_upsert call (RPC accepts 1000)

# AppConstants.categories (lib/core/constants/app_constants.dart).
CATEGORIES = (
    "temple", "mountain", "beach", "waterfall", "museum", "restaurant", "cafe",
    "hotel", "petrol_station", "ev_station", "parking", "viewpoint", "park",
    "market", "other",
)

REGION_ALIASES = {"india": "IN"}
# The spec's India box (all of India's mainland and islands).
KNOWN_BBOXES = {"IN": (6.5, 68.0, 37.2, 97.5)}

# Starting tile size (degrees) by how dense OSM data is; tiles still split on
# their own when Overpass times out. --tile-deg overrides.
DENSE_COUNTRIES = set(
    "AD AT BE CH CZ DE DK FR GB HK IT JP KR LI LU MC MO MT NL PL SG SI SK SM TW VA".split())
MEDIUM_COUNTRIES = set(
    "AL BA BD BG BY CY EE ES FI GR HR HU IE IL IS JO LB LK LT LV MD ME MK MY NO NP PH PS PT RO "
    "RS SE TH TR UA US VN XK".split())
MAX_ROOT_TILES = 600      # more tiles than this: the bbox sprawls (overseas
COARSE_ROOT_TILES = 100   # land, antimeridian); start this coarse and probe
MIN_TILE_DEG = 1 / 16

# ── which features to keep (see keep()) ──────────────────────────────────
TOURISM_KEEP = {"attraction", "viewpoint", "museum", "gallery", "zoo", "aquarium", "theme_park"}
HISTORIC_KEEP = {"fort", "castle", "palace", "monument", "ruins", "archaeological_site"}
NATURAL_KEEP = {"waterfall", "beach", "cave_entrance", "hot_spring"}

# Overpass filters, one statement each; keep() applies the same rules
# exactly (the query only pre-filters on the server).
OVERPASS_FILTERS = (
    '["tourism"~"^(attraction|viewpoint|museum|gallery|zoo|aquarium|theme_park)$"]["name"]',
    '["historic"~"^(fort|castle|palace|monument|ruins|archaeological_site)$"]["name"]',
    '["historic"="memorial"]["name"]["wikidata"]',
    '["natural"~"^(waterfall|beach|cave_entrance|hot_spring)$"]["name"]',
    # OSM maps waterfalls as waterway=waterfall (~90k uses; natural=waterfall: ~30).
    '["waterway"="waterfall"]["name"]',
    '["natural"="peak"]["name"]["wikidata"]',
    '["leisure"="nature_reserve"]["name"]',
    '["leisure"~"^(park|garden)$"]["name"]["wikidata"]',
    '["boundary"~"^(national_park|protected_area)$"]["name"]',
    '["amenity"="place_of_worship"]["name"][~"^(wikidata|tourism|historic|heritage)$"~"."]',
    '["natural"="water"]["water"~"^(lake|reservoir)$"]["name"]["wikidata"]',
    '["man_made"="lighthouse"]["name"]',
    '["man_made"="tower"]["tower:type"="observation"]["name"]',
)
QUERY_VERSION = hashlib.sha1("\n".join(OVERPASS_FILTERS).encode()).hexdigest()[:10]

# Kinds from most to least specific: a feature takes the first that applies,
# and merged duplicates keep the most specific. Base importance per kind.
KIND_BASE = {
    "waterfall": 0.20, "beach": 0.18, "hot_spring": 0.14, "cave": 0.12, "peak": 0.12,
    "temple": 0.10, "church": 0.10, "mosque": 0.10, "gurudwara": 0.10, "synagogue": 0.10,
    "monastery": 0.12, "shrine": 0.10, "dargah": 0.10, "place_of_worship": 0.08,
    "palace": 0.20, "fort": 0.18, "castle": 0.18, "archaeological_site": 0.14, "ruins": 0.12,
    "monument": 0.10, "memorial": 0.06,
    "museum": 0.15, "gallery": 0.12, "aquarium": 0.14, "zoo": 0.15, "theme_park": 0.14,
    "national_park": 0.20, "wildlife_sanctuary": 0.16, "nature_reserve": 0.12,
    "protected_area": 0.08,
    "lake": 0.12, "reservoir": 0.10, "lighthouse": 0.12, "observation_tower": 0.10,
    "garden": 0.10, "park": 0.08, "viewpoint": 0.12, "attraction": 0.10,
}
KIND_ORDER = {k: i for i, k in enumerate(KIND_BASE)}
# Kinds whose OSM point can be far from the Wikidata coordinate.
AREA_KINDS = {"national_park", "wildlife_sanctuary", "nature_reserve", "protected_area",
              "lake", "reservoir", "beach"}

SITELINKS_CAP = 80        # log-scale saturates here (importance term = 1)
AUTHOR_MAX = 120
DESCRIPTION_MAX = 250

_TEMPLE_WORDS = re.compile(
    r"\b(temple|mandir|mandira|kovil|koil|devasthan\w*|devalaya\w*|gudi|stupa|pagoda)\b", re.I)
_WORSHIP_NAME_END = re.compile(
    r"\b(temple|mandir|mandira|kovil|koil|devasthanam?|church|cathedral|basilica|chapel|mosque|"
    r"masjid|dargah|gurudwara|gurdwara|synagogue|monastery|gompa|stupa|pagoda)\s*$", re.I)


class ToolError(Exception):
    """A problem the owner must fix (bad input, missing key, ...)."""


class TileTooBig(Exception):
    """Overpass timed out or ran out of memory on a tile: split it."""


class ServiceUnavailable(ToolError):
    """An API kept failing after all retries (try again later)."""


def log(msg: str) -> None:
    print(msg, file=sys.stderr, flush=True)


# ════════════════════════════════════════════════════════════════════════
# HTTP and cache
# ════════════════════════════════════════════════════════════════════════
class Http:
    """One request at a time, a minimum gap per host, gzip, a generic UA."""

    def __init__(self, user_agent: str, sleep=time.sleep, clock=time.monotonic):
        self.user_agent = user_agent
        self.sleep = sleep
        self.clock = clock
        self._last: dict[str, float] = {}

    def request(self, url: str, data: bytes | None = None, timeout: float = 60,
                min_gap: float = 0.0, headers: dict | None = None):
        """Returns (status, headers with lower-case names, body bytes).
        Network errors raise."""
        host = urllib.parse.urlsplit(url).netloc
        wait = self._last.get(host, -1e9) + min_gap - self.clock()
        if wait > 0:
            self.sleep(wait)
        h = {"User-Agent": self.user_agent, "Accept-Encoding": "gzip",
             "Accept": "application/json"}
        if data is not None:
            h["Content-Type"] = "application/x-www-form-urlencoded"
        h.update(headers or {})
        req = urllib.request.Request(url, data=data, headers=h)
        try:
            try:
                with urllib.request.urlopen(req, timeout=timeout) as resp:
                    return resp.status, _lower(resp.headers), _decode(resp)
            except urllib.error.HTTPError as e:
                return e.code, _lower(e.headers), _decode(e)
        finally:
            self._last[host] = self.clock()


def _lower(headers) -> dict:
    return {k.lower(): v for k, v in headers.items()} if headers else {}


def _decode(resp) -> bytes:
    body = resp.read()
    if (resp.headers.get("Content-Encoding") or "").lower() == "gzip":
        body = gzip.decompress(body)
    return body


def user_agent(base: str, contact: str | None) -> str:
    base = (base or DEFAULT_USER_AGENT).strip()
    return f"{base} (contact: {contact.strip()})" if contact and contact.strip() else base


class Cache:
    """gzip JSON per request under work_dir/cache/<namespace>/; entries older
    than max_age_days are ignored (so a monthly refresh fetches fresh data)."""

    def __init__(self, root: Path, max_age_days: float | None = 20):
        self.root = Path(root)
        self.max_age_s = None if max_age_days is None else max_age_days * 86400

    def _path(self, ns: str, key: str) -> Path:
        safe = re.sub(r"[^A-Za-z0-9_.=-]", "_", key)
        if len(safe) > 120:
            safe = safe[:60] + "_" + hashlib.sha1(key.encode()).hexdigest()
        return self.root / ns / f"{safe}.json.gz"

    def get(self, ns: str, key: str):
        p = self._path(ns, key)
        try:
            if self.max_age_s is not None and time.time() - p.stat().st_mtime > self.max_age_s:
                return None
            with gzip.open(p, "rt", encoding="utf-8") as f:
                return json.load(f)
        except (OSError, ValueError, EOFError):
            return None

    def put(self, ns: str, key: str, value) -> None:
        p = self._path(ns, key)
        p.parent.mkdir(parents=True, exist_ok=True)
        tmp = p.with_name(p.name + f".tmp{os.getpid()}")
        with gzip.open(tmp, "wt", encoding="utf-8") as f:
            json.dump(value, f, ensure_ascii=False, separators=(",", ":"))
        os.replace(tmp, p)


class Ctx:
    """What a command needs: HTTP, cache, timing. Tests pass fakes."""

    def __init__(self, http: Http, cache: Cache, sleep=time.sleep,
                 endpoints=OVERPASS_ENDPOINTS, max_retries: int = 12):
        self.http = http
        self.cache = cache
        self.sleep = sleep
        self.endpoints = list(endpoints)
        self.endpoint_i = 0
        self.max_retries = max_retries
        self.maxlag = MAXLAG_START
        self.clock = time.monotonic
        self.cooldown: dict[str, float] = {}  # endpoint -> skip until (clock)

    def endpoint(self) -> str:
        """The current Overpass endpoint, skipping ones that recently hung
        (unless all did)."""
        n = len(self.endpoints)
        for k in range(n):
            e = self.endpoints[(self.endpoint_i + k) % n]
            if self.cooldown.get(e, 0) <= self.clock():
                self.endpoint_i = (self.endpoint_i + k) % n
                return e
        return self.endpoints[self.endpoint_i % n]


def _backoff(attempt: int) -> float:
    return min(600.0, 20.0 * 2 ** (attempt - 1)) * random.uniform(0.75, 1.25)


# ════════════════════════════════════════════════════════════════════════
# Tiles
# ════════════════════════════════════════════════════════════════════════
def parse_bbox(text: str):
    try:
        s, w, n, e = (float(x) for x in text.split(","))
    except ValueError:
        raise ToolError(f"bbox must be south,west,north,east: {text!r}")
    if not (-90 <= s < n <= 90 and -180 <= w < e <= 180):
        raise ToolError(f"bbox out of range or empty: {text!r}")
    return (s, w, n, e)


def _r(x: float) -> float:
    return round(x, 6)


def grid(bbox, size: float):
    """Tiles of `size` degrees from the bbox's south-west corner (the last
    row/column is cut at the bbox edge)."""
    s, w, n, e = bbox
    rows = max(1, math.ceil((n - s) / size - 1e-9))
    cols = max(1, math.ceil((e - w) / size - 1e-9))
    return [(_r(s + i * size), _r(w + j * size), _r(min(s + (i + 1) * size, n)),
             _r(min(w + (j + 1) * size, e)))
            for i in range(rows) for j in range(cols)]


def split4(tile):
    s, w, n, e = tile
    ms, mw = _r((s + n) / 2), _r((w + e) / 2)
    return [(s, w, ms, mw), (s, mw, ms, e), (ms, w, n, mw), (ms, mw, n, e)]


def tile_size(tile) -> float:
    s, w, n, e = tile
    return max(n - s, e - w)


def tile_key(tile) -> str:
    return "_".join(f"{v:.6f}" for v in tile)


def initial_tile_deg(cc: str) -> float:
    if cc in DENSE_COUNTRIES:
        return 0.5
    if cc in MEDIUM_COUNTRIES:
        return 1.0
    return 2.0


def plan_roots(bbox, tile_deg: float):
    """Root tiles: the bbox in `tile_deg` tiles when that is at most
    MAX_ROOT_TILES. A bigger bbox belongs to a country with far-away land
    (overseas regions, the antimeridian): it starts with tiles doubled until
    there are at most COARSE_ROOT_TILES, which are probed (does the country
    have any place there?) and only the non-empty ones refined to tile_deg."""
    tiles = grid(bbox, tile_deg)
    if len(tiles) <= MAX_ROOT_TILES:
        return tiles, tile_deg
    size = tile_deg
    while len(grid(bbox, size)) > COARSE_ROOT_TILES:
        size *= 2
    return grid(bbox, size), size


# ════════════════════════════════════════════════════════════════════════
# Overpass
# ════════════════════════════════════════════════════════════════════════
def _fmt(x: float) -> str:
    return f"{x:.6f}".rstrip("0").rstrip(".")


def overpass_query(cc: str, tile, timeout: int = 180) -> str:
    s, w, n, e = tile
    box = f"({_fmt(s)},{_fmt(w)},{_fmt(n)},{_fmt(e)})"
    body = "".join(f"  nwr{flt}(area.c){box};\n" for flt in OVERPASS_FILTERS)
    return (f"[out:json][timeout:{timeout}];\n"
            f'area["ISO3166-1"="{cc}"][admin_level=2]->.c;\n'
            f"(\n{body});\nout center tags;\n")


def probe_query(cc: str, tile) -> str:
    s, w, n, e = tile
    return (f"[out:json][timeout:60];\n"
            f'area["ISO3166-1"="{cc}"][admin_level=2]->.c;\n'
            f'node["place"](area.c)({_fmt(s)},{_fmt(w)},{_fmt(n)},{_fmt(e)});\nout ids 1;\n')


def overpass_call(ctx: Ctx, query: str, timeout_s: int):
    """Runs a query; retries busy servers on the next endpoint with backoff.
    Raises TileTooBig when Overpass itself reports the query as too heavy
    (timeout/out-of-memory remark). No answer within the query's own time
    limit + 60 s means a queueing or unreachable server: retried elsewhere."""
    attempt = 0
    while True:
        endpoint = ctx.endpoint()
        why = None
        try:
            status, headers, body = ctx.http.request(
                endpoint, data=urllib.parse.urlencode({"data": query}).encode(),
                timeout=timeout_s + 60, min_gap=OVERPASS_GAP_S)
        except (socket.timeout, TimeoutError):
            why = "no answer in time"
            ctx.cooldown[endpoint] = ctx.clock() + 900
        except (urllib.error.URLError, ConnectionError, http.client.HTTPException, OSError) as e:
            why = f"network error ({type(e).__name__})"
        else:
            if status == 200:
                try:
                    doc = json.loads(body)
                except ValueError:
                    doc = None
                    why = "unreadable answer"
                if doc is not None:
                    remark = str(doc.get("remark") or "")
                    if "runtime error" not in remark:
                        return doc
                    if re.search(r"request_read_and_idx|too busy", remark):
                        why = "server busy"
                    elif re.search(r"timed out|out of memory", remark):
                        raise TileTooBig(remark[:160])
                    else:
                        why = f"runtime error: {remark[:120]}"
            elif status == 400:
                raise ToolError("Overpass rejected the query (HTTP 400): "
                                + body[:300].decode("utf-8", "replace"))
            else:
                why = f"HTTP {status}"
        attempt += 1
        if attempt > ctx.max_retries:
            raise ServiceUnavailable(f"Overpass unavailable ({why}); run the same command later to resume")
        ctx.endpoint_i += 1
        wait = _backoff(attempt)
        log(f"    overpass: {urllib.parse.urlsplit(endpoint).netloc}: {why}; retry {attempt}/"
            f"{ctx.max_retries} in {wait:.0f} s")
        ctx.sleep(wait)


def country_bbox(ctx: Ctx, cc: str):
    if cc in KNOWN_BBOXES:
        return KNOWN_BBOXES[cc]
    key = f"bbox_{cc}"
    doc = ctx.cache.get("overpass_meta", key)
    if doc is None:
        q = f'[out:json][timeout:180];\nrel["ISO3166-1"="{cc}"][admin_level=2];\nout ids bb;\n'
        doc = overpass_call(ctx, q, 180)
        ctx.cache.put("overpass_meta", key, doc)
    boxes = [el["bounds"] for el in doc.get("elements", []) if el.get("bounds")]
    if not boxes:
        raise ToolError(f"{cc}: OpenStreetMap has no country border (admin_level=2) with ISO3166-1={cc}")
    return (max(-90.0, min(b["minlat"] for b in boxes)), max(-180.0, min(b["minlon"] for b in boxes)),
            min(90.0, max(b["maxlat"] for b in boxes)), min(180.0, max(b["maxlon"] for b in boxes)))


def all_countries(ctx: Ctx):
    doc = ctx.cache.get("overpass_meta", "countries")
    if doc is None:
        q = '[out:json][timeout:180];\nrel["ISO3166-1"~"^[A-Z]{2}$"][admin_level=2];\nout tags;\n'
        doc = overpass_call(ctx, q, 180)
        ctx.cache.put("overpass_meta", "countries", doc)
    out = {}
    for el in doc.get("elements", []):
        tags = el.get("tags") or {}
        cc = tags.get("ISO3166-1", "")
        if re.fullmatch(r"[A-Z]{2}", cc):
            out.setdefault(cc, tags.get("name:en") or tags.get("name") or cc)
    return dict(sorted(out.items()))


def harvest_elements(ctx: Ctx, cc: str, bbox, tile_deg: float):
    """All Overpass elements for the country inside bbox, by (type, id)."""
    roots, root_size = plan_roots(bbox, tile_deg)
    log(f"{cc}: bbox {','.join(_fmt(v) for v in bbox)}: {len(roots)} tiles of {_fmt(root_size)}°"
        + (" (probed, refined to {}°)".format(_fmt(tile_deg)) if root_size > tile_deg else ""))
    elements: dict = {}
    stack = list(reversed(roots))
    done = 0
    while stack:
        tile = stack.pop()
        key = f"{cc}_{QUERY_VERSION}_{tile_key(tile)}"
        if tile_size(tile) > tile_deg * 1.0001:
            hit = ctx.cache.get("probe", key)
            if hit is None:
                try:
                    doc = overpass_call(ctx, probe_query(cc, tile), 60)
                    hit = {"nonempty": bool(doc.get("elements"))}
                except TileTooBig:
                    hit = {"nonempty": True}
                ctx.cache.put("probe", key, hit)
            if hit["nonempty"]:
                stack.extend(reversed(split4(tile)))
            continue
        if ctx.cache.get("split", key):
            stack.extend(reversed(split4(tile)))
            continue
        doc = ctx.cache.get("overpass", key)
        if doc is None:
            t0 = time.monotonic()
            try:
                doc = overpass_call(ctx, overpass_query(cc, tile), 180)
            except TileTooBig as e:
                if tile_size(tile) / 2 < MIN_TILE_DEG:
                    raise ServiceUnavailable(f"{cc}: tile {tile_key(tile)} too heavy even at the "
                                             f"smallest size ({e}); try again later")
                log(f"  {cc} {tile_key(tile)}: too heavy ({e}); splitting")
                ctx.cache.put("split", key, {"why": str(e)[:200]})
                stack.extend(reversed(split4(tile)))
                continue
            doc = {"elements": doc.get("elements", []),
                   "osm_base": (doc.get("osm3s") or {}).get("timestamp_osm_base")}
            ctx.cache.put("overpass", key, doc)
            log(f"  {cc} tile {done + 1} ({len(stack)} queued) {tile_key(tile)}: "
                f"{len(doc['elements'])} features, {time.monotonic() - t0:.0f} s")
        done += 1
        for el in doc.get("elements", []):
            if el.get("type") in ("node", "way", "relation") and "id" in el:
                elements[(el["type"], el["id"])] = el
    return elements


# ════════════════════════════════════════════════════════════════════════
# Features: keep, classify, dedupe
# ════════════════════════════════════════════════════════════════════════
def _present(v) -> bool:
    return v is not None and str(v).strip() != "" and str(v).strip().lower() != "no"


def parse_qid(v):
    for part in str(v or "").split(";"):
        part = part.strip().upper()
        if re.fullmatch(r"Q[1-9][0-9]{0,11}", part):
            return part
    return None


def clean_text(v, limit: int = 200):
    if not isinstance(v, str):
        return None
    t = re.sub(r"[\s\x00-\x1f\x7f]+", " ", unicodedata.normalize("NFC", v)).strip()
    if len(t) > limit:
        t = t[:limit - 1].rstrip() + "…"
    return t or None


def _resource_protection(tags) -> bool:
    """protect_class 11-19: drinking water, soil, ... zones (not places to visit)."""
    m = re.fullmatch(r"\s*(\d+)\s*", str(tags.get("protect_class") or ""))
    return bool(m) and 11 <= int(m.group(1)) <= 19


def keep(tags) -> bool:
    if not clean_text(tags.get("name")):
        return False
    has_wd = parse_qid(tags.get("wikidata")) is not None
    t = tags.get
    if t("tourism") in TOURISM_KEEP or t("historic") in HISTORIC_KEEP:
        return True
    if t("historic") == "memorial" and has_wd:
        return True
    if t("natural") in NATURAL_KEEP or t("waterway") == "waterfall" or (t("natural") == "peak" and has_wd):
        return True
    if t("leisure") == "nature_reserve":
        return True
    if t("leisure") in ("park", "garden") and has_wd:
        return True
    if t("boundary") in ("national_park", "protected_area") and not _resource_protection(tags):
        return True
    if t("amenity") == "place_of_worship" and (
            has_wd or _present(t("tourism")) or _present(t("historic")) or _present(t("heritage"))):
        return True
    if t("natural") == "water" and t("water") in ("lake", "reservoir") and has_wd:
        return True
    if t("man_made") == "lighthouse":
        return True
    if t("man_made") == "tower" and t("tower:type") == "observation":
        return True
    return False


def worship_kind(tags, name: str) -> str:
    religion = (tags.get("religion") or "").lower()
    low = name.lower()
    if re.search(r"\b(dargah|darga|mazar|maqbara)\b", low):
        return "dargah"
    if religion == "christian" or re.search(r"\b(church|cathedral|basilica|chapel)\b", low):
        return "church"
    if religion == "muslim" or re.search(r"\b(mosque|masjid|jama?[ -]?masjid)\b", low):
        return "mosque"
    if religion == "sikh" or re.search(r"\b(gurudwara|gurdwara)\b", low):
        return "gurudwara"
    if religion == "jewish":
        return "synagogue"
    if religion == "shinto":
        return "shrine"
    if religion == "buddhist" and (tags.get("building") == "monastery"
                                   or re.search(r"\b(monastery|gompa|gonpa)\b", low)):
        return "monastery"
    if religion or _TEMPLE_WORDS.search(low):
        return "temple"
    return "place_of_worship"


def _religious(tags, name: str) -> bool:
    rel = (tags.get("religion") or "").lower()
    return (rel not in ("", "none", "no")) or bool(_TEMPLE_WORDS.search(name)) or bool(
        re.search(r"\b(church|cathedral|basilica|mosque|masjid|gurudwara|gurdwara)\b", name, re.I))


def classify(tags, name: str):
    """(category, kind): category is one of CATEGORIES, kind a finer label."""
    t = tags.get
    natural, historic, tourism = t("natural"), t("historic"), t("tourism")
    leisure, boundary, man_made = t("leisure"), t("boundary"), t("man_made")
    if natural == "waterfall" or t("waterway") == "waterfall":
        return "waterfall", "waterfall"
    if natural == "beach":
        return "beach", "beach"
    if natural == "hot_spring":
        return "other", "hot_spring"
    if natural == "cave_entrance":
        return "mountain", "cave"
    if natural == "peak":
        return "mountain", "peak"
    if t("amenity") == "place_of_worship":
        return "temple", worship_kind(tags, name)
    if historic in HISTORIC_KEEP or historic == "memorial":
        if historic in ("archaeological_site", "ruins", "monument") and _religious(tags, name):
            return "temple", worship_kind(tags, name)
        if historic == "castle":
            ct = (t("castle_type") or "").lower()
            if ct in ("palace", "stately", "manor", "palace;fortress"):
                return "viewpoint", "palace"
            if ct in ("fortress", "defensive", "citadel", "kremlin", "castrum"):
                return "viewpoint", "fort"
            return "viewpoint", "castle"
        return "viewpoint", historic
    if tourism == "museum":
        return "museum", "museum"
    if tourism == "gallery":
        return "museum", "gallery"
    if tourism == "aquarium":
        return "museum", "aquarium"
    if tourism == "zoo":
        return "park", "zoo"
    if tourism == "theme_park":
        return "other", "theme_park"
    if boundary == "national_park" or (boundary == "protected_area" and
                                       str(t("protect_class") or "").strip() == "2"):
        return "park", "national_park"
    if leisure == "nature_reserve" or boundary == "protected_area":
        if re.search(r"\b(sanctuary|wls)\b", name, re.I):
            return "park", "wildlife_sanctuary"
        return "park", "nature_reserve" if leisure == "nature_reserve" else "protected_area"
    if natural == "water" and t("water") in ("lake", "reservoir"):
        return "viewpoint", t("water")
    if man_made == "lighthouse":
        return "viewpoint", "lighthouse"
    if man_made == "tower" and t("tower:type") == "observation":
        return "viewpoint", "observation_tower"
    if leisure == "garden":
        return "park", "garden"
    if leisure == "park":
        return "park", "park"
    if tourism == "viewpoint":
        return "viewpoint", "viewpoint"
    # A bare "attraction" that is a place of worship by its religion tag or
    # by how its name ends ("Chennakesava Temple", not "Temple Bar").
    rel = (t("religion") or "").lower()
    if (rel and rel not in ("none", "no")) or _WORSHIP_NAME_END.search(name):
        return "temple", worship_kind(tags, name)
    return "viewpoint", "attraction"


_WIKI_LANG = re.compile(r"[a-z]{2,12}(-[a-z0-9]{2,12})*")


def wikipedia_url(lang: str, title: str):
    lang = (lang or "").strip().lower()
    title = (title or "").strip()
    if not _WIKI_LANG.fullmatch(lang) or not title or len(title) > 250:
        return None
    path = urllib.parse.quote(title.replace(" ", "_"), safe="()_,'!*:@$;~-.")
    return f"https://{lang}.wikipedia.org/wiki/{path}"


def wikipedia_from_tag(v):
    """OSM wikipedia=<lang>:<title> -> article URL (None if malformed)."""
    m = re.fullmatch(r"\s*([A-Za-z-]{2,20}):(.+)", str(v or ""))
    return wikipedia_url(m.group(1), m.group(2)) if m else None


def commons_file_from_tags(tags):
    """A Commons file named by wikimedia_commons=File:... or image=<Commons URL/File:...>."""
    for v in (tags.get("wikimedia_commons"), tags.get("image")):
        v = (v or "").strip()
        m = (re.fullmatch(r"(?i)(?:file|image):(.+)", v)
             or re.fullmatch(r"(?i)https?://commons\.(?:m\.)?wikimedia\.org/wiki/(?:file|image):([^?#]+)", v)
             or re.fullmatch(r"(?i)https?://upload\.wikimedia\.org/wikipedia/commons/(?:thumb/)?"
                             r"[0-9a-f]/[0-9a-f]{2}/([^/?#]+).*", v))
        if m:
            name = urllib.parse.unquote(m.group(1)).replace("_", " ").strip()
            if name and re.search(r"\.(jpe?g|png|webp|tiff?|gif)$", name, re.I):
                return name
    return None


def element_to_feature(el, cc: str):
    tags = el.get("tags") or {}
    if not keep(tags):
        return None
    name = clean_text(tags.get("name"))
    if el.get("type") == "node":
        lat, lng = el.get("lat"), el.get("lon")
    else:
        c = el.get("center") or {}
        lat, lng = c.get("lat"), c.get("lon")
    if not isinstance(lat, (int, float)) or not isinstance(lng, (int, float)) \
            or not (-90 <= lat <= 90 and -180 <= lng <= 180):
        return None
    category, kind = classify(tags, name)
    f = {"id": f"osm:{el['type'][0]}{el['id']}", "name": name,
         "lat": round(float(lat), 7), "lng": round(float(lng), 7),
         "category": category, "kind": kind, "country_code": cc}
    name_en = clean_text(tags.get("name:en"))
    if name_en and name_en != name:
        f["name_en"] = name_en
    qid = parse_qid(tags.get("wikidata"))
    if qid:
        f["wikidata"] = qid
    wp = wikipedia_from_tag(tags.get("wikipedia"))
    if wp:
        f["wikipedia"] = wp
    cf = commons_file_from_tags(tags)
    if cf:
        f["commons_file"] = cf
    if isinstance(el.get("version"), int):
        f["osm_version"] = el["version"]
    f["_poi"] = _present(tags.get("tourism"))
    return f


def haversine_m(lat1, lng1, lat2, lng2) -> float:
    p1, p2 = math.radians(lat1), math.radians(lat2)
    a = (math.sin((p2 - p1) / 2) ** 2
         + math.cos(p1) * math.cos(p2) * math.sin(math.radians(lng2 - lng1) / 2) ** 2)
    return 2 * 6371000.0 * math.asin(min(1.0, math.sqrt(a)))


def norm_name(name: str) -> str:
    s = unicodedata.normalize("NFKC", name).casefold()
    s = "".join(ch if ch.isalnum() else " " for ch in s)
    return " ".join(s.split())


def _location_rank(f):
    t = {"n": 0, "w": 1, "r": 2}[f["id"][4]]
    return (0 if f.get("wikidata") else 1, 0 if f.get("_poi") else 1, t, int(f["id"][5:]))


def dedupe(features):
    """One feature per place: features sharing a Wikidata item (within 10 km,
    50 km for big areas) or a normalized name (within 150 m) are merged. The
    merged feature has the best-located member's id and position (Wikidata,
    then a tourism POI, then node > way > relation), the most specific kind,
    and any optional value a member had."""
    feats = list({f["id"]: f for f in features}.values())
    parent = list(range(len(feats)))

    def find(i):
        while parent[i] != i:
            parent[i] = parent[parent[i]]
            i = parent[i]
        return i

    def union(i, j):
        a, b = find(i), find(j)
        if a != b:
            parent[max(a, b)] = min(a, b)

    by_qid: dict = {}
    for i, f in enumerate(feats):
        if f.get("wikidata"):
            by_qid.setdefault(f["wikidata"], []).append(i)
    for idx in by_qid.values():
        for a in range(len(idx)):
            for b in range(a + 1, len(idx)):
                fa, fb = feats[idx[a]], feats[idx[b]]
                limit = 50000 if (fa["kind"] in AREA_KINDS or fb["kind"] in AREA_KINDS) else 10000
                if haversine_m(fa["lat"], fa["lng"], fb["lat"], fb["lng"]) <= limit:
                    union(idx[a], idx[b])

    buckets: dict = {}
    for i, f in enumerate(feats):
        buckets.setdefault((norm_name(f["name"]), math.floor(f["lat"] * 100),
                            math.floor(f["lng"] * 100)), []).append(i)
    for (nm, by, bx), idx in buckets.items():
        cand = [j for dy in (-1, 0, 1) for dx in (-1, 0, 1)
                for j in buckets.get((nm, by + dy, bx + dx), ())]
        for i in idx:
            for j in cand:
                if j > i and haversine_m(feats[i]["lat"], feats[i]["lng"],
                                         feats[j]["lat"], feats[j]["lng"]) <= 150:
                    union(i, j)

    groups: dict = {}
    for i in range(len(feats)):
        groups.setdefault(find(i), []).append(feats[i])
    out = []
    for members in groups.values():
        members.sort(key=_location_rank)
        merged = dict(members[0])
        specific = min(members, key=lambda m: KIND_ORDER.get(m["kind"], len(KIND_ORDER)))
        merged["kind"], merged["category"] = specific["kind"], specific["category"]
        for m in members[1:]:
            for k in ("wikidata", "wikipedia", "commons_file", "name_en", "osm_version"):
                if k not in merged and k in m:
                    merged[k] = m[k]
        out.append(merged)
    return sorted(out, key=lambda f: f["id"])


def features_from_elements(elements, cc: str):
    feats = [f for f in (element_to_feature(el, cc) for el in elements.values()) if f]
    out = dedupe(feats)
    for f in out:
        f.pop("_poi", None)
    return out


# ════════════════════════════════════════════════════════════════════════
# Enrich: Wikidata + Commons
# ════════════════════════════════════════════════════════════════════════
def mediawiki_call(ctx: Ctx, api: str, params: dict, ns: str):
    """GET (POST when long) a MediaWiki API with maxlag; cached per request."""
    key = hashlib.sha1((api + "?" + urllib.parse.urlencode(sorted(params.items()))).encode()).hexdigest()
    cached = ctx.cache.get(ns, key)
    if cached is not None:
        return cached
    host = urllib.parse.urlsplit(api).netloc
    attempt = 0       # failures other than maxlag
    lagged = 0        # maxlag refusals for this request
    while True:
        qs = urllib.parse.urlencode(dict(params, format="json", maxlag=str(ctx.maxlag)))
        why = None
        retry_after = None
        try:
            if len(qs) > 1800:
                status, headers, body = ctx.http.request(api, data=qs.encode(), timeout=90, min_gap=WIKI_GAP_S)
            else:
                status, headers, body = ctx.http.request(f"{api}?{qs}", timeout=90, min_gap=WIKI_GAP_S)
        except (socket.timeout, TimeoutError, urllib.error.URLError, ConnectionError,
                http.client.HTTPException, OSError) as e:
            why = f"network error ({type(e).__name__})"
        else:
            retry_after = (headers or {}).get("retry-after")
            if status == 200:
                try:
                    doc = json.loads(body)
                except ValueError:
                    doc, why = None, "unreadable answer"
                if doc is not None:
                    err = doc.get("error")
                    if not err:
                        ctx.cache.put(ns, key, doc)
                        return doc
                    code = err.get("code")
                    if code == "maxlag":
                        lagged += 1
                        if lagged > MAXLAG_WAITS:
                            raise ServiceUnavailable(f"{host}: lagging for too long; run the same command "
                                                     "later to resume")
                        if lagged % 3 == 0 and ctx.maxlag < MAXLAG_CAP:
                            ctx.maxlag = min(MAXLAG_CAP, ctx.maxlag + 5)
                            log(f"    {host}: still lagging; asking for maxlag={ctx.maxlag}")
                        ctx.sleep(_seconds(retry_after, 5.0))
                        continue
                    if code in ("ratelimited", "internal_api_error_DBQueryTimeoutError"):
                        why = f"API says {code}"
                    else:
                        raise ToolError(f"{api}: {code}: {str(err.get('info'))[:200]}")
            elif status in (429, 500, 502, 503, 504):
                why = f"HTTP {status}"
            else:
                raise ToolError(f"{api}: HTTP {status}")
        attempt += 1
        if attempt > ctx.max_retries:
            raise ServiceUnavailable(f"{api} unavailable ({why}); run the same command later to resume")
        wait = _seconds(retry_after, _backoff(attempt) / 4)
        log(f"    {host}: {why}; retry {attempt}/{ctx.max_retries} in {wait:.0f} s")
        ctx.sleep(wait)


def _seconds(retry_after, default: float) -> float:
    try:
        return min(300.0, max(float(retry_after), 1.0)) if retry_after else default
    except ValueError:
        return default


def _claim_values(claims, prop):
    """Values of a property, preferred rank first, deprecated dropped."""
    out = []
    for rank in ("preferred", "normal"):
        for c in claims.get(prop) or []:
            if c.get("rank", "normal") != rank:
                continue
            snak = c.get("mainsnak") or {}
            if snak.get("snaktype") == "value" and "datavalue" in snak:
                out.append(snak["datavalue"].get("value"))
    return out


def parse_entity(e):
    if not isinstance(e, dict) or "missing" in e:
        return None
    claims = e.get("claims") or {}
    coords = [(v["latitude"], v["longitude"]) for v in _claim_values(claims, "P625")
              if isinstance(v, dict) and isinstance(v.get("latitude"), (int, float))
              and isinstance(v.get("longitude"), (int, float))
              and str(v.get("globe", "Q2")).endswith("Q2")]
    sitelinks = e.get("sitelinks") or {}
    return {
        "id": e.get("id"),
        "sitelinks": len(sitelinks),
        "label": ((e.get("labels") or {}).get("en") or {}).get("value"),
        "description": ((e.get("descriptions") or {}).get("en") or {}).get("value"),
        "images": [v for v in _claim_values(claims, "P18") if isinstance(v, str)],
        "coords": coords,
        "enwiki": (sitelinks.get("enwiki") or {}).get("title"),
    }


def fetch_wikidata(ctx: Ctx, qids):
    out = {}
    qids = sorted(set(qids), key=lambda q: int(q[1:]))
    for i in range(0, len(qids), WIKI_BATCH):
        batch = qids[i:i + WIKI_BATCH]
        doc = mediawiki_call(ctx, WIKIDATA_API, {
            "action": "wbgetentities", "ids": "|".join(batch),
            "props": "claims|sitelinks|descriptions|labels", "languages": "en"}, "wikidata")
        for key, ent in (doc.get("entities") or {}).items():
            parsed = parse_entity(ent)
            if parsed:
                out[key] = parsed
                if ent.get("id"):
                    out[ent["id"]] = parsed
                frm = (ent.get("redirects") or {}).get("from")
                if frm:
                    out[frm] = parsed
        if (i // WIKI_BATCH) % 20 == 19:
            log(f"    wikidata: {i + len(batch)}/{len(qids)}")
    return out


def entity_matches(ent, f) -> bool:
    """The Wikidata item is about this place: it has a coordinate within
    25 km (100 km for big areas). OSM sometimes links a statue to the deity
    or a temple to its saint; those items' fame and photos aren't the place's."""
    if not ent or not ent["coords"]:
        return False
    limit = 100000 if f.get("kind") in AREA_KINDS else 25000
    return any(haversine_m(f["lat"], f["lng"], la, lo) <= limit for la, lo in ent["coords"])


class _HtmlText(html.parser.HTMLParser):
    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.parts: list[str] = []
        self.links: list[list[str]] = []
        self._in_a = 0

    def handle_starttag(self, tag, attrs):
        if tag == "a":
            self._in_a += 1
            self.links.append([dict(attrs).get("href") or "", ""])
        elif tag in ("br", "p", "div", "tr", "td", "li"):
            self.parts.append(" ")

    def handle_endtag(self, tag):
        if tag == "a" and self._in_a:
            self._in_a -= 1

    def handle_data(self, data):
        self.parts.append(data)
        if self._in_a and self.links:
            self.links[-1][1] += data


def _squash(s: str) -> str:
    return re.sub(r"\s+", " ", s).strip()


def author_text(raw, limit: int = AUTHOR_MAX):
    """Commons Artist HTML -> plain text credit (<= limit chars). Long
    free-text blurbs fall back to the first user-page link's name."""
    if not raw or not isinstance(raw, str):
        return None
    p = _HtmlText()
    try:
        p.feed(raw)
        p.close()
    except Exception:  # noqa: BLE001 - malformed HTML: use what was parsed
        pass
    text = _squash(re.sub(r"\S+@\S+\.\S+", " ", "".join(p.parts)))
    text = re.sub(r"(?i)\s*\((?:talk|contribs?|uploads|page does not exist)\)", "", text)
    # Commons boilerplate for files without a machine-readable author.
    text = re.sub(r"(?i)^no machine-readable author provided\.?\s*", "", text)
    text = re.sub(r"(?i)\s*assumed \(based on (?:copyright|authorship) claims\)\.?", "", text).strip(" ,;.")
    if text and len(text) <= limit:
        return text
    for href, label in p.links:
        label = _squash(label)
        if label and re.search(r"(?i)(^|[/:=])user:", urllib.parse.unquote(href)):
            return label[:limit]
    if not text:
        return None
    return text[:limit - 1].rstrip() + "…"


def normalize_license(short):
    """Commons LicenseShortName -> canonical name if allowed, else None.
    Allowed: CC0, public domain, CC BY x.x, CC BY-SA x.x (ported or not)."""
    s = re.sub(r"[\s_]+", " ", str(short or "")).strip()
    if re.fullmatch(r"(?i)cc[ -]?(0|zero)( 1\.0)?( universal)?", s):
        return "CC0"
    if re.fullmatch(r"(?i)(public domain|pd)([ -].*)?|pdm( 1\.0)?", s):
        return "Public domain"
    m = re.fullmatch(r"(?i)cc[ -]by([ -]sa)?[ -]([1-4]\.[05])(?:[ -]([a-z]{2,12}))?", s)
    if m:
        name = "CC BY" + ("-SA" if m.group(1) else "") + " " + m.group(2)
        port = (m.group(3) or "").lower()
        if port and port not in ("migrated", "unported", "international"):
            name += " " + port
        return name
    return None


def _strip_tracking(url: str):
    if not isinstance(url, str) or not url:
        return None
    if url.startswith("//"):
        url = "https:" + url
    parts = urllib.parse.urlsplit(url)
    q = [(k, v) for k, v in urllib.parse.parse_qsl(parts.query, keep_blank_values=True)
         if not k.startswith("utm_")]
    return urllib.parse.urlunsplit((parts.scheme, parts.netloc, parts.path, urllib.parse.urlencode(q), ""))


def fetch_commons(ctx: Ctx, files):
    """File name (no "File:") -> photo dict, or None when unusable."""
    out = {}
    files = sorted(set(files))
    for i in range(0, len(files), WIKI_BATCH):
        batch = files[i:i + WIKI_BATCH]
        doc = mediawiki_call(ctx, COMMONS_API, {
            "action": "query", "prop": "imageinfo", "iiprop": "url|extmetadata",
            "iiurlwidth": "800", "iiextmetadatalanguage": "en",
            "iiextmetadatafilter": "Artist|LicenseShortName|LicenseUrl|AttributionRequired",
            "titles": "|".join("File:" + f for f in batch)}, "commons")
        out.update(parse_commons(doc, batch))
    return out


def parse_commons(doc, batch):
    q = doc.get("query") or {}
    rename = {}
    for kind in ("normalized", "redirects"):
        for r in q.get(kind) or []:
            rename[r.get("from")] = r.get("to")
    pages = q.get("pages") or {}
    pages = list(pages.values()) if isinstance(pages, dict) else list(pages)
    by_title = {p.get("title"): p for p in pages}
    out = {}
    for name in batch:
        title = "File:" + name
        for _ in range(3):
            if title in by_title:
                break
            title = rename.get(title, title)
        out[name] = photo_from_page(by_title.get(title))
    return out


def photo_from_page(page):
    if not page or "missing" in page or "invalid" in page:
        return None
    info = (page.get("imageinfo") or [None])[0]
    if not info:
        return None
    meta = info.get("extmetadata") or {}
    lic = normalize_license((meta.get("LicenseShortName") or {}).get("value"))
    if not lic:
        return None
    author = author_text((meta.get("Artist") or {}).get("value"))
    if lic.startswith("CC BY") and not author:
        return None
    url = _strip_tracking(info.get("thumburl") or info.get("url"))
    page_url = info.get("descriptionurl")
    if not url or not re.match(r"https://(upload|thumb)\.wikimedia\.org/", url):
        return None
    lic_url = _strip_tracking((meta.get("LicenseUrl") or {}).get("value"))
    return {
        "image_url": url,
        "image_page_url": page_url if isinstance(page_url, str)
        and page_url.startswith("https://commons.wikimedia.org/wiki/") else None,
        "image_author": author,
        "image_license": lic,
        "image_license_url": lic_url if lic_url and re.match(r"https?://", lic_url) else None,
    }


def importance(kind: str, sitelinks: int, has_photo: bool, has_wikipedia: bool) -> float:
    """0..1 = kind base (0.06-0.20) + 0.60 x log-scaled Wikidata sitelinks
    (saturating at SITELINKS_CAP; the dominant term) + 0.12 with a photo +
    0.08 with a Wikipedia article. A place unknown to Wikidata stays <= 0.40."""
    s = min(1.0, math.log1p(max(0, sitelinks)) / math.log1p(SITELINKS_CAP))
    v = KIND_BASE.get(kind, 0.08) + 0.60 * s + (0.12 if has_photo else 0) + (0.08 if has_wikipedia else 0)
    return round(min(1.0, max(0.0, v)), 3)


def enrich_features(ctx: Ctx, feats):
    ents = fetch_wikidata(ctx, [f["wikidata"] for f in feats if f.get("wikidata")])
    matched = {}
    wanted = set()
    for f in feats:
        ent = ents.get(f.get("wikidata"))
        if ent and entity_matches(ent, f):
            matched[f["id"]] = ent
        cands = (ents[f["wikidata"]]["images"][:3] if f["id"] in matched else []) \
            + ([f["commons_file"]] if f.get("commons_file") else [])
        f["_cands"] = [c.replace("_", " ").strip() for c in cands if c]
        wanted.update(f["_cands"])
    log(f"    wikidata: {len({e['id'] for e in ents.values()})} items, {len(matched)} places match "
        f"their item; commons: {len(wanted)} files")
    photos = fetch_commons(ctx, wanted)
    rows = []
    for f in feats:
        ent = matched.get(f["id"])
        photo = next((photos[c] for c in f.pop("_cands") if photos.get(c)), None)
        name_en = f.get("name_en") or clean_text((ent or {}).get("label"))
        wiki = (wikipedia_url("en", ent["enwiki"]) if ent and ent.get("enwiki") else None) \
            or f.get("wikipedia")
        sitelinks = ent["sitelinks"] if ent else 0
        row = {
            "id": f["id"], "name": f["name"],
            "name_en": name_en if name_en and name_en != f["name"] else None,
            "lat": f["lat"], "lng": f["lng"], "category": f["category"], "kind": f["kind"],
            "wikidata": f.get("wikidata") if ent else None,
            "wikipedia": wiki, "sitelinks": sitelinks,
            "importance": importance(f["kind"], sitelinks, photo is not None, wiki is not None),
            "description": clean_text((ent or {}).get("description"), DESCRIPTION_MAX),
            "country_code": f["country_code"], "osm_version": f.get("osm_version"),
        }
        row.update(photo or {})
        rows.append({k: v for k, v in row.items() if v is not None})
    return rows


# ════════════════════════════════════════════════════════════════════════
# Files
# ════════════════════════════════════════════════════════════════════════
def write_jsonl(path: Path, meta: dict, rows) -> None:
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(path.name + ".tmp")
    with open(tmp, "w", encoding="utf-8") as f:
        f.write(json.dumps({"_meta": meta}, ensure_ascii=False) + "\n")
        for r in rows:
            f.write(json.dumps(r, ensure_ascii=False, separators=(",", ":")) + "\n")
    os.replace(tmp, path)


def read_jsonl(path: Path):
    meta, rows = {}, []
    with open(path, encoding="utf-8") as f:
        for line in f:
            if not line.strip():
                continue
            obj = json.loads(line)
            if "_meta" in obj:
                meta = obj["_meta"]
            else:
                rows.append(obj)
    return meta, rows


def parse_countries(spec: str, ctx: Ctx | None = None):
    """'IN,FR' / '@file' (codes separated by commas, spaces or lines; # comments) / 'all'."""
    spec = (spec or "").strip()
    if spec.lower() == "all":
        if ctx is None:
            raise ToolError("'all' needs network access")
        return list(all_countries(ctx))
    if spec.startswith("@"):
        try:
            spec = re.sub(r"#.*", "", Path(spec[1:]).read_text(encoding="utf-8"))
        except OSError as e:
            raise ToolError(f"cannot read country list: {e}")
    out = []
    for tok in re.split(r"[\s,;]+", spec):
        if not tok:
            continue
        cc = REGION_ALIASES.get(tok.lower(), tok.upper())
        if not re.fullmatch(r"[A-Z]{2}", cc):
            raise ToolError(f"not an ISO 3166-1 alpha-2 country code: {tok!r}")
        if cc not in out:
            out.append(cc)
    if not out:
        raise ToolError("no country given")
    return out


# ════════════════════════════════════════════════════════════════════════
# Upload
# ════════════════════════════════════════════════════════════════════════
def read_env_file(path: Path) -> dict:
    out = {}
    try:
        text = Path(path).read_text(encoding="utf-8")
    except OSError:
        return out
    for line in text.splitlines():
        m = re.match(r"\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*?)\s*$", line)
        if not m or line.lstrip().startswith("#"):
            continue
        v = m.group(2)
        if len(v) >= 2 and v[0] == v[-1] and v[0] in "'\"":
            v = v[1:-1]
        else:
            v = re.sub(r"\s+#.*$", "", v)
        out[m.group(1)] = v
    return out


def supabase_url(env_file: Path) -> str:
    url = os.environ.get("SUPABASE_URL") or read_env_file(env_file).get("SUPABASE_URL")
    if not url or not re.match(r"https://[A-Za-z0-9.-]+(:\d+)?/?$", url):
        raise ToolError(f"SUPABASE_URL not found (environment or {env_file})")
    return url.rstrip("/")


def service_role_key(url: str, run=subprocess.run) -> str:
    """SUPABASE_SERVICE_ROLE_KEY, else the CLI's key list (never printed)."""
    key = os.environ.get("SUPABASE_SERVICE_ROLE_KEY", "").strip()
    if key:
        return key
    m = re.match(r"https://([a-z0-9]{20})\.supabase\.co$", url)
    ref = m.group(1) if m else None
    if not ref:
        try:
            ref = (REPO_DIR / "supabase" / ".temp" / "project-ref").read_text().strip()
        except OSError:
            ref = None
    if not ref:
        raise ToolError("set SUPABASE_SERVICE_ROLE_KEY (project ref unknown for the CLI lookup)")
    try:
        res = run(["supabase", "projects", "api-keys", "--project-ref", ref, "-o", "json"],
                  capture_output=True, text=True, timeout=120)
    except (OSError, subprocess.TimeoutExpired):
        raise ToolError("set SUPABASE_SERVICE_ROLE_KEY (the supabase CLI could not be run)")
    if res.returncode != 0:
        raise ToolError("set SUPABASE_SERVICE_ROLE_KEY (`supabase projects api-keys` failed; "
                        "run `supabase login` first)")
    try:
        keys = json.loads(res.stdout)
    except ValueError:
        raise ToolError("set SUPABASE_SERVICE_ROLE_KEY (unexpected CLI output)")
    if isinstance(keys, dict):
        keys = keys.get("keys") or keys.get("api_keys") or []
    for k in keys if isinstance(keys, list) else []:
        if str(k.get("name", "")).lower() == "service_role" and k.get("api_key"):
            return k["api_key"]
    for k in keys if isinstance(keys, list) else []:
        v = str(k.get("api_key") or "")
        if str(k.get("type", "")).lower() == "secret" and v.startswith("sb_secret_") and "•" not in v:
            return v
    raise ToolError("set SUPABASE_SERVICE_ROLE_KEY (no service-role key in the CLI's list)")


def rpc_headers(key: str) -> dict:
    h = {"apikey": key, "Content-Type": "application/json", "Accept": "application/json"}
    if key.startswith("eyJ"):  # legacy JWT keys also go in Authorization
        h["Authorization"] = "Bearer " + key
    return h


def rpc_call(url: str, key: str, fn: str, payload: dict, sleep=time.sleep, opener=urllib.request.urlopen):
    """POST /rest/v1/rpc/<fn>; returns the decoded JSON. Errors never include the key."""
    body = json.dumps(payload, ensure_ascii=False, separators=(",", ":")).encode()
    for attempt in range(1, 5):
        req = urllib.request.Request(f"{url}/rest/v1/rpc/{fn}", data=body, headers=rpc_headers(key),
                                     method="POST")
        try:
            with opener(req, timeout=120) as resp:
                return json.loads(resp.read() or b"null")
        except urllib.error.HTTPError as e:
            detail = e.read()[:400].decode("utf-8", "replace")
            try:
                d = json.loads(detail)
                detail = f"{d.get('code', '')} {d.get('message', '')}".strip()
            except ValueError:
                pass
            if e.code < 500 and e.code != 429:
                raise ToolError(f"{fn}: HTTP {e.code}: {detail}")
            why = f"HTTP {e.code}"
        except (urllib.error.URLError, socket.timeout, TimeoutError, ConnectionError, OSError) as e:
            why = type(e).__name__
        if attempt == 4:
            raise ServiceUnavailable(f"{fn}: {why}; run the same command again to resume")
        log(f"    {fn}: {why}; retry {attempt}/3")
        sleep(5 * attempt)


def upload_file(url: str, key: str, path: Path, run_id: str, state_dir: Path, *,
                country: str | None = None, bbox=None, finish: bool = True,
                rpc=rpc_call, out=print):
    meta, rows = read_jsonl(path)
    cc = (country or meta.get("country") or "").upper()
    if not re.fullmatch(r"[A-Z]{2}", cc):
        raise ToolError(f"{path}: unknown country; pass --country")
    if bbox is None and meta.get("bbox"):
        bbox = tuple(meta["bbox"])
    digest = hashlib.sha1(Path(path).read_bytes()).hexdigest()
    state_path = Path(state_dir) / f"{run_id}_{cc}.json"
    try:
        state = json.loads(state_path.read_text())
        if state.get("sha1") != digest:
            state = {}
    except (OSError, ValueError):
        state = {}
    state.setdefault("sha1", digest)
    state.setdefault("batches", 0)
    state.setdefault("written", 0)
    batches = [rows[i:i + UPLOAD_BATCH] for i in range(0, len(rows), UPLOAD_BATCH)]
    for i, batch in enumerate(batches):
        if i < state["batches"]:
            continue
        n = int(rpc(url, key, "osm_places_upsert", {"p_rows": batch, "p_run": run_id}) or 0)
        state["written"] += n
        state["batches"] = i + 1
        state_path.parent.mkdir(parents=True, exist_ok=True)
        state_path.write_text(json.dumps(state))
    deleted = None
    if finish and rows:
        payload = {"p_run": run_id, "p_country_code": cc}
        if bbox:
            payload.update(p_min_lat=bbox[0], p_min_lng=bbox[1], p_max_lat=bbox[2], p_max_lng=bbox[3])
        deleted = int(rpc(url, key, "osm_places_finish_run", payload) or 0)
        state["finished"] = True
        state_path.write_text(json.dumps(state))
    out(f"{cc}: {len(rows)} rows sent, {state['written']} written, "
        f"{len(rows) - state['written']} rejected"
        + (f", {deleted} old rows removed" if deleted is not None else ", clean-up skipped"))
    return {"country": cc, "rows": len(rows), "written": state["written"], "deleted": deleted}


# ════════════════════════════════════════════════════════════════════════
# Commands
# ════════════════════════════════════════════════════════════════════════
def _ctx(args) -> Ctx:
    endpoints = args.overpass_url or OVERPASS_ENDPOINTS
    for u in endpoints:
        if not re.match(r"https?://", u):
            raise ToolError(f"--overpass-url must be an http(s) URL: {u!r}")
    return Ctx(Http(user_agent(args.user_agent, args.contact)),
               Cache(Path(args.work_dir) / "cache", 0 if args.cache_days <= 0 else args.cache_days),
               endpoints=endpoints, max_retries=args.retries)


def _countries(args, ctx=None, stage=None):
    """Countries a command works on. For enrich/upload (`stage` set), `all`
    means every country that has a file of that stage in the data dir."""
    if getattr(args, "region", None):
        cc = REGION_ALIASES.get(args.region.lower())
        if not cc:
            raise ToolError(f"unknown region {args.region!r} (known: {', '.join(REGION_ALIASES)})")
        return [cc]
    if getattr(args, "country", None):
        return parse_countries(args.country)
    if getattr(args, "countries", None):
        if stage and args.countries.strip().lower() == "all":
            found = sorted(p.name.split(".")[0] for p in _data_path(args, "XX", stage).parent.glob(
                f"*.{stage}.osm.jsonl") if re.fullmatch(r"[A-Z]{2}", p.name.split(".")[0]))
            if not found:
                raise ToolError(f"no *.{stage}.osm.jsonl files in {_data_path(args, 'XX', stage).parent}")
            return found
        return parse_countries(args.countries, ctx)
    raise ToolError("pass --country CC, --countries LIST|@FILE|all (or --region india)")


def _data_path(args, cc: str, stage: str) -> Path:
    return Path(args.data_dir or Path(args.work_dir) / "data") / f"{cc}.{stage}.osm.jsonl"


def cmd_countries(args) -> int:
    for cc, name in all_countries(_ctx(args)).items():
        print(f"{cc}  {name}")
    return 0


def cmd_harvest(args) -> int:
    ctx = _ctx(args)
    ccs = _countries(args, ctx)
    if args.out and len(ccs) != 1:
        raise ToolError("--out takes one country; use --data-dir for several")
    bbox_arg = parse_bbox(args.bbox) if args.bbox else None
    if bbox_arg and len(ccs) != 1:
        raise ToolError("--bbox takes one country")
    failed = []
    for cc in ccs:
        try:
            bbox = bbox_arg or country_bbox(ctx, cc)
            t0 = time.monotonic()
            elements = harvest_elements(ctx, cc, bbox, args.tile_deg or initial_tile_deg(cc))
            feats = features_from_elements(elements, cc)
            out = Path(args.out) if args.out else _data_path(args, cc, "harvest")
            write_jsonl(out, {"format": "osm-places-harvest/1", "country": cc,
                              "bbox": list(bbox_arg) if bbox_arg else None,
                              "query_version": QUERY_VERSION,
                              "harvested_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())}, feats)
            log(f"{cc}: {len(elements)} OSM features -> {len(feats)} places "
                f"({time.monotonic() - t0:.0f} s) -> {out}")
        except ServiceUnavailable:
            raise
        except ToolError as e:
            log(f"{cc}: FAILED: {e}")
            failed.append(cc)
    if failed:
        log(f"failed: {' '.join(failed)}")
    return 1 if failed else 0


def cmd_enrich(args) -> int:
    ctx = _ctx(args)
    if args.inp:
        if not args.out:
            raise ToolError("--in needs --out")
        jobs = [(Path(args.inp), Path(args.out))]
    else:
        jobs = [(_data_path(args, cc, "harvest"), _data_path(args, cc, "enriched"))
                for cc in _countries(args, ctx, stage="harvest")]
    for src, dst in jobs:
        meta, feats = read_jsonl(src)
        t0 = time.monotonic()
        rows = enrich_features(ctx, feats)
        meta = dict(meta, format="osm-places-enriched/1",
                    enriched_at=time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()))
        write_jsonl(dst, meta, rows)
        photos = sum(1 for r in rows if r.get("image_url"))
        log(f"{meta.get('country', '?')}: {len(rows)} places, {photos} with a photo, "
            f"{sum(1 for r in rows if r.get('sitelinks'))} on Wikidata ({time.monotonic() - t0:.0f} s) -> {dst}")
    return 0


def cmd_upload(args) -> int:
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._:-]{0,63}", args.run or ""):
        raise ToolError("--run: letters, digits, . _ : - (at most 64), e.g. 2026-11")
    if args.inp:
        jobs = [(Path(args.inp), args.country.upper() if args.country else None)]
    else:
        jobs = [(_data_path(args, cc, "enriched"), cc) for cc in _countries(args, None, stage="enriched")]
    if args.bbox and len(jobs) != 1:
        raise ToolError("--bbox takes one file/country")
    url = supabase_url(Path(args.env_file))
    key = service_role_key(url)
    state_dir = Path(args.work_dir) / "upload_state"
    for path, cc in jobs:
        upload_file(url, key, path, args.run, state_dir, country=cc,
                    bbox=parse_bbox(args.bbox) if args.bbox else None, finish=not args.no_finish)
    return 0


def build_parser() -> argparse.ArgumentParser:
    common = argparse.ArgumentParser(add_help=False)
    common.add_argument("--work-dir", default=str(DEFAULT_WORK_DIR),
                        help="cache and state (default tool/.osm_work)")
    common.add_argument("--data-dir", help="harvest/enriched files (default <work-dir>/data)")
    common.add_argument("--user-agent", default=DEFAULT_USER_AGENT,
                        help=f"generic User-Agent (default {DEFAULT_USER_AGENT})")
    common.add_argument("--contact", help="your contact (email or URL), appended to the User-Agent "
                                          "as Wikimedia asks of bulk clients")
    common.add_argument("--cache-days", type=float, default=20,
                        help="reuse cached answers up to this age (default 20; 0 = always refetch)")
    common.add_argument("--retries", type=int, default=12,
                        help="retries per request before giving up (default 12: about 75 min of "
                             "backoff on a busy Overpass)")
    common.add_argument("--overpass-url", action="append",
                        help="Overpass interpreter URL to use instead of the public list "
                             "(repeatable), e.g. a private instance")
    sel = argparse.ArgumentParser(add_help=False)
    sel.add_argument("--country", help="one ISO 3166-1 alpha-2 code, e.g. IN")
    sel.add_argument("--countries", help="IN,FR,US  |  @file (one code per line)  |  all")
    sel.add_argument("--region", help="alias: india (= --country IN)")

    p = argparse.ArgumentParser(description=__doc__.split("\n\n")[0],
                                formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = p.add_subparsers(dest="cmd", required=True)
    sub.add_parser("countries", parents=[common], help="list OSM country codes")
    h = sub.add_parser("harvest", parents=[common, sel], help="Overpass -> <CC>.harvest.osm.jsonl")
    h.add_argument("--bbox", help="south,west,north,east: only this part of the country")
    h.add_argument("--tile-deg", type=float, help="starting tile size in degrees (default by density)")
    h.add_argument("--out", help="output file (one country)")
    e = sub.add_parser("enrich", parents=[common, sel], help="+ Wikidata/Commons -> <CC>.enriched.osm.jsonl")
    e.add_argument("--in", dest="inp", help="harvest file")
    e.add_argument("--out", help="enriched file")
    u = sub.add_parser("upload", parents=[common, sel], help="enriched rows -> Supabase (service role)")
    u.add_argument("--in", dest="inp", help="enriched file")
    u.add_argument("--run", required=True, help="import run id, e.g. 2026-11")
    u.add_argument("--bbox", help="limit the clean-up of old rows to this box (default: the "
                                  "harvest's --bbox, else the whole country)")
    u.add_argument("--no-finish", action="store_true", help="upsert only; don't delete old rows")
    u.add_argument("--env-file", default=str(REPO_DIR / ".env"), help="where SUPABASE_URL is (default .env)")
    return p


def main(argv=None) -> int:
    args = build_parser().parse_args(argv)
    try:
        return {"countries": cmd_countries, "harvest": cmd_harvest,
                "enrich": cmd_enrich, "upload": cmd_upload}[args.cmd](args)
    except ToolError as e:
        log(f"error: {e}")
        return 2
    except KeyboardInterrupt:
        log("interrupted; run the same command again to resume")
        return 130


if __name__ == "__main__":
    sys.exit(main())
