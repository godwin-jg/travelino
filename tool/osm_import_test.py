"""Tests for tool/osm_import.py (no network): python3 -m unittest tool/osm_import_test.py

Fixtures in tool/osm_fixtures/ are cut from real answers for the Mysuru test
box (12.0,76.3,12.7,77.0): Overpass elements (tags trimmed to the ones the
rules read), Wikidata wbgetentities (P18/P625/P31 claims + sitelinks) and
Commons imageinfo.
"""

import contextlib
import io
import json
import math
import re
import sys
import tempfile
import unittest
import urllib.parse
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import osm_import as oi  # noqa: E402

oi.log = lambda msg: None  # keep test output clean
FIX = Path(__file__).resolve().parent / "osm_fixtures"


def load(name):
    return json.loads((FIX / name).read_text(encoding="utf-8"))


def sample_elements():
    return {(e["type"], e["id"]): e for e in load("overpass_mysuru.json")["elements"]}


def feature(fid, name, lat, lng, kind="attraction", category="viewpoint", **kw):
    f = {"id": fid, "name": name, "lat": lat, "lng": lng, "kind": kind, "category": category,
         "country_code": "IN"}
    f.update(kw)
    return f


class FakeCache(oi.Cache):
    """In-memory cache."""

    def __init__(self):
        self.d = {}

    def get(self, ns, key):
        v = self.d.get((ns, key))
        return json.loads(v) if v is not None else None

    def put(self, ns, key, value):
        self.d[(ns, key)] = json.dumps(value)


class FakeHttp:
    """Routes requests to a handler(url, params) -> (status, headers, body)."""

    def __init__(self, handler):
        self.handler = handler
        self.calls = []

    def request(self, url, data=None, timeout=60, min_gap=0.0, headers=None):
        parts = urllib.parse.urlsplit(url)
        params = dict(urllib.parse.parse_qsl(data.decode() if data else parts.query))
        self.calls.append((parts.netloc, params))
        status, hdrs, body = self.handler(parts.netloc, params)  # may raise like urllib
        if isinstance(body, (dict, list)):
            body = json.dumps(body)
        return status, hdrs, body.encode() if isinstance(body, str) else body


def ctx_with(handler, **kw):
    return oi.Ctx(FakeHttp(handler), FakeCache(), sleep=lambda s: None, **kw)


def wiki_handler(netloc, params):
    """Wikidata + Commons answers built from the fixtures."""
    if netloc == "www.wikidata.org":
        ents = load("wikidata_mysuru.json")["entities"]
        out = {q: ents.get(q, {"id": q, "missing": ""}) for q in params["ids"].split("|")}
        return 200, {}, {"entities": out, "success": 1}
    if netloc == "commons.wikimedia.org":
        pages = load("commons_mysuru.json")["query"]["pages"]
        by_title = {p["title"]: p for p in pages.values()}
        out, n = {}, -1
        for t in params["titles"].split("|"):
            if t in by_title:
                out[str(by_title[t]["pageid"])] = by_title[t]
            else:
                out[str(n)] = {"ns": 6, "title": t, "missing": ""}
                n -= 1
        return 200, {}, {"batchcomplete": "", "query": {"pages": out}}
    raise AssertionError(netloc)


def bbox_of_query(q):
    m = re.search(r"\(area\.c\)\(([-\d.]+),([-\d.]+),([-\d.]+),([-\d.]+)\)", q)
    return tuple(float(x) for x in m.groups())


# ════════════════════════════════════════════════════════════════════════
class FilterRules(unittest.TestCase):
    def k(self, **tags):
        tags.setdefault("name", "X")
        return oi.keep(tags)

    def test_name_required(self):
        self.assertFalse(oi.keep({"tourism": "museum"}))
        self.assertFalse(oi.keep({"tourism": "museum", "name": "  "}))

    def test_always_kept_values(self):
        for tags in ({"tourism": v} for v in ("attraction", "viewpoint", "museum", "gallery", "zoo",
                                              "aquarium", "theme_park")):
            self.assertTrue(self.k(**tags), tags)
        for v in ("fort", "castle", "palace", "monument", "ruins", "archaeological_site"):
            self.assertTrue(self.k(historic=v), v)
        for v in ("waterfall", "beach", "cave_entrance", "hot_spring"):
            self.assertTrue(self.k(natural=v), v)
        self.assertTrue(self.k(leisure="nature_reserve"))
        self.assertTrue(self.k(boundary="national_park"))
        self.assertTrue(self.k(boundary="protected_area"))
        self.assertTrue(self.k(man_made="lighthouse"))
        self.assertTrue(self.k(man_made="tower", **{"tower:type": "observation"}))

    def test_waterfalls_as_mapped_in_osm(self):
        # OSM maps waterfalls as waterway=waterfall (natural=waterfall is rare).
        self.assertTrue(self.k(waterway="waterfall"))
        self.assertFalse(self.k(waterway="stream"))
        self.assertEqual(oi.classify({"waterway": "waterfall"}, "Jog Falls"), ("waterfall", "waterfall"))
        self.assertIn('["waterway"="waterfall"]["name"]', oi.OVERPASS_FILTERS)

    def test_wikidata_only_rules(self):
        for tags in ({"historic": "memorial"}, {"natural": "peak"}, {"leisure": "park"},
                     {"leisure": "garden"}, {"natural": "water", "water": "lake"},
                     {"natural": "water", "water": "reservoir"}, {"amenity": "place_of_worship"}):
            self.assertFalse(self.k(**tags), tags)
            self.assertTrue(self.k(wikidata="Q42", **tags), tags)
        self.assertFalse(self.k(leisure="park", wikidata="not-a-qid"))

    def test_place_of_worship_with_tourism_historic_heritage(self):
        for extra in ({"tourism": "attraction"}, {"tourism": "artwork"}, {"historic": "yes"},
                      {"heritage": "2"}):
            self.assertTrue(self.k(amenity="place_of_worship", **extra), extra)
        self.assertFalse(self.k(amenity="place_of_worship", tourism="no"))

    def test_rejected(self):
        self.assertFalse(self.k(natural="water", water="pond", wikidata="Q1"))
        self.assertFalse(self.k(man_made="tower", **{"tower:type": "communication"}))
        self.assertFalse(self.k(tourism="hotel"))
        self.assertFalse(self.k(tourism="picnic_site"))
        self.assertFalse(self.k(boundary="protected_area", protect_class="12"))  # water protection zone
        self.assertTrue(self.k(boundary="protected_area", protect_class="4"))

    def test_sample_dropped_and_kept(self):
        feats = {f["id"]: f for f in oi.features_from_elements(sample_elements(), "IN")}
        for dropped in ("osm:w28207860",    # reservoir without wikidata
                        "osm:n1651387846",  # peak without wikidata
                        "osm:w142758504",   # memorial + garden without wikidata
                        "osm:n1153369419",  # small temple, no wikidata/tourism/historic
                        "osm:n6779117311"):  # park without wikidata
            self.assertNotIn(dropped, feats)
        for kept in ("osm:w656323590", "osm:r5422792", "osm:n1575083830", "osm:n623632105",
                     "osm:w85568390", "osm:w28240152", "osm:n666631038"):
            self.assertIn(kept, feats)

    def test_overpass_query(self):
        q = oi.overpass_query("IN", (12.0, 76.3, 12.7, 77.0))
        self.assertTrue(q.startswith("[out:json][timeout:180];"))
        self.assertIn('area["ISO3166-1"="IN"][admin_level=2]->.c;', q)
        self.assertEqual(q.count("(area.c)(12,76.3,12.7,77);"), len(oi.OVERPASS_FILTERS))
        self.assertTrue(q.rstrip().endswith("out center tags;"))
        self.assertIn('["natural"="peak"]["name"]["wikidata"]', q)


