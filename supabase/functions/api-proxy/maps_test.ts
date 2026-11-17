import { assert, assertEquals, assertStringIncludes } from "@std/assert";
import { countLocations, detailFieldAllowed } from "./routes/maps.ts";
import { errorBody, harness, jsonOk, MAPS_KEY } from "./testing.ts";

/** PlaceFields presets in lib/core/services/places_service.dart. */
const PLACE_FIELDS = {
  photos: "place_id,name,photos",
  location: "place_id,name,formatted_address,geometry",
  basic: "place_id,name,formatted_address,geometry,photos,types,url",
  withHours: "place_id,name,formatted_address,geometry,photos,types,url,opening_hours",
  reviews: "place_id,name,reviews",
  full: "place_id,name,formatted_address,geometry,rating,user_ratings_total," +
    "reviews,photos,opening_hours,types,price_level,website,formatted_phone_number,url",
  teaserDestination: "place_id,geometry,address_components",
};

async function expect400(res: Response, includes?: string) {
  assertEquals(res.status, 400);
  const err = await errorBody(res);
  assertEquals(err.reason, "bad_request");
  assertEquals(err.status, "INVALID_ARGUMENT");
  if (includes) assertStringIncludes(String(err.message), includes);
}

// --- key handling ------------------------------------------------------------

Deno.test("maps: client key is stripped, the server key is injected once", async () => {
  const h = harness({ upstream: () => jsonOk({ status: "OK", results: [{ name: "Louvre" }] }) });
  const res = await h.request(
    "/maps/place/nearbysearch/json?location=48.85,2.35&radius=5000&type=museum" +
      "&key=CLIENT-KEY&client=gme-x&signature=sig",
  );
  assertEquals(res.status, 200);
  assertEquals(res.headers.get("cache-control"), "no-store");
  assertEquals(await res.json(), { status: "OK", results: [{ name: "Louvre" }] });

  assertEquals(h.calls.length, 1);
  const url = h.calls[0].url;
  assertEquals(
    url.origin + url.pathname,
    "https://maps.googleapis.com/maps/api/place/nearbysearch/json",
  );
  assertEquals(url.searchParams.getAll("key"), [MAPS_KEY]);
  assertEquals(url.searchParams.get("location"), "48.85,2.35");
  assertEquals(url.searchParams.get("radius"), "5000");
  assertEquals(url.searchParams.get("type"), "museum");
  assertEquals(url.searchParams.has("client"), false);
  assertEquals(url.searchParams.has("signature"), false);
  assert(!url.toString().includes("CLIENT-KEY"));
  // The user's credentials never go to Google.
  assertEquals(h.calls[0].headers.has("authorization"), false);
  assertEquals(h.calls[0].headers.has("apikey"), false);
});

Deno.test("maps: key params are stripped case-insensitively", async () => {
  const h = harness();
  const res = await h.request("/maps/geocode/json?latlng=1,2&KEY=a&Key=b");
  assertEquals(res.status, 200);
  await res.body?.cancel();
  assertEquals(h.calls[0].url.searchParams.getAll("key"), [MAPS_KEY]);
  assertEquals(h.calls[0].url.searchParams.has("KEY"), false);
  assertEquals(h.calls[0].url.searchParams.has("Key"), false);
});

Deno.test("maps: Google's body and Maps status pass through unchanged", async () => {
  const body = { status: "ZERO_RESULTS", results: [], html_attributions: [] };
  const h = harness({ upstream: () => jsonOk(body) });
  const res = await h.request("/maps/geocode/json?latlng=0,0");
  assertEquals(res.status, 200);
  assertEquals(res.headers.get("content-type"), "application/json; charset=UTF-8");
  assertEquals(await res.json(), body);
});

Deno.test("maps: a repeated parameter is refused before any charge", async () => {
  const h = harness();
  await expect400(
    await h.request(
      "/maps/place/details/json?place_id=abc&fields=place_id&FIELDS=reviews",
    ),
    "more than once",
  );
  assertEquals(h.quota.calls.length, 0);
});

// --- Place Details field allowlist ---------------------------------------------

Deno.test("details: every PlaceFields preset and the teaser fields are allowed", async () => {
  const h = harness();
  for (const [name, fields] of Object.entries(PLACE_FIELDS)) {
    const res = await h.request(
      `/maps/place/details/json?place_id=ChIJ123&fields=${encodeURIComponent(fields)}`,
    );
    assertEquals(res.status, 200, name);
    await res.body?.cancel();
  }
  assertEquals(h.calls.length, Object.keys(PLACE_FIELDS).length);
  assertEquals(h.calls.at(-1)!.url.searchParams.get("fields"), PLACE_FIELDS.teaserDestination);
  assertEquals(h.quota.net("places_details"), Object.keys(PLACE_FIELDS).length);
});

Deno.test("details: fields outside the allowlist -> 400, nothing charged", async () => {
  const h = harness();
  for (
    const fields of [
      "place_id,editorial_summary",
      "place_id,serves_beer",
      "*",
      "place_id,curbside_pickup",
      "reviewsX",
    ]
  ) {
    await expect400(
      await h.request(`/maps/place/details/json?place_id=abc&fields=${encodeURIComponent(fields)}`),
      "not allowed",
    );
  }
  assertEquals(h.calls.length, 0);
  assertEquals(h.quota.calls.length, 0);
});

