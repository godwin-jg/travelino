import {
  badRequest,
  discardBody,
  errorResponse,
  fetchWithTimeout,
  jsonResponse,
  NO_STORE,
  notConfigured,
  notFound,
  upstreamError,
} from "../http.ts";
import { charge, refund, refundAfterFetchError } from "../quota.ts";
import type { Bucket, Ctx } from "../types.ts";

export const MAPS_BASE = "https://maps.googleapis.com/maps/api";
const MAPS_TIMEOUT_MS = 15_000;

/** The one width every Place Photo is requested at (PlacePhotoUrls.canonicalWidth). */
export const PHOTO_MAX_WIDTH = "800";

/**
 * Place Details fields a client may ask for: the union of the PlaceFields presets in
 * lib/core/services/places_service.dart, plus address_components (teaser destination
 * lookups) and reviews (landmark Q&A). Anything else is rejected so a modified client
 * can't request costlier data. A sub-field (`geometry/location`) is allowed when its
 * top-level field is.
 */
export const ALLOWED_DETAIL_FIELDS: ReadonlySet<string> = new Set([
  "place_id",
  "name",
  "formatted_address",
  "geometry",
  "photos",
  "types",
  "url",
  "opening_hours",
  "rating",
  "user_ratings_total",
  "reviews",
  "price_level",
  "website",
  "formatted_phone_number",
  "address_components",
]);

export const MAX_RADIUS_M = 50_000;
export const MAX_AUTOCOMPLETE_INPUT = 200;
export const MAX_WAYPOINTS = 25;
export const MAX_MATRIX_ELEMENTS = 100;
/** Google's own per-side Distance Matrix limit. */
export const MAX_MATRIX_SIDE = 25;
const MAX_PHOTO_REFERENCE = 2048;

/** Never forwarded: the server adds its own key; premium-plan credentials don't apply. */
const STRIPPED_PARAMS = new Set(["key", "client", "signature"]);

/** Request-time traffic data bills every element / route at the Advanced rate. */
const TRAFFIC_PARAMS = ["departure_time", "traffic_model"];

type Validated = { units: number; params: URLSearchParams };

interface MapsRoute {
  upstreamPath: string;
  bucket: Bucket;
  validate(params: URLSearchParams): Validated | Response;
  /** Place Photo: answer with the redirect target instead of following it. */
  photo?: boolean;
}

function hasTraffic(params: URLSearchParams): boolean {
  for (const name of params.keys()) {
    if (TRAFFIC_PARAMS.includes(name.toLowerCase())) return true;
  }
  return false;
}

const trafficRejected = () =>
  badRequest("Live-traffic options (departure_time, traffic_model) are not supported.");

/**
 * Counts the `|`-separated locations in a Directions/Distance Matrix value. Encoded
 * polylines (`enc:...:`) can hold any number of points, so they are refused (null).
 */
export function countLocations(
  value: string,
  opts: { allowOptimize?: boolean } = {},
): number | null {
  let items = value.split("|").map((s) => s.trim()).filter((s) => s.length > 0);
  if (opts.allowOptimize && items.length > 0 && /^optimize:(true|false)$/i.test(items[0])) {
    items = items.slice(1);
  }
  for (const item of items) {
    if (/^(via:)?enc:/i.test(item)) return null;
  }
  return items.length;
}

export function detailFieldAllowed(field: string): boolean {
  if (ALLOWED_DETAIL_FIELDS.has(field)) return true;
  const slash = field.indexOf("/");
  return slash > 0 && ALLOWED_DETAIL_FIELDS.has(field.slice(0, slash));
}

const present = (params: URLSearchParams, name: string) => (params.get(name) ?? "").trim() !== "";