class CategoryKind(unittest.TestCase):
    def c(self, name="X", **tags):
        return oi.classify(tags, name)

    def test_mapping(self):
        cases = [
            ({"natural": "waterfall"}, ("waterfall", "waterfall")),
            ({"natural": "beach"}, ("beach", "beach")),
            ({"natural": "peak", "tourism": "viewpoint"}, ("mountain", "peak")),
            ({"natural": "cave_entrance"}, ("mountain", "cave")),
            ({"natural": "hot_spring"}, ("other", "hot_spring")),
            ({"historic": "castle", "castle_type": "palace"}, ("viewpoint", "palace")),
            ({"historic": "castle", "castle_type": "fortress"}, ("viewpoint", "fort")),
            ({"historic": "castle"}, ("viewpoint", "castle")),
            ({"historic": "fort", "tourism": "attraction"}, ("viewpoint", "fort")),
            ({"historic": "ruins"}, ("viewpoint", "ruins")),
            ({"tourism": "museum"}, ("museum", "museum")),
            ({"tourism": "gallery"}, ("museum", "gallery")),
            ({"tourism": "zoo"}, ("park", "zoo")),
            ({"tourism": "theme_park"}, ("other", "theme_park")),
            ({"boundary": "national_park"}, ("park", "national_park")),
            ({"boundary": "protected_area", "protect_class": "2"}, ("park", "national_park")),
            ({"leisure": "nature_reserve"}, ("park", "nature_reserve")),
            ({"natural": "water", "water": "lake"}, ("viewpoint", "lake")),
            ({"natural": "water", "water": "reservoir"}, ("viewpoint", "reservoir")),
            ({"man_made": "lighthouse"}, ("viewpoint", "lighthouse")),
            ({"man_made": "tower", "tower:type": "observation"}, ("viewpoint", "observation_tower")),
            ({"leisure": "garden"}, ("park", "garden")),
            ({"leisure": "park", "tourism": "attraction"}, ("park", "park")),
            ({"tourism": "viewpoint"}, ("viewpoint", "viewpoint")),
            ({"tourism": "attraction"}, ("viewpoint", "attraction")),
        ]
        for tags, want in cases:
            self.assertEqual(self.c(**tags), want, tags)
            self.assertIn(want[0], oi.CATEGORIES)

    def test_worship_kinds(self):
        pow_ = {"amenity": "place_of_worship"}
        self.assertEqual(self.c("Sri Chamundeshwari Temple", religion="hindu", **pow_), ("temple", "temple"))
        self.assertEqual(self.c("St. Philomena's Church", religion="christian", **pow_), ("temple", "church"))
        self.assertEqual(self.c("Jama Masjid", religion="muslim", **pow_), ("temple", "mosque"))
        self.assertEqual(self.c("Dargah Sharif", religion="muslim", **pow_), ("temple", "dargah"))
        self.assertEqual(self.c("Golden Temple", religion="sikh", **pow_), ("temple", "gurudwara"))
        self.assertEqual(self.c("Hemis Gompa", religion="buddhist", **pow_), ("temple", "monastery"))
        self.assertEqual(self.c("Meiji Jingu", religion="shinto", **pow_), ("temple", "shrine"))
        self.assertEqual(self.c("Unknown", **pow_), ("temple", "place_of_worship"))

    def test_religious_heritage_is_a_temple(self):
        self.assertEqual(self.c("Keshava Temple", historic="archaeological_site", religion="hindu"),
                         ("temple", "temple"))
        self.assertEqual(self.c("Ranganatha Temple", historic="monument"), ("temple", "temple"))
        self.assertEqual(self.c("Gumbaz", historic="monument"), ("viewpoint", "monument"))

    def test_attraction_that_is_a_temple(self):
        # Live OSM (Nov 2026): Somanathapura's temple is tagged only
        # tourism=attraction + historic=yes.
        self.assertEqual(self.c("Chennakesava Temple", tourism="attraction", historic="yes"),
                         ("temple", "temple"))
        self.assertEqual(self.c("Old Chapel", tourism="attraction"), ("temple", "church"))
        self.assertEqual(self.c("Hilltop shrine", tourism="attraction", religion="hindu"), ("temple", "temple"))
        self.assertEqual(self.c("Temple Bar", tourism="attraction"), ("viewpoint", "attraction"))
        self.assertEqual(self.c("Church Street Market", tourism="attraction"), ("viewpoint", "attraction"))

    def test_sanctuary(self):
        self.assertEqual(self.c("Arabithittu WLS", boundary="protected_area", leisure="nature_reserve"),
                         ("park", "wildlife_sanctuary"))

    def test_sample_mapping(self):
        feats = {f["id"]: f for f in oi.features_from_elements(sample_elements(), "IN")}
        self.assertEqual((feats["osm:w656323590"]["category"], feats["osm:w656323590"]["kind"]),
                         ("viewpoint", "palace"))  # Mysore Palace: historic=castle, castle_type=palace
        self.assertEqual(feats["osm:w28275837"]["kind"], "church")
        self.assertEqual(feats["osm:w28950421"]["kind"], "zoo")
        self.assertEqual(feats["osm:w151811090"]["category"], "temple")  # Somanathapura
        self.assertEqual(feats["osm:n1575083830"]["kind"], "peak")      # Chamundi Hill
        for f in feats.values():
            self.assertIn(f["category"], oi.CATEGORIES)
            self.assertIn(f["kind"], oi.KIND_BASE)
            self.assertEqual(f["country_code"], "IN")