Deno.test("details: fields and place_id are required", async () => {
  const h = harness();
  await expect400(await h.request("/maps/place/details/json?place_id=abc"), "fields");
  await expect400(await h.request("/maps/place/details/json?place_id=abc&fields=,"), "fields");
  await expect400(await h.request("/maps/place/details/json?fields=place_id"), "place_id");
});

Deno.test("details: sub-fields of allowed fields pass; spacing is normalised", async () => {
  assert(detailFieldAllowed("geometry/location"));
  assert(detailFieldAllowed("opening_hours/open_now"));
  assert(!detailFieldAllowed("editorial_summary/overview"));
  assert(!detailFieldAllowed("/geometry"));
  const h = harness();
  const res = await h.request(
    "/maps/place/details/json?place_id=abc&fields=" +
      encodeURIComponent(" place_id , geometry/location "),
  );
  assertEquals(res.status, 200);
  await res.body?.cancel();
  assertEquals(h.calls[0].url.searchParams.get("fields"), "place_id,geometry/location");
});

// --- nearby / autocomplete / geocode -------------------------------------------

Deno.test("nearby: location or pagetoken required; radius capped at 50 km", async () => {
  const h = harness();
  await expect400(await h.request("/maps/place/nearbysearch/json?radius=100"), "location");
  await expect400(
    await h.request("/maps/place/nearbysearch/json?location=1,2&radius=50001"),
    "radius",
  );
  await expect400(await h.request("/maps/place/nearbysearch/json?location=1,2&radius=abc"));
  await expect400(await h.request("/maps/place/nearbysearch/json?location=1,2&radius=0"));
  for (
    const q of ["location=1,2&radius=50000", "location=1,2&radius=5000.0", "pagetoken=tok"]
  ) {
    const res = await h.request(`/maps/place/nearbysearch/json?${q}`);
    assertEquals(res.status, 200, q);
    await res.body?.cancel();
  }
  assertEquals(h.calls.length, 3);
});

Deno.test("autocomplete: input required and at most 200 chars", async () => {
  const h = harness();
  await expect400(await h.request("/maps/place/autocomplete/json?input=%20"), "input");
  await expect400(
    await h.request(`/maps/place/autocomplete/json?input=${"a".repeat(201)}`),
    "200",
  );
  const res = await h.request(
    `/maps/place/autocomplete/json?input=${
      "a".repeat(200)
    }&sessiontoken=s1&location=1,2&radius=500000`,
  );
  assertEquals(res.status, 200);
  await res.body?.cancel();
  assertEquals(h.calls[0].url.searchParams.get("sessiontoken"), "s1");
});

Deno.test("geocode: latlng or address required", async () => {
  const h = harness();
  await expect400(await h.request("/maps/geocode/json?result_type=country"), "latlng");
  for (const q of ["latlng=1,2&result_type=country", "address=Paris"]) {
    const res = await h.request(`/maps/geocode/json?${q}`);
    assertEquals(res.status, 200);
    await res.body?.cancel();
  }
});

// --- Directions / Distance Matrix caps -----------------------------------------

function points(n: number): string {
  return Array.from({ length: n }, (_, i) => `${i}.5,${i}.25`).join("|");
}

Deno.test("directions: at most 25 waypoints (optimize:true is not a waypoint)", async () => {
  const h = harness();
  const ok = await h.request(
    `/maps/directions/json?origin=1,2&destination=3,4&waypoints=${
      encodeURIComponent(`optimize:true|${points(25)}`)
    }`,
  );
  assertEquals(ok.status, 200);
  await ok.body?.cancel();
  await expect400(
    await h.request(
      `/maps/directions/json?origin=1,2&destination=3,4&waypoints=${
        encodeURIComponent(points(26))
      }`,
    ),
    "25 waypoints",
  );
  await expect400(
    await h.request(
      `/maps/directions/json?origin=1,2&destination=3,4&waypoints=${
        encodeURIComponent("enc:abc:")
      }`,
    ),
    "Encoded",
  );
  await expect400(await h.request("/maps/directions/json?origin=1,2"), "destination");
  assertEquals(h.calls.length, 1);
  assertEquals(h.quota.net("directions"), 1);
});

Deno.test("directions / matrix: live-traffic parameters are rejected", async () => {
  const h = harness();
  for (
    const path of [
      "/maps/directions/json?origin=1,2&destination=3,4&departure_time=now",
      "/maps/directions/json?origin=1,2&destination=3,4&traffic_model=pessimistic",
      "/maps/directions/json?origin=1,2&destination=3,4&DEPARTURE_TIME=now",
      "/maps/distancematrix/json?origins=1,2&destinations=3,4&departure_time=now",
      "/maps/distancematrix/json?origins=1,2&destinations=3,4&traffic_model=best_guess",
    ]
  ) {
    await expect400(await h.request(path), "traffic");
  }
  assertEquals(h.calls.length, 0);
  assertEquals(h.quota.calls.length, 0);
});