const MAPS_ROUTES = new Map<string, MapsRoute>([
  ["/maps/place/nearbysearch/json", {
    upstreamPath: "/place/nearbysearch/json",
    bucket: "places_nearby",
    validate(params) {
      if (!present(params, "location") && !present(params, "pagetoken")) {
        return badRequest("location or pagetoken is required.");
      }
      const radius = params.get("radius");
      if (radius !== null) {
        const r = Number(radius);
        if (radius.trim() === "" || !Number.isFinite(r) || r <= 0 || r > MAX_RADIUS_M) {
          return badRequest(`radius must be between 1 and ${MAX_RADIUS_M} meters.`);
        }
      }
      return { units: 1, params };
    },
  }],
  ["/maps/place/details/json", {
    upstreamPath: "/place/details/json",
    bucket: "places_details",
    validate(params) {
      if (!present(params, "place_id")) return badRequest("place_id is required.");
      const fields = (params.get("fields") ?? "").split(",").map((f) => f.trim()).filter((f) =>
        f.length > 0
      );
      if (fields.length === 0) return badRequest("fields is required.");
      for (const field of fields) {
        if (!detailFieldAllowed(field)) {
          return badRequest(`Place field not allowed: ${field.slice(0, 64)}.`);
        }
      }
      params.set("fields", fields.join(","));
      return { units: 1, params };
    },
  }],
  ["/maps/place/autocomplete/json", {
    upstreamPath: "/place/autocomplete/json",
    bucket: "places_autocomplete",
    validate(params) {
      const input = params.get("input") ?? "";
      if (input.trim() === "") return badRequest("input is required.");
      if (input.length > MAX_AUTOCOMPLETE_INPUT) {
        return badRequest(`input must be at most ${MAX_AUTOCOMPLETE_INPUT} characters.`);
      }
      return { units: 1, params };
    },
  }],
  ["/maps/place/photo", {
    upstreamPath: "/place/photo",
    bucket: "place_photo",
    photo: true,
    validate(params) {
      const ref = (params.get("photo_reference") ?? params.get("photoreference") ?? "").trim();
      if (ref === "") return badRequest("photo_reference is required.");
      if (ref.length > MAX_PHOTO_REFERENCE) return badRequest("photo_reference is too long.");
      // Only the reference and the canonical width go upstream.
      return {
        units: 1,
        params: new URLSearchParams({ maxwidth: PHOTO_MAX_WIDTH, photo_reference: ref }),
      };
    },
  }],
  ["/maps/directions/json", {
    upstreamPath: "/directions/json",
    bucket: "directions",
    validate(params) {
      if (hasTraffic(params)) return trafficRejected();
      if (!present(params, "origin") || !present(params, "destination")) {
        return badRequest("origin and destination are required.");
      }
      const waypoints = params.get("waypoints");
      if (waypoints !== null) {
        const n = countLocations(waypoints, { allowOptimize: true });
        if (n === null) return badRequest("Encoded polyline waypoints are not supported.");
        if (n > MAX_WAYPOINTS) return badRequest(`At most ${MAX_WAYPOINTS} waypoints are allowed.`);
      }
      return { units: 1, params };
    },
  }],
  ["/maps/distancematrix/json", {
    upstreamPath: "/distancematrix/json",
    bucket: "distance_matrix",
    validate(params) {
      if (hasTraffic(params)) return trafficRejected();
      const origins = countLocations(params.get("origins") ?? "");
      const destinations = countLocations(params.get("destinations") ?? "");
      if (origins === null || destinations === null) {
        return badRequest("Encoded polyline locations are not supported.");
      }
      if (origins === 0 || destinations === 0) {
        return badRequest("origins and destinations are required.");
      }
      if (origins > MAX_MATRIX_SIDE || destinations > MAX_MATRIX_SIDE) {
        return badRequest(
          `At most ${MAX_MATRIX_SIDE} origins and ${MAX_MATRIX_SIDE} destinations.`,
        );
      }
      const elements = origins * destinations;
      if (elements > MAX_MATRIX_ELEMENTS) {
        return badRequest(`At most ${MAX_MATRIX_ELEMENTS} origin-destination pairs per request.`);
      }
      return { units: elements, params };
    },
  }],
  ["/maps/geocode/json", {
    upstreamPath: "/geocode/json",
    bucket: "geocode",
    validate(params) {
      if (!present(params, "latlng") && !present(params, "address")) {
        return badRequest("latlng or address is required.");
      }
      return { units: 1, params };
    },
  }],
]);