class CenterHandling(unittest.TestCase):
    def test_node_way_relation(self):
        node = {"type": "node", "id": 1, "lat": 12.5, "lon": 76.5, "tags": {"name": "A", "tourism": "museum"}}
        way = {"type": "way", "id": 2, "center": {"lat": 12.25, "lon": 76.75},
               "tags": {"name": "B", "tourism": "zoo"}}
        rel = {"type": "relation", "id": 3, "center": {"lat": -1.5, "lon": -60.25},
               "tags": {"name": "C", "boundary": "national_park"}}
        f = oi.element_to_feature(node, "IN")
        self.assertEqual((f["id"], f["lat"], f["lng"]), ("osm:n1", 12.5, 76.5))
        f = oi.element_to_feature(way, "IN")
        self.assertEqual((f["id"], f["lat"], f["lng"]), ("osm:w2", 12.25, 76.75))
        f = oi.element_to_feature(rel, "BR")
        self.assertEqual((f["id"], f["lat"], f["lng"], f["country_code"]), ("osm:r3", -1.5, -60.25, "BR"))

    def test_missing_or_bad_center_dropped(self):
        self.assertIsNone(oi.element_to_feature(
            {"type": "way", "id": 2, "tags": {"name": "B", "tourism": "zoo"}}, "IN"))
        self.assertIsNone(oi.element_to_feature(
            {"type": "way", "id": 2, "lat": 1, "lon": 1, "tags": {"name": "B", "tourism": "zoo"}}, "IN"))
        self.assertIsNone(oi.element_to_feature(
            {"type": "node", "id": 2, "lat": 95, "lon": 1, "tags": {"name": "B", "tourism": "zoo"}}, "IN"))

    def test_sample_ways_use_center(self):
        els = sample_elements()
        palace = els[("way", 656323590)]
        f = oi.element_to_feature(palace, "IN")
        self.assertEqual((f["lat"], f["lng"]), (round(palace["center"]["lat"], 7), round(palace["center"]["lon"], 7)))

    def test_optional_fields(self):
        f = oi.element_to_feature({"type": "node", "id": 9, "lat": 1, "lon": 2, "version": 7, "tags": {
            "name": "Lingambudhi Kere", "name:en": "Lingambudhi Lake", "natural": "water", "water": "lake",
            "wikidata": "Q6553754", "wikipedia": "en:Lingambudhi Lake",
            "wikimedia_commons": "File:Lingambudhi_Lake_when_filled.jpeg"}}, "IN")
        self.assertEqual(f["name_en"], "Lingambudhi Lake")
        self.assertEqual(f["wikidata"], "Q6553754")
        self.assertEqual(f["wikipedia"], "https://en.wikipedia.org/wiki/Lingambudhi_Lake")
        self.assertEqual(f["commons_file"], "Lingambudhi Lake when filled.jpeg")
        self.assertEqual(f["osm_version"], 7)
        same = oi.element_to_feature({"type": "node", "id": 9, "lat": 1, "lon": 2, "tags": {
            "name": "Mysore Palace", "name:en": "Mysore Palace", "tourism": "attraction"}}, "IN")
        self.assertNotIn("name_en", same)


class Licences(unittest.TestCase):
    def test_allowlist(self):
        ok = {"CC0": "CC0", "CC0 1.0": "CC0", "Public domain": "Public domain",
              "CC BY 2.0": "CC BY 2.0", "CC BY-SA 4.0": "CC BY-SA 4.0", "CC-BY-SA-3.0": "CC BY-SA 3.0",
              "CC BY-SA 3.0 de": "CC BY-SA 3.0 de", "cc by 2.5 in": "CC BY 2.5 in",
              "CC BY-SA 3.0 migrated": "CC BY-SA 3.0"}
        for raw, want in ok.items():
            self.assertEqual(oi.normalize_license(raw), want, raw)
        for bad in ("GFDL 1.2", "GFDL", "CC BY-NC 2.0", "CC BY-NC-SA 4.0", "CC BY-ND 4.0", "FAL",
                    "Attribution", "Copyrighted free use", "GODL-India", "", None, "CC BY 9.9"):
            self.assertIsNone(oi.normalize_license(bad), bad)

    def test_sample_photos(self):
        photos = oi.parse_commons(load("commons_mysuru.json"), [
            "Mysore Palace Morning.jpg",
            "Beautiful Exterior view of St. Philomena’s Cathedral, Mysuru, Karnataka.jpg",
            "Mahishasura statue at the Chamundeswari Temple, Mysuru, Karnataka, India (2007) 1.jpg",
            "Islands River Ranganathittu Srirangapatna Jan24 A7C 09120.jpg",
            "View of Chennakesava temple at Somanathpura, from the porch entrance.jpg",
            "Not in the answer.jpg"])
        self.assertIsNone(photos["Mysore Palace Morning.jpg"])  # GFDL 1.2 only: dropped
        self.assertIsNone(photos["Not in the answer.jpg"])
        p = photos["Beautiful Exterior view of St. Philomena’s Cathedral, Mysuru, Karnataka.jpg"]
        self.assertEqual(p["image_license"], "CC BY-SA 4.0")
        self.assertEqual(p["image_author"], "Shashank Mehendale")
        self.assertEqual(p["image_license_url"], "https://creativecommons.org/licenses/by-sa/4.0")
        self.assertTrue(p["image_page_url"].startswith("https://commons.wikimedia.org/wiki/File:"))
        self.assertTrue(p["image_url"].startswith("https://thumb.wikimedia.org/"))
        self.assertNotIn("utm_", p["image_url"])
        pd = photos["Mahishasura statue at the Chamundeswari Temple, Mysuru, Karnataka, India (2007) 1.jpg"]
        self.assertEqual(pd["image_license"], "Public domain")
        self.assertIsNone(pd["image_license_url"])
        self.assertEqual(photos["View of Chennakesava temple at Somanathpura, from the porch entrance.jpg"]
                         ["image_license"], "CC BY-SA 3.0")

    def test_cc_by_needs_an_author(self):
        page = {"title": "File:X.jpg", "imageinfo": [{
            "thumburl": "https://upload.wikimedia.org/x.jpg", "descriptionurl": "https://commons.wikimedia.org/wiki/File:X.jpg",
            "extmetadata": {"LicenseShortName": {"value": "CC BY 4.0"}, "Artist": {"value": "<span> </span>"}}}]}
        self.assertIsNone(oi.photo_from_page(page))
        page["imageinfo"][0]["extmetadata"]["LicenseShortName"]["value"] = "CC0"
        self.assertEqual(oi.photo_from_page(page)["image_license"], "CC0")

    def test_foreign_host_rejected(self):
        page = {"title": "File:X.jpg", "imageinfo": [{
            "thumburl": "https://evil.example/x.jpg",
            "extmetadata": {"LicenseShortName": {"value": "CC0"}}}]}
        self.assertIsNone(oi.photo_from_page(page))