Deno.test("distance matrix: units = origins x destinations, capped at 100 elements", async () => {
  const h = harness();
  const ok = await h.request(
    `/maps/distancematrix/json?origins=1,2&destinations=${
      encodeURIComponent(points(25))
    }&mode=driving&units=metric`,
  );
  assertEquals(ok.status, 200);
  await ok.body?.cancel();
  assertEquals(h.quota.calls.at(-1)!.units, 25);
  assertEquals(h.quota.net("distance_matrix"), 25);

  const ok2 = await h.request(
    `/maps/distancematrix/json?origins=${encodeURIComponent(points(4))}&destinations=${
      encodeURIComponent(points(25))
    }`,
  );
  assertEquals(ok2.status, 200);
  await ok2.body?.cancel();
  assertEquals(h.quota.calls.at(-1)!.units, 100);

  await expect400(
    await h.request(
      `/maps/distancematrix/json?origins=${encodeURIComponent(points(5))}&destinations=${
        encodeURIComponent(points(21))
      }`,
    ),
    "100",
  );
  await expect400(
    await h.request(
      `/maps/distancematrix/json?origins=1,2&destinations=${encodeURIComponent(points(26))}`,
    ),
    "25",
  );
  await expect400(
    await h.request("/maps/distancematrix/json?origins=enc:abc:&destinations=1,2"),
    "Encoded",
  );
  await expect400(await h.request("/maps/distancematrix/json?origins=1,2"), "required");
  assertEquals(h.calls.length, 2);
});

Deno.test("countLocations", () => {
  assertEquals(countLocations("a|b|c"), 3);
  assertEquals(countLocations("optimize:true|a|b", { allowOptimize: true }), 2);
  assertEquals(countLocations("optimize:true|a|b"), 3);
  assertEquals(countLocations("a||b|"), 2);
  assertEquals(countLocations(""), 0);
  assertEquals(countLocations("a|via:enc:xyz:"), null);
});

// --- Place Photo ----------------------------------------------------------------

Deno.test("photo: Google's 302 becomes {url}; width forced to 800; manual redirect", async () => {
  const target = "https://lh3.googleusercontent.com/places/abc=s1600-w800";
  const h = harness({
    upstream: () => new Response(null, { status: 302, headers: { location: target } }),
  });
  const res = await h.request(
    "/maps/place/photo?maxwidth=1600&maxheight=1600&photo_reference=REF123&key=CLIENT",
  );
  assertEquals(res.status, 200);
  assertEquals(res.headers.get("cache-control"), "no-store");
  assertEquals(await res.json(), { url: target });

  const call = h.calls[0];
  assertEquals(call.redirect, "manual");
  assertEquals(
    call.url.origin + call.url.pathname,
    "https://maps.googleapis.com/maps/api/place/photo",
  );
  assertEquals(
    [...call.url.searchParams.keys()].sort(),
    ["key", "maxwidth", "photo_reference"],
  );
  assertEquals(call.url.searchParams.get("maxwidth"), "800");
  assertEquals(call.url.searchParams.get("photo_reference"), "REF123");
  assertEquals(call.url.searchParams.get("key"), MAPS_KEY);
  assertEquals(h.quota.net("place_photo"), 1);
});

Deno.test("photo: legacy photoreference param is accepted", async () => {
  const h = harness({
    upstream: () =>
      new Response(null, {
        status: 302,
        headers: { location: "https://lh3.googleusercontent.com/x" },
      }),
  });
  const res = await h.request("/maps/place/photo?photoreference=OLD");
  assertEquals(res.status, 200);
  await res.body?.cancel();
  assertEquals(h.calls[0].url.searchParams.get("photo_reference"), "OLD");
});

Deno.test("photo: no redirect -> Google's status with an error body", async () => {
  const h = harness({
    upstream: () => new Response("<html>forbidden</html>", { status: 403 }),
  });
  const res = await h.request("/maps/place/photo?photo_reference=REF");
  assertEquals(res.status, 403);
  const err = await errorBody(res);
  assertEquals(err.code, 403);
  assertEquals(err.reason, "upstream_error");
  assertEquals(h.quota.net("place_photo"), 1);
});

Deno.test("photo: upstream 5xx refunds; missing reference -> 400", async () => {
  const h = harness({ upstream: () => new Response("oops", { status: 500 }) });
  const res = await h.request("/maps/place/photo?photo_reference=REF");
  assertEquals(res.status, 500);
  await res.body?.cancel();
  assertEquals(h.quota.calls.map((c) => c.units), [1, -1]);
  await expect400(await h.request("/maps/place/photo?maxwidth=800"), "photo_reference");
});

Deno.test("photo: a redirect that would leak the key is refused", async () => {
  const h = harness({
    upstream: () =>
      new Response(null, {
        status: 302,
        headers: { location: `https://evil.example/?k=${MAPS_KEY}` },
      }),
  });
  const res = await h.request("/maps/place/photo?photo_reference=REF");
  assertEquals(res.status, 502);
  const text = await res.text();
  assert(!text.includes(MAPS_KEY));
});