/**
 * The client's query minus any key/credential params. A repeated parameter is
 * refused so validation and Google can't disagree about which value counts.
 */
function clientParams(url: URL): URLSearchParams | Response {
  const out = new URLSearchParams();
  const seen = new Set<string>();
  for (const [name, value] of url.searchParams) {
    const lower = name.toLowerCase();
    if (STRIPPED_PARAMS.has(lower)) continue;
    if (seen.has(lower)) return badRequest(`Parameter given more than once: ${name.slice(0, 64)}.`);
    seen.add(lower);
    out.append(name, value);
  }
  return out;
}

function upstreamHeaders(req: Request): Record<string, string> {
  const headers: Record<string, string> = { accept: "application/json" };
  const lang = req.headers.get("accept-language");
  if (lang) headers["accept-language"] = lang;
  return headers;
}

/** Google's response, unchanged apart from removing any echo of the server key. */
async function passThrough(res: Response, key: string): Promise<Response> {
  const text = await res.text();
  return new Response(text.includes(key) ? text.replaceAll(key, "[redacted]") : text, {
    status: res.status,
    headers: {
      "content-type": res.headers.get("content-type") ?? "application/json; charset=utf-8",
      "cache-control": NO_STORE,
    },
  });
}

async function photoResponse(
  ctx: Ctx,
  res: Response,
  key: string,
  units: number,
): Promise<Response> {
  await discardBody(res);
  if (res.status >= 300 && res.status < 400) {
    const location = res.headers.get("location") ?? "";
    if (!/^https:\/\//i.test(location) || location.includes(key)) return upstreamError();
    return jsonResponse(200, { url: location });
  }
  if (res.status >= 500) await refund(ctx, "place_photo", units);
  const status = res.status >= 400 ? res.status : 502;
  return errorResponse(status, "upstream_error", "This photo isn't available.");
}

/** Handles /maps/* routes; null when [path] is not one. */
export async function handleMaps(ctx: Ctx, path: string): Promise<Response | null> {
  const route = MAPS_ROUTES.get(path);
  if (!route) return null;
  ctx.route = path.slice(1).replace(/\/json$/, "");
  ctx.bucket = route.bucket;
  if (ctx.req.method !== "GET") return notFound();

  const params = clientParams(ctx.url);
  if (params instanceof Response) return params;
  const checked = route.validate(params);
  if (checked instanceof Response) return checked;

  const key = ctx.deps.env.get("GOOGLE_MAPS_API_KEY")?.trim();
  if (!key) return notConfigured();

  const denied = await charge(ctx, route.bucket, checked.units);
  if (denied) return denied;

  const upstream = new URL(MAPS_BASE + route.upstreamPath);
  for (const [name, value] of checked.params) upstream.searchParams.append(name, value);
  upstream.searchParams.set("key", key);

  let res: Response;
  try {
    res = await fetchWithTimeout(ctx.deps, upstream.toString(), {
      method: "GET",
      headers: upstreamHeaders(ctx.req),
      redirect: route.photo ? "manual" : "follow",
    }, MAPS_TIMEOUT_MS);
  } catch (e) {
    // A timeout stays charged: Google may have served (and billed) the request.
    await refundAfterFetchError(ctx, route.bucket, checked.units, e);
    return upstreamError();
  }

  if (route.photo) return await photoResponse(ctx, res, key, checked.units);
  if (res.status >= 500) await refund(ctx, route.bucket, checked.units);
  try {
    return await passThrough(res, key);
  } catch {
    // The connection dropped mid-body.
    return upstreamError();
  }
}