class AuthorHtml(unittest.TestCase):
    def test_sample_artists(self):
        want = {
            "36123357": "Muhammad Mahdi Karim",
            "94209985": "Shashank Mehendale",
            "7507162": "Prakashsubbarao at English Wikipedia",
            "12104846": "Vedamurthy J",
            # A long free-text blurb (a table with a licence note and an email):
            # the user-page link's name.
            "144242633": "Timothy A. Gonsalves",
        }
        pages = load("commons_mysuru.json")["query"]["pages"]
        for pid, name in want.items():
            raw = pages[pid]["imageinfo"][0]["extmetadata"]["Artist"]["value"]
            self.assertEqual(oi.author_text(raw), name, pid)

    def test_plain_entities_and_limit(self):
        self.assertEqual(oi.author_text("Jos&eacute; &amp; Ana\n  (talk)"), "José & Ana")
        # Seen on Commons: user link + talk + uploads links.
        self.assertEqual(oi.author_text(
            '<a href="https://en.wikipedia.org/wiki/User:Psgs123xyz">Psgs123xyz</a> (<a href="https://en.wikipedia.org/'
            'wiki/User_talk:Psgs123xyz">talk</a>) (<a href="https://en.wikipedia.org/wiki/Special:ListFiles/Psgs123xyz">'
            'Uploads</a>).'), "Psgs123xyz")
        # Commons boilerplate when no author is machine-readable.
        self.assertEqual(oi.author_text("No machine-readable author provided. <a href=\"//commons.wikimedia.org/wiki/"
                                        "User:DavidEdgar\">David Edgar</a> assumed (based on copyright claims)."),
                         "David Edgar")
        self.assertIsNone(oi.author_text("<br/>"))
        self.assertIsNone(oi.author_text(None))
        long = oi.author_text("word " * 100)
        self.assertLessEqual(len(long), oi.AUTHOR_MAX)
        self.assertTrue(long.endswith("…"))
        self.assertNotIn("@", oi.author_text("Jane Doe jane.doe@example.org"))


class Importance(unittest.TestCase):
    def enriched(self):
        feats = oi.features_from_elements(sample_elements(), "IN")
        rows = oi.enrich_features(ctx_with(wiki_handler), feats)
        return {r["id"]: r for r in rows}

    def test_palace_above_small_temple(self):
        rows = self.enriched()
        palace = rows["osm:w656323590"]           # Mysore Palace, 29 sitelinks
        small = rows["osm:n666631038"]            # Ranganatha Temple: no Wikidata
        chamundi = rows["osm:r5422792"]           # Chamundeshwari, 12 sitelinks
        self.assertGreater(palace["importance"], 0.6)
        self.assertLess(small["importance"], 0.2)
        self.assertGreater(palace["importance"], chamundi["importance"])
        self.assertGreater(chamundi["importance"], small["importance"])
        ranked = sorted(rows.values(), key=lambda r: -r["importance"])
        self.assertIn(palace["id"], [r["id"] for r in ranked[:3]])

    def test_monotonic_and_bounded(self):
        last = -1
        for s in (0, 1, 2, 5, 10, 20, 40, 80):
            v = oi.importance("temple", s, False, False)
            self.assertGreater(v, last)
            last = v
        # The sitelinks term saturates at SITELINKS_CAP.
        self.assertEqual(oi.importance("temple", 500, False, False), last)
        self.assertEqual(oi.importance("waterfall", 10 ** 6, True, True), 1.0)
        self.assertGreaterEqual(oi.importance("memorial", 0, False, False), 0)
        self.assertGreater(oi.importance("temple", 0, True, True), oi.importance("temple", 0, False, False))
        # Sitelinks dominate the kind base.
        self.assertGreater(oi.importance("memorial", 10, False, False), oi.importance("waterfall", 0, False, False))


class Enrich(unittest.TestCase):
    def setUp(self):
        feats = oi.features_from_elements(sample_elements(), "IN")
        self.ctx = ctx_with(wiki_handler)
        self.rows = {r["id"]: r for r in oi.enrich_features(self.ctx, feats)}

    def test_wikidata_values(self):
        palace = self.rows["osm:w656323590"]
        self.assertEqual(palace["sitelinks"], 29)
        self.assertEqual(palace["wikipedia"], "https://en.wikipedia.org/wiki/Mysore_Palace")
        self.assertNotIn("image_url", palace)  # its only P18 is GFDL
        church = self.rows["osm:w28275837"]
        self.assertEqual(church["image_author"], "Shashank Mehendale")
        self.assertEqual(church["image_license"], "CC BY-SA 4.0")
        self.assertEqual(church["wikipedia"], "https://en.wikipedia.org/wiki/St._Philomena's_Cathedral,_Mysore")

    def test_mismatched_item_not_used(self):
        # OSM links the Mahishasura statue to the mythological figure (34
        # sitelinks, no coordinate): its fame and photo are not the statue's.
        statue = self.rows["osm:n3668309489"]
        self.assertEqual(statue["sitelinks"], 0)
        self.assertNotIn("wikidata", statue)
        self.assertNotIn("image_url", statue)
        self.assertLess(statue["importance"], 0.3)

    def test_merged_duplicates(self):
        # Ranganathittu: tourism node + protected-area relation share Q3846171.
        self.assertIn("osm:n411451909", self.rows)
        self.assertNotIn("osm:r9329660", self.rows)
        bird = self.rows["osm:n411451909"]
        self.assertEqual((bird["category"], bird["kind"]), ("park", "wildlife_sanctuary"))
        self.assertEqual(bird["image_author"], "Timothy A. Gonsalves")
        # Brindavan Gardens: two ways, one place.
        self.assertEqual(sum(1 for r in self.rows.values() if r["name"] == "Brindavan Gardens"), 1)

    def test_rows_fit_the_rpc(self):
        allowed = {"id", "name", "name_en", "lat", "lng", "category", "kind", "wikidata", "wikipedia",
                   "sitelinks", "importance", "description", "image_url", "image_page_url",
                   "image_author", "image_license", "image_license_url", "country_code", "osm_version"}
        for r in self.rows.values():
            self.assertLessEqual(set(r), allowed)
            self.assertRegex(r["id"], r"^osm:[nwr][1-9][0-9]*$")
            self.assertIn(r["category"], oi.CATEGORIES)
            self.assertTrue(0 <= r["importance"] <= 1)
            if "image_url" in r:
                self.assertTrue(r.get("image_author") or r["image_license"] in ("CC0", "Public domain"))

    def test_batches_of_50(self):
        calls = []

        def handler(netloc, params):
            calls.append((netloc, params))
            if netloc == "www.wikidata.org":
                return 200, {}, {"entities": {q: {"id": q, "missing": ""} for q in params["ids"].split("|")}}
            return 200, {}, {"query": {"pages": {}}}
        feats = [feature(f"osm:n{i}", f"P{i}", 10, 10, wikidata=f"Q{i}") for i in range(1, 121)]
        oi.enrich_features(ctx_with(handler), feats)
        sizes = [len(p["ids"].split("|")) for n, p in calls if n == "www.wikidata.org"]
        self.assertEqual(sizes, [50, 50, 20])
        self.assertTrue(all(p["maxlag"] == "5" for n, p in calls))

    def test_name_en_from_wikidata_label(self):
        def handler(netloc, params):
            if netloc == "www.wikidata.org":
                return 200, {}, {"entities": {"Q1": {
                    "id": "Q1", "labels": {"en": {"value": "Chamundeshwari Temple"}},
                    "descriptions": {"en": {"value": "Hindu temple in Karnataka, India"}},
                    "sitelinks": {"enwiki": {"title": "Chamundeshwari Temple"}},
                    "claims": {"P625": [{"rank": "normal", "mainsnak": {"snaktype": "value", "datavalue": {
                        "value": {"latitude": 12.27, "longitude": 76.67, "globe": "http://www.wikidata.org/entity/Q2"}}}}]}}}}
            return 200, {}, {"query": {"pages": {}}}
        rows = oi.enrich_features(ctx_with(handler), [
            feature("osm:r1", "ಶ್ರೀ ಚಾಮುಂಡೇಶ್ವರಿ ದೇವಸ್ಥಾನ", 12.2725, 76.6707, "temple", "temple", wikidata="Q1"),
            feature("osm:r2", "Chamundeshwari Temple", 12.2725, 76.6707, "temple", "temple", wikidata="Q1"),
            feature("osm:r3", "Far away", 30.0, 76.6707, "temple", "temple", wikidata="Q1")])
        by = {r["id"]: r for r in rows}
        self.assertEqual(by["osm:r1"]["name"], "ಶ್ರೀ ಚಾಮುಂಡೇಶ್ವರಿ ದೇವಸ್ಥಾನ")
        self.assertEqual(by["osm:r1"]["name_en"], "Chamundeshwari Temple")
        self.assertEqual(by["osm:r1"]["description"], "Hindu temple in Karnataka, India")
        self.assertNotIn("name_en", by["osm:r2"])  # same as name
        self.assertNotIn("name_en", by["osm:r3"])  # item is 2000 km away: not this place
        self.assertEqual(by["osm:r3"]["sitelinks"], 0)

    def test_maxlag_waits_then_relaxes(self):
        seen = []

        def handler(netloc, params):
            seen.append(params["maxlag"])
            if len(seen) <= 7:
                return 200, {"retry-after": "3"}, {"error": {"code": "maxlag", "info": "lagged"}}
            return 200, {}, {"entities": {}}
        slept = []
        ctx = oi.Ctx(FakeHttp(handler), FakeCache(), sleep=slept.append)
        oi.fetch_wikidata(ctx, ["Q1"])
        # Waits Retry-After each time; asks for 5 s more after every 3 refusals.
        self.assertEqual(seen, ["5", "5", "5", "10", "10", "10", "15", "15"])
        self.assertEqual(slept, [3.0] * 7)
        # The cache key ignores maxlag: the same request is served from cache.
        oi.fetch_wikidata(ctx, ["Q1"])
        self.assertEqual(len(seen), 8)

    def test_maxlag_gives_up_eventually(self):
        ctx = oi.Ctx(FakeHttp(lambda n, p: (200, {}, {"error": {"code": "maxlag"}})), FakeCache(),
                     sleep=lambda s: None)
        with self.assertRaises(oi.ServiceUnavailable):
            oi.fetch_wikidata(ctx, ["Q1"])
        self.assertEqual(ctx.maxlag, oi.MAXLAG_CAP)

    def test_cached_requests_not_repeated(self):
        feats = oi.features_from_elements(sample_elements(), "IN")
        n = len(self.ctx.http.calls)
        oi.enrich_features(self.ctx, feats)
        self.assertEqual(len(self.ctx.http.calls), n)


class Dedupe(unittest.TestCase):
    def test_same_name_close(self):
        out = oi.dedupe([feature("osm:w2", "Raya Gopura", 12.66, 76.65),
                         feature("osm:w1", "Raya  gopura!", 12.6605, 76.6503)])
        self.assertEqual([f["id"] for f in out], ["osm:w1"])

    def test_same_name_far_kept(self):
        out = oi.dedupe([feature("osm:n1", "Armoury House", 12.4203, 76.6886),
                         feature("osm:n2", "Armoury House", 12.4244, 76.6771)])
        self.assertEqual(len(out), 2)

    def test_same_wikidata_near_merged_far_kept(self):
        out = oi.dedupe([feature("osm:r5", "Sanctuary", 12.40, 76.65, "wildlife_sanctuary", "park", wikidata="Q9"),
                         feature("osm:n4", "Bird Sanctuary entrance", 12.4239, 76.6553, "attraction",
                                 wikidata="Q9", _poi=True),
                         feature("osm:n7", "Statue of the deity", 20.0, 80.0, "monument", wikidata="Q9")])
        ids = sorted(f["id"] for f in out)
        self.assertEqual(ids, ["osm:n4", "osm:n7"])
        merged = next(f for f in out if f["id"] == "osm:n4")
        self.assertEqual((merged["kind"], merged["category"]), ("wildlife_sanctuary", "park"))

    def test_merge_keeps_optional_values(self):
        out = oi.dedupe([feature("osm:n1", "Fort", 10, 10, "fort", wikidata="Q5"),
                         feature("osm:w2", "Fort", 10.0001, 10, "fort", commons_file="F.jpg", name_en="The Fort")])
        self.assertEqual(len(out), 1)
        self.assertEqual(out[0]["commons_file"], "F.jpg")
        self.assertEqual(out[0]["name_en"], "The Fort")

    def test_unicode_names(self):
        self.assertEqual(oi.norm_name("ＳＲＩ  Ranganatha-Temple"), "sri ranganatha temple")
        self.assertEqual(oi.norm_name("ಶ್ರೀ ರಂಗನಾಥ"), oi.norm_name(" ಶ್ರೀ  ರಂಗನಾಥ "))


class Tiles(unittest.TestCase):
    def test_india_grid(self):
        tiles = oi.grid(oi.KNOWN_BBOXES["IN"], 2.0)
        self.assertEqual(len(tiles), 16 * 15)
        s, w, n, e = oi.KNOWN_BBOXES["IN"]
        area = sum((tn - ts) * (te - tw) for ts, tw, tn, te in tiles)
        self.assertAlmostEqual(area, (n - s) * (e - w), places=6)
        for ts, tw, tn, te in tiles:
            self.assertTrue(s <= ts < tn <= n and w <= tw < te <= e)
            self.assertLessEqual(max(tn - ts, te - tw), 2.0 + 1e-9)
        for i, a in enumerate(tiles):  # no overlaps
            for b in tiles[i + 1:]:
                ov = max(0, min(a[2], b[2]) - max(a[0], b[0])) * max(0, min(a[3], b[3]) - max(a[1], b[1]))
                self.assertEqual(ov, 0)
        self.assertEqual(tiles[0], (6.5, 68.0, 8.5, 70.0))
        self.assertEqual(tiles[-1], (36.5, 96.0, 37.2, 97.5))

    def test_split4(self):
        t = (12.0, 76.3, 12.7, 77.0)
        kids = oi.split4(t)
        self.assertEqual(len(kids), 4)
        self.assertAlmostEqual(sum((k[2] - k[0]) * (k[3] - k[1]) for k in kids), 0.49, places=9)
        self.assertEqual({k[0] for k in kids} | {k[2] for k in kids}, {12.0, 12.35, 12.7})

    def test_plan_roots(self):
        roots, size = oi.plan_roots(oi.KNOWN_BBOXES["IN"], 2.0)
        self.assertEqual((len(roots), size), (240, 2.0))
        roots, size = oi.plan_roots((12.0, 76.3, 12.7, 77.0), 2.0)
        self.assertEqual((roots, size), ([(12.0, 76.3, 12.7, 77.0)], 2.0))
        # A country with overseas land / across the antimeridian: coarse start.
        roots, size = oi.plan_roots((-21.4, -180.0, 71.4, 180.0), 0.5)
        self.assertLessEqual(len(roots), oi.COARSE_ROOT_TILES)
        self.assertGreater(size, 0.5)
        self.assertEqual(math.log2(size / 0.5) % 1, 0)

    def test_density_hint(self):
        self.assertEqual(oi.initial_tile_deg("IN"), 2.0)
        self.assertEqual(oi.initial_tile_deg("LU"), 0.5)
        self.assertEqual(oi.initial_tile_deg("FR"), 0.5)
        self.assertEqual(oi.initial_tile_deg("ES"), 1.0)

    def test_adaptive_split_on_timeout(self):
        pts = [(10.0 + i * 0.37 % 4, 70.0 + (i * 0.73) % 4) for i in range(200)]
        pts = [(round(a, 4), round(b, 4)) for a, b in pts]

        def handler(netloc, params):
            s, w, n, e = bbox_of_query(params["data"])
            if max(n - s, e - w) > 1.0:
                return 200, {}, {"elements": [{"type": "node", "id": 1}],
                                 "remark": 'runtime error: Query timed out in "query" at line 3 after 181 seconds.'}
            els = [{"type": "node", "id": i + 1, "lat": a, "lon": b, "tags": {"name": f"P{i}", "tourism": "museum"}}
                   for i, (a, b) in enumerate(pts) if s <= a <= n and w <= b <= e]
            return 200, {}, {"elements": els}
        ctx = ctx_with(handler)
        with contextlib.redirect_stderr(io.StringIO()):
            els = oi.harvest_elements(ctx, "IN", (10.0, 70.0, 14.0, 74.0), 2.0)
        self.assertEqual(sorted(k[1] for k in els), list(range(1, 201)))  # all, once, none partial
        calls = len(ctx.http.calls)
        self.assertEqual(calls, 4 + 16)  # four 2° tiles time out, sixteen 1° tiles answer
        self.assertEqual(sum(1 for (ns, _k) in ctx.cache.d if ns == "split"), 4)
        with contextlib.redirect_stderr(io.StringIO()):
            again = oi.harvest_elements(ctx, "IN", (10.0, 70.0, 14.0, 74.0), 2.0)
        self.assertEqual(len(ctx.http.calls), calls)  # resumed entirely from the cache
        self.assertEqual(set(again), set(els))

    def test_too_heavy_at_min_size_stops(self):
        def handler(netloc, params):
            return 200, {}, {"elements": [], "remark": "runtime error: Query run out of memory using about 2048 MB of RAM."}
        with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(oi.ServiceUnavailable):
            oi.harvest_elements(ctx_with(handler), "LU", (49.4, 5.7, 49.5, 5.8), 0.1)

    def test_sprawling_bbox_probes_coarse_tiles(self):
        # "Country" = a 1°x1° island at 10..11N 20..21E inside a huge bbox.
        def inside(s, w, n, e):
            return s < 11 and n > 10 and w < 21 and e > 20
        probes, queries = [], []

        def handler(netloc, params):
            q = params["data"]
            if 'node["place"]' in q:
                m = re.search(r"\(area\.c\)\(([-\d.]+),([-\d.]+),([-\d.]+),([-\d.]+)\)", q)
                b = tuple(float(x) for x in m.groups())
                probes.append(b)
                return 200, {}, {"elements": [{"type": "node", "id": 1}] if inside(*b) else []}
            b = bbox_of_query(q)
            queries.append(b)
            els = [{"type": "node", "id": 7, "lat": 10.5, "lon": 20.5, "tags": {"name": "Fort", "historic": "fort"}}] \
                if b[0] <= 10.5 <= b[2] and b[1] <= 20.5 <= b[3] else []
            return 200, {}, {"elements": els}
        with contextlib.redirect_stderr(io.StringIO()):
            els = oi.harvest_elements(ctx_with(handler), "XX", (-60.0, -180.0, 80.0, 180.0), 1.0)
        self.assertEqual(list(els), [("node", 7)])
        self.assertLess(len(queries), 10)           # only around the island
        self.assertLess(len(probes), 200)
        self.assertTrue(all(max(b[2] - b[0], b[3] - b[1]) <= 1.0 + 1e-9 for b in queries))


class OverpassErrors(unittest.TestCase):
    def test_busy_server_retried_on_next_endpoint(self):
        answers = [(429, {}, "Too Many Requests"), (504, {}, "Gateway Timeout"),
                   (200, {}, {"elements": [], "remark": "runtime error: open64: 0 Success /osm3s Dispatcher_Client::request_read_and_idx::timeout. The server is probably too busy to handle your request."}),
                   (200, {}, "<html>error</html>"),
                   (200, {}, {"elements": [{"type": "node", "id": 1}]})]
        hosts = []

        def handler(netloc, params):
            hosts.append(netloc)
            return answers.pop(0)
        ctx = ctx_with(handler)
        with contextlib.redirect_stderr(io.StringIO()):
            doc = oi.overpass_call(ctx, "q", 180)
        self.assertEqual(doc["elements"], [{"type": "node", "id": 1}])
        self.assertEqual(len(hosts), 5)
        self.assertGreater(len(set(hosts)), 1)

    def test_hanging_endpoint_is_transient_and_skipped(self):
        hosts = []

        def handler(netloc, params):
            hosts.append(netloc)
            if netloc == "overpass-api.de":
                raise TimeoutError("timed out")
            return 200, {}, {"elements": []}
        ctx = ctx_with(handler)
        oi.overpass_call(ctx, "q1", 180)   # hangs on the first endpoint, answered by the next
        oi.overpass_call(ctx, "q2", 180)
        ctx.endpoint_i = 0                  # even when rotation comes back to it...
        oi.overpass_call(ctx, "q3", 180)
        self.assertEqual(hosts.count("overpass-api.de"), 1)  # ...it is skipped while cooling down
        self.assertEqual(len(hosts), 4)

    def test_bad_query_is_fatal(self):
        with self.assertRaises(oi.ToolError):
            oi.overpass_call(ctx_with(lambda n, p: (400, {}, "parse error")), "q", 180)

    def test_gives_up_after_retries(self):
        ctx = ctx_with(lambda n, p: (503, {}, "busy"), max_retries=2)
        with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(oi.ServiceUnavailable):
            oi.overpass_call(ctx, "q", 180)


class Misc(unittest.TestCase):
    def test_user_agent(self):
        self.assertEqual(oi.user_agent("osm-poi-import/1.0", None), "osm-poi-import/1.0")
        self.assertEqual(oi.user_agent("x/1", " me@example.org "), "x/1 (contact: me@example.org)")
        self.assertNotRegex(oi.DEFAULT_USER_AGENT, r"(?i)travelino")

    def test_wikipedia_urls(self):
        self.assertEqual(oi.wikipedia_from_tag("kn:ಮೈಸೂರು ಅರಮನೆ"),
                         "https://kn.wikipedia.org/wiki/%E0%B2%AE%E0%B3%88%E0%B2%B8%E0%B3%82%E0%B2%B0%E0%B3%81_%E0%B2%85%E0%B2%B0%E0%B2%AE%E0%B2%A8%E0%B3%86")
        self.assertEqual(oi.wikipedia_from_tag("simple:Taj Mahal"), "https://simple.wikipedia.org/wiki/Taj_Mahal")
        for bad in ("Mysore Palace", "javascript:alert(1)x", "", None, "en:"):
            if bad == "javascript:alert(1)x":
                self.assertTrue(oi.wikipedia_from_tag(bad).startswith("https://javascript.wikipedia.org/"))
            else:
                self.assertIsNone(oi.wikipedia_from_tag(bad), bad)

    def test_commons_file_from_tags(self):
        f = oi.commons_file_from_tags
        self.assertEqual(f({"wikimedia_commons": "File:A_b.jpg"}), "A b.jpg")
        self.assertIsNone(f({"wikimedia_commons": "Category:Mysore Palace"}))
        self.assertEqual(f({"image": "https://commons.wikimedia.org/wiki/File:Foo%20bar.JPG"}), "Foo bar.JPG")
        self.assertEqual(f({"image": "https://upload.wikimedia.org/wikipedia/commons/thumb/a/ab/Foo.jpg/800px-Foo.jpg"}),
                         "Foo.jpg")
        self.assertIsNone(f({"image": "https://flickr.com/photos/1.jpg"}))

    def test_parse_countries(self):
        self.assertEqual(oi.parse_countries("IN, fr;us india"), ["IN", "FR", "US"])
        with tempfile.TemporaryDirectory() as d:
            p = Path(d) / "c.txt"
            p.write_text("# users first\nIN\nNP, LK\n\nfr # France\n")
            self.assertEqual(oi.parse_countries(f"@{p}"), ["IN", "NP", "LK", "FR"])
        for bad in ("IND", "1N", ""):
            with self.assertRaises(oi.ToolError):
                oi.parse_countries(bad)

    def test_bbox(self):
        self.assertEqual(oi.parse_bbox("12.0,76.3,12.7,77.0"), (12.0, 76.3, 12.7, 77.0))
        for bad in ("12,76", "13,76,12,77", "0,-181,1,1", "a,b,c,d"):
            with self.assertRaises(oi.ToolError):
                oi.parse_bbox(bad)

    def test_jsonl_roundtrip(self):
        with tempfile.TemporaryDirectory() as d:
            p = Path(d) / "IN.harvest.osm.jsonl"
            oi.write_jsonl(p, {"country": "IN", "bbox": None}, [{"id": "osm:n1", "name": "ಅ"}])
            self.assertEqual(oi.read_jsonl(p), ({"country": "IN", "bbox": None}, [{"id": "osm:n1", "name": "ಅ"}]))


class Upload(unittest.TestCase):
    KEY = "eyJhbGciOiJIUzI1NiJ9.service-role-secret.sig"

    def test_env_file(self):
        with tempfile.TemporaryDirectory() as d:
            p = Path(d) / ".env"
            p.write_text("# c\nSUPABASE_URL=https://abcdefghijklmnopqrst.supabase.co\nX='q v' \n"
                         "export Y=\"z\"\nZ=1 # note\n")
            env = oi.read_env_file(p)
            self.assertEqual(env, {"SUPABASE_URL": "https://abcdefghijklmnopqrst.supabase.co",
                                   "X": "q v", "Y": "z", "Z": "1"})

    def test_headers(self):
        self.assertEqual(oi.rpc_headers(self.KEY)["Authorization"], "Bearer " + self.KEY)
        self.assertNotIn("Authorization", oi.rpc_headers("sb_secret_abc"))
        self.assertEqual(oi.rpc_headers("sb_secret_abc")["apikey"], "sb_secret_abc")

    def test_key_from_cli_never_printed(self):
        class Res:
            returncode = 0
            stdout = json.dumps([{"name": "anon", "api_key": "eyJanon"},
                                 {"name": "service_role", "api_key": self.KEY}])
        seen = {}

        def run(cmd, **kw):
            seen["cmd"] = cmd
            return Res()
        out, err = io.StringIO(), io.StringIO()
        saved = oi.os.environ.pop("SUPABASE_SERVICE_ROLE_KEY", None)
        try:
            with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
                key = oi.service_role_key("https://abcdefghijklmnopqrst.supabase.co", run=run)
        finally:
            if saved is not None:
                oi.os.environ["SUPABASE_SERVICE_ROLE_KEY"] = saved
        self.assertEqual(key, self.KEY)
        self.assertEqual(seen["cmd"][:3], ["supabase", "projects", "api-keys"])
        self.assertIn("abcdefghijklmnopqrst", seen["cmd"])
        self.assertEqual(out.getvalue() + err.getvalue(), "")

    def test_rpc_error_hides_key(self):
        import urllib.error

        def opener(req, timeout):
            raise urllib.error.HTTPError(req.full_url, 400, "Bad", {},
                                         io.BytesIO(b'{"code":"22023","message":"invalid run id"}'))
        with self.assertRaises(oi.ToolError) as cm:
            oi.rpc_call("https://x.supabase.co", self.KEY, "osm_places_upsert", {"p_rows": []}, opener=opener)
        self.assertIn("invalid run id", str(cm.exception))
        self.assertNotIn(self.KEY, str(cm.exception))

    def test_batches_resume_and_finish(self):
        with tempfile.TemporaryDirectory() as d:
            p = Path(d) / "IN.enriched.osm.jsonl"
            rows = [{"id": f"osm:n{i}", "name": f"P{i}", "lat": 12, "lng": 76, "category": "temple",
                     "country_code": "IN"} for i in range(1, 1201)]
            oi.write_jsonl(p, {"country": "IN", "bbox": [12.0, 76.3, 12.7, 77.0]}, rows)
            calls = []
            fail = {"on": 2}

            def rpc(url, key, fn, payload):
                calls.append((fn, payload))
                if fn == "osm_places_upsert" and len(calls) == fail["on"]:
                    raise oi.ServiceUnavailable("down")
                return len(payload["p_rows"]) - 1 if fn == "osm_places_upsert" else 3
            out = []
            with self.assertRaises(oi.ServiceUnavailable):
                oi.upload_file("u", "k", p, "2026-11", Path(d) / "st", rpc=rpc, out=out.append)
            fail["on"] = -1
            res = oi.upload_file("u", "k", p, "2026-11", Path(d) / "st", rpc=rpc, out=out.append)
            ups = [len(pl["p_rows"]) for fn, pl in calls if fn == "osm_places_upsert"]
            self.assertEqual(ups, [500, 500, 500, 200])  # batch 2 failed once and was resent; batch 1 not
            fin = [pl for fn, pl in calls if fn == "osm_places_finish_run"]
            self.assertEqual(fin, [{"p_run": "2026-11", "p_country_code": "IN", "p_min_lat": 12.0,
                                    "p_min_lng": 76.3, "p_max_lat": 12.7, "p_max_lng": 77.0}])
            self.assertEqual(res, {"country": "IN", "rows": 1200, "written": 1197, "deleted": 3})
            self.assertIn("IN: 1200 rows sent, 1197 written, 3 rejected, 3 old rows removed", out[-1])


if __name__ == "__main__":
    unittest.main()
