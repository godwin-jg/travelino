// tool/seed_plan_templates.dart
//
// Generates AI itineraries for the curated destinations below and writes
// upsert SQL into a NEW migration file.
//
// Usage:
//   dart run tool/seed_plan_templates.dart --out=supabase/migrations/NNN_reseed_plan_templates.sql
//   dart run tool/seed_plan_templates.dart --dry-run  (prints prompts, no API calls)
//
// Use --out rather than redirecting stdout: `dart run` itself may print to
// stdout (e.g. "Running build hooks..."), which would corrupt the SQL file.
// Without --out the SQL goes to stdout.
//
// Re-seeding is safe on a live database: each destination is upserted by a
// stable dedup_key ('seed:<hub slug>'), so users' ratings, saves, reviews and
// adopted-trip links on existing seed rows survive. Seed rows no longer in the
// list are retired (status 'draft', i.e. hidden), never deleted; a retired row
// that comes back into the list is re-published. 'flagged'/'rejected' are
// moderator decisions and are never changed by a reseed.
//
// Requires GEMINI_API_KEY in the environment or in .env.direct (not in .env,
// which is bundled into the app).

// ignore_for_file: avoid_print

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:google_generative_ai/google_generative_ai.dart';

// ─────────────────────────────────────────────────────────────
// Data model
// ─────────────────────────────────────────────────────────────

class _Place {
  const _Place(this.name, this.lat, this.lng, this.category);
  final String name;
  final double lat, lng;
  final String category;
}

class _Destination {
  const _Destination({
    required this.title,
    required this.summary,
    required this.hubName,
    required this.hubLat,
    required this.hubLng,
    required this.region,
    required this.startName,
    required this.startLat,
    required this.startLng,
    required this.endName,
    required this.endLat,
    required this.endLng,
    required this.durationDays,
    required this.distanceKm,
    required this.drivingMinutes,
    required this.currency,
    required this.currencySymbol,
    required this.tags,
    required this.places,
    this.sortOrder = 50,
  });

  final String title, summary;
  final String hubName;
  final double hubLat, hubLng;
  final String region;
  final String startName;
  final double startLat, startLng;
  final String endName;
  final double endLat, endLng;
  final int durationDays;
  final double distanceKm;
  final double drivingMinutes;
  final String currency;
  final String currencySymbol;
  final List<String> tags;
  final List<_Place> places;
  final int sortOrder;

  // Same rule as the app (GeminiService): a city break starts and ends in the
  // same place.
  bool get isSingleDestination => startName == endName;
}

// ─────────────────────────────────────────────────────────────
// Curated India destinations
// ─────────────────────────────────────────────────────────────

// Worldwide single-destination "explore this city" plans. Each plan is anchored
// to one city (start == end == hub) with a cluster of its iconic places. These
// scale globally and seed the proximity-ranked fallback / "popular" tier; the
// dynamic teaser layer generates ideas for any other city on demand.
const _destinations = <_Destination>[
  _Destination(
    title: 'Classic Paris: City of Light',
    summary: 'Iconic boulevards, world-class art, and Seine-side romance — the essential Paris in a few unforgettable days.',
    hubName: 'Paris',
    hubLat: 48.8566, hubLng: 2.3522,
    region: 'France',
    startName: 'Paris', startLat: 48.8566, startLng: 2.3522,
    endName: 'Paris', endLat: 48.8566, endLng: 2.3522,
    durationDays: 3, distanceKm: 35, drivingMinutes: 0,
    currency: 'EUR', currencySymbol: '€',
    tags: ['romance', 'art', 'culture', 'food'],
    sortOrder: 100,
    places: [
      _Place('Eiffel Tower', 48.8584, 2.2945, 'tourist_attraction'),
      _Place('Louvre Museum', 48.8606, 2.3376, 'museum'),
      _Place('Notre-Dame Cathedral', 48.8530, 2.3499, 'place_of_worship'),
      _Place('Arc de Triomphe', 48.8738, 2.2950, 'tourist_attraction'),
      _Place('Montmartre & Sacré-Cœur', 48.8867, 2.3431, 'tourist_attraction'),
      _Place("Musée d'Orsay", 48.8600, 2.3266, 'museum'),
    ],
  ),
  _Destination(
    title: 'Tokyo: Tradition Meets Future',
    summary: 'Neon crossings, ancient shrines, and the best food on earth — three days through the many faces of Tokyo.',
    hubName: 'Tokyo',
    hubLat: 35.6762, hubLng: 139.6503,
    region: 'Japan',
    startName: 'Tokyo', startLat: 35.6762, startLng: 139.6503,
    endName: 'Tokyo', endLat: 35.6762, endLng: 139.6503,
    durationDays: 3, distanceKm: 50, drivingMinutes: 0,
    currency: 'JPY', currencySymbol: '¥',
    tags: ['culture', 'food', 'modern', 'shopping'],
    sortOrder: 98,
    places: [
      _Place('Senso-ji Temple', 35.7148, 139.7967, 'place_of_worship'),
      _Place('Shibuya Crossing', 35.6595, 139.7004, 'tourist_attraction'),
      _Place('Tokyo Skytree', 35.7101, 139.8107, 'tourist_attraction'),
      _Place('Meiji Shrine', 35.6764, 139.6993, 'place_of_worship'),
      _Place('Tsukiji Outer Market', 35.6654, 139.7707, 'tourist_attraction'),
      _Place('Ueno Park', 35.7148, 139.7731, 'park'),
    ],
  ),
  _Destination(
    title: 'Rome: The Eternal City',
    summary: 'Walk through 2,000 years of history — gladiator arenas, Renaissance art, and the world\'s best gelato around every corner.',
    hubName: 'Rome',
    hubLat: 41.9028, hubLng: 12.4964,
    region: 'Italy',
    startName: 'Rome', startLat: 41.9028, startLng: 12.4964,
    endName: 'Rome', endLat: 41.9028, endLng: 12.4964,
    durationDays: 3, distanceKm: 30, drivingMinutes: 0,
    currency: 'EUR', currencySymbol: '€',
    tags: ['history', 'heritage', 'art', 'food'],
    sortOrder: 96,
    places: [
      _Place('Colosseum', 41.8902, 12.4922, 'tourist_attraction'),
      _Place('Vatican Museums', 41.9065, 12.4536, 'museum'),
      _Place('Trevi Fountain', 41.9009, 12.4833, 'tourist_attraction'),
      _Place('Pantheon', 41.8986, 12.4769, 'tourist_attraction'),
      _Place('Roman Forum', 41.8925, 12.4853, 'tourist_attraction'),
      _Place("St. Peter's Basilica", 41.9022, 12.4539, 'place_of_worship'),
    ],
  ),
  _Destination(
    title: 'London: Crown & Culture',
    summary: 'Royal palaces, world-changing museums, and historic riverside landmarks — the best of London across three days.',
    hubName: 'London',
    hubLat: 51.5074, hubLng: -0.1278,
    region: 'United Kingdom',
    startName: 'London', startLat: 51.5074, startLng: -0.1278,
    endName: 'London', endLat: 51.5074, endLng: -0.1278,
    durationDays: 3, distanceKm: 45, drivingMinutes: 0,
    currency: 'GBP', currencySymbol: '£',
    tags: ['history', 'royal', 'culture', 'museums'],
    sortOrder: 94,
    places: [
      _Place('Tower of London', 51.5081, -0.0759, 'tourist_attraction'),
      _Place('British Museum', 51.5194, -0.1270, 'museum'),
      _Place('Buckingham Palace', 51.5014, -0.1419, 'tourist_attraction'),
      _Place('London Eye', 51.5033, -0.1196, 'tourist_attraction'),
      _Place('Westminster Abbey', 51.4994, -0.1273, 'place_of_worship'),
      _Place('Tower Bridge', 51.5055, -0.0754, 'tourist_attraction'),
    ],
  ),
  _Destination(
    title: 'New York City: The Big Apple',
    summary: 'Skyline icons, Central Park strolls, and Broadway lights — three electric days in the city that never sleeps.',
    hubName: 'New York City',
    hubLat: 40.7128, hubLng: -74.0060,
    region: 'United States',
    startName: 'New York City', startLat: 40.7128, startLng: -74.0060,
    endName: 'New York City', endLat: 40.7128, endLng: -74.0060,
    durationDays: 3, distanceKm: 40, drivingMinutes: 0,
    currency: 'USD', currencySymbol: r'$',
    tags: ['urban', 'iconic', 'culture', 'shopping'],
    sortOrder: 92,
    places: [
      _Place('Statue of Liberty', 40.6892, -74.0445, 'tourist_attraction'),
      _Place('Central Park', 40.7829, -73.9654, 'park'),
      _Place('Times Square', 40.7580, -73.9855, 'tourist_attraction'),
      _Place('Empire State Building', 40.7484, -73.9857, 'tourist_attraction'),
      _Place('Metropolitan Museum of Art', 40.7794, -73.9632, 'museum'),
      _Place('Brooklyn Bridge', 40.7061, -73.9969, 'tourist_attraction'),
    ],
  ),
  _Destination(
    title: 'Bali: Island of the Gods',
    summary: 'Cliff-top temples, emerald rice terraces, and volcanic sunrises — four days through Bali\'s sacred and scenic heart.',
    hubName: 'Bali',
    hubLat: -8.6705, hubLng: 115.2126,
    region: 'Indonesia',
    startName: 'Bali', startLat: -8.6705, startLng: 115.2126,
    endName: 'Bali', endLat: -8.6705, endLng: 115.2126,
    durationDays: 4, distanceKm: 90, drivingMinutes: 0,
    currency: 'IDR', currencySymbol: 'Rp',
    tags: ['beaches', 'temples', 'nature', 'wellness'],
    sortOrder: 90,
    places: [
      _Place('Tanah Lot Temple', -8.6212, 115.0868, 'place_of_worship'),
      _Place('Uluwatu Temple', -8.8291, 115.0849, 'place_of_worship'),
      _Place('Tegallalang Rice Terraces', -8.4312, 115.2799, 'tourist_attraction'),
      _Place('Sacred Monkey Forest, Ubud', -8.5188, 115.2587, 'tourist_attraction'),
      _Place('Kuta Beach', -8.7184, 115.1686, 'tourist_attraction'),
      _Place('Mount Batur', -8.2422, 115.3753, 'natural_feature'),
    ],
  ),
  _Destination(
    title: 'Dubai: Desert Skyline',
    summary: 'Record-breaking towers, golden souks, and desert dunes — two dazzling days in the city of superlatives.',
    hubName: 'Dubai',
    hubLat: 25.2048, hubLng: 55.2708,
    region: 'United Arab Emirates',
    startName: 'Dubai', startLat: 25.2048, startLng: 55.2708,
    endName: 'Dubai', endLat: 25.2048, endLng: 55.2708,
    durationDays: 2, distanceKm: 60, drivingMinutes: 0,
    currency: 'AED', currencySymbol: 'د.إ',
    tags: ['luxury', 'modern', 'shopping', 'desert'],
    sortOrder: 88,
    places: [
      _Place('Burj Khalifa', 25.1972, 55.2744, 'tourist_attraction'),
      _Place('The Dubai Mall', 25.1985, 55.2796, 'tourist_attraction'),
      _Place('Palm Jumeirah', 25.1124, 55.1390, 'tourist_attraction'),
      _Place('Dubai Marina', 25.0805, 55.1403, 'tourist_attraction'),
      _Place('Burj Al Arab', 25.1412, 55.1853, 'tourist_attraction'),
      _Place('Gold Souk', 25.2697, 55.2967, 'tourist_attraction'),
    ],
  ),
  _Destination(
    title: 'Bangkok: City of Angels',
    summary: 'Glittering temples, floating markets, and legendary street food — two vibrant days through Thailand\'s capital.',
    hubName: 'Bangkok',
    hubLat: 13.7563, hubLng: 100.5018,
    region: 'Thailand',
    startName: 'Bangkok', startLat: 13.7563, startLng: 100.5018,
    endName: 'Bangkok', endLat: 13.7563, endLng: 100.5018,
    durationDays: 2, distanceKm: 40, drivingMinutes: 0,
    currency: 'THB', currencySymbol: '฿',
    tags: ['temples', 'street-food', 'markets', 'culture'],
    sortOrder: 86,
    places: [
      _Place('Grand Palace', 13.7500, 100.4914, 'tourist_attraction'),
      _Place('Wat Pho', 13.7465, 100.4927, 'place_of_worship'),
      _Place('Wat Arun', 13.7437, 100.4889, 'place_of_worship'),
      _Place('Chatuchak Weekend Market', 13.7999, 100.5503, 'tourist_attraction'),
      _Place('Wat Phra Kaew', 13.7515, 100.4925, 'place_of_worship'),
      _Place('Khao San Road', 13.7589, 100.4977, 'tourist_attraction'),
    ],
  ),
  _Destination(
    title: 'Singapore: Garden City',
    summary: 'Futuristic gardens, a waterfront skyline, and a melting pot of cuisines — two polished days in the Lion City.',
    hubName: 'Singapore',
    hubLat: 1.3521, hubLng: 103.8198,
    region: 'Singapore',
    startName: 'Singapore', startLat: 1.3521, startLng: 103.8198,
    endName: 'Singapore', endLat: 1.3521, endLng: 103.8198,
    durationDays: 2, distanceKm: 35, drivingMinutes: 0,
    currency: 'SGD', currencySymbol: r'S$',
    tags: ['modern', 'gardens', 'food', 'family'],
    sortOrder: 84,
    places: [
      _Place('Marina Bay Sands', 1.2834, 103.8607, 'tourist_attraction'),
      _Place('Gardens by the Bay', 1.2816, 103.8636, 'park'),
      _Place('Merlion Park', 1.2868, 103.8545, 'tourist_attraction'),
      _Place('Sentosa Island', 1.2494, 103.8303, 'tourist_attraction'),
      _Place('Singapore Botanic Gardens', 1.3138, 103.8159, 'park'),
      _Place('Chinatown', 1.2812, 103.8443, 'tourist_attraction'),
    ],
  ),
  _Destination(
    title: 'Jaipur: The Pink City',
    summary: 'Amber forts, palace courtyards, and bazaar colour — two regal days through the gateway to Rajasthan.',
    hubName: 'Jaipur',
    hubLat: 26.9124, hubLng: 75.7873,
    region: 'India',
    startName: 'Jaipur', startLat: 26.9124, startLng: 75.7873,
    endName: 'Jaipur', endLat: 26.9124, endLng: 75.7873,
    durationDays: 2, distanceKm: 30, drivingMinutes: 0,
    currency: 'INR', currencySymbol: '₹',
    tags: ['heritage', 'forts', 'culture', 'shopping'],
    sortOrder: 82,
    places: [
      _Place('Amber Fort', 26.9855, 75.8513, 'tourist_attraction'),
      _Place('Hawa Mahal', 26.9239, 75.8267, 'tourist_attraction'),
      _Place('City Palace', 26.9258, 75.8237, 'tourist_attraction'),
      _Place('Jantar Mantar', 26.9247, 75.8246, 'tourist_attraction'),
      _Place('Nahargarh Fort', 26.9374, 75.8154, 'tourist_attraction'),
      _Place('Jal Mahal', 26.9536, 75.8463, 'tourist_attraction'),
    ],
  ),
];

// ─────────────────────────────────────────────────────────────
// Prompt builder (mirrors app's _buildRoadTripPrompt / _buildSingleDestinationPrompt)
// ─────────────────────────────────────────────────────────────

String _buildPrompt(_Destination d) {
  final placeCount = d.places.length;
  final isDayTrip = d.durationDays == 1;

  final buf = StringBuffer();

  if (d.isSingleDestination) {
    buf.writeln('You are an elite city-break planner with deep local knowledge. Create a detailed, optimized timeline for exploring this destination.');
  } else {
    buf.writeln('You are an elite road-trip planner with deep local knowledge of routes worldwide. Create a detailed, optimized timeline for this trip.');
  }
  buf.writeln();

  buf.writeln('CURRENCY: All monetary values MUST be in ${d.currency} (${d.currencySymbol}). Use local price levels typical for ${d.endName}.');
  buf.writeln();
  buf.writeln('CRITICAL RULES:');
  buf.writeln('1. Include EVERY selected place below as an "attraction" or "viewpoint" event. Do NOT skip any.');
  if (d.isSingleDestination) {
    buf.writeln('2. This is a single-destination trip (city break). Group places logically by neighborhood or proximity each day.');
  } else {
    buf.writeln('2. You MUST include a "drive" event between EVERY distinct location to account for travel time, unless walking distance.');
  }
  buf.writeln('3. Do NOT add extra "attraction", "viewpoint", "hidden_gem", or "photo_op" stops beyond the $placeCount selected places. You MAY label a selected place as "hidden_gem" or "photo_op".');
  buf.writeln('4. You MAY only add "meal", "fuel", "rest_break", "depart", "arrive", and "snack" events to fill the schedule.');
  if (d.isSingleDestination) {
    buf.writeln('5. Estimate realistic travel times within the destination, accounting for local traffic.');
    buf.writeln('6. Start the day around 08:00-09:00, finish exploring around 20:00-22:00.');
  } else {
    buf.writeln('5. Visit places in GEOGRAPHIC ORDER along the route. No backtracking.');
    buf.writeln('6. Start early (05:30-07:00), no driving after 22:00. Estimate realistic Indian highway driving times.');
  }
  buf.writeln('7. FUEL: No vehicle info — set fuel_cost_estimate to null, no fuel events.');
  if (isDayTrip) {
    buf.writeln('8. DAY TRIP: No hotel/stay events.');
  } else {
    buf.writeln('8. MULTI-DAY: ${d.durationDays} days. Add hotel events at the end of each day (Day 1, Day 2, etc.).');
  }
  buf.writeln('9. SCHEDULE AWARENESS: Note any known operating hours restrictions in subtitle or tip.');
  buf.writeln('10. VIBE: ${d.tags.join(", ")}');
  buf.writeln('11. BUDGET_BREAKDOWN: Calculate and output a breakdown: food (meal events), entry_fees (attraction events), tolls, fuel (null). Total = sum.');
  buf.writeln('PROS_CONS: Output "pros_cons" with "pros" (3-4 advantages) and "cons" (2-3 challenges) specific to this route.');
  buf.writeln('WARNINGS: Provide 2-3 specific, actionable safety/timing warnings. Do NOT leave empty.');
  buf.writeln('PRO_TIPS: Provide 3-5 practical pro_tips (best views, local food, what to carry, etc.).');
  buf.writeln();

  if (!d.isSingleDestination) {
    buf.writeln('Route: ${d.startName} to ${d.endName} | ${d.distanceKm.round()} km | ${d.drivingMinutes.round()} min driving');
    buf.writeln('Start: ${d.startName}');
    buf.writeln('End: ${d.endName}');
  } else {
    buf.writeln('Destination: ${d.endName}');
    buf.writeln('Duration: ${d.durationDays} days');
  }

  buf.writeln();
  buf.writeln('Selected places (name|lat|lng|category):');
  for (final p in d.places) {
    buf.writeln('${p.name}|${p.lat}|${p.lng}|${p.category}');
  }

  buf.writeln();
  buf.writeln('IMPORTANT: Provide a rich, detailed timeline. Include "photo_op", "hidden_gem", and "snack" events ONLY IF relevant to the selected places or necessary for logistics. Keep subtitles and tips concise but engaging.');
  buf.writeln('Respond ONLY with valid JSON, no markdown fences.');
  buf.writeln(
    'JSON schema: {"route_label":"string","route_summary":"string","total_distance_km":0,"total_driving_hours":0,"total_trip_hours":0,"fuel_cost_estimate":null,"total_cost_estimate":0,"recommended_days":1,"timeline":[{"day":1,"time":"HH:MM","end_time":"HH:MM","title":"string","subtitle":"string","type":"depart|drive|breakfast|lunch|dinner|snack|fuel|rest_break|attraction|viewpoint|hidden_gem|photo_op|hotel|arrive","duration_minutes":0,"distance_km":null,"cost_estimate":null,"lat":null,"lng":null,"road_info":null,"tip":null,"is_hidden_gem":false}],"budget_breakdown":{"fuel":null,"food":0,"entry_fees":0,"tolls":0,"total":0},"pros_cons":{"pros":["str"],"cons":["str"]},"warnings":["str"],"pro_tips":["str"]}',
  );

  return buf.toString();
}

// ─────────────────────────────────────────────────────────────
// Plan normalization (mirrors AIRepository._normalizePlan)
// ─────────────────────────────────────────────────────────────

Map<String, dynamic> _normalizePlan(Map<String, dynamic> raw) {
  final rawTimeline = raw['timeline'] as List<dynamic>? ?? const [];
  final timeline = rawTimeline
      .whereType<Map>()
      .map((e) => Map<String, dynamic>.from(e))
      .toList();

  final rawBudget = raw['budget_breakdown'];
  final budget = rawBudget is Map ? Map<String, dynamic>.from(rawBudget) : <String, dynamic>{};

  final fuelCostEst = _asNum(raw['fuel_cost_estimate']);
  var fuel = _asNum(budget['fuel']) ?? fuelCostEst;
  var food = _asNum(budget['food']) ?? 0;
  var entryFees = _asNum(budget['entry_fees']) ?? 0;
  var tolls = _asNum(budget['tolls']) ?? 0;
  var total = _asNum(budget['total']) ?? 0;

  if (food == 0 && entryFees == 0 && total <= (fuel ?? 0)) {
    num calcFood = 0, calcEntryFees = 0;
    for (final event in timeline) {
      final cost = _asNum(event['cost_estimate']) ?? 0;
      if (cost > 0) {
        final type = event['type']?.toString();
        if (type == 'breakfast' || type == 'lunch' || type == 'dinner') {
          calcFood += cost;
        } else if (type == 'attraction' || type == 'viewpoint' || type == 'hidden_gem') {
          calcEntryFees += cost;
        }
      }
    }
    food = calcFood;
    entryFees = calcEntryFees;
    total = (fuel ?? 0) + food + entryFees + tolls;
  }

  return {
    'route_label': raw['route_label']?.toString() ?? '',
    'route_summary': raw['route_summary']?.toString() ?? '',
    'total_distance_km': _asNum(raw['total_distance_km']) ?? 0,
    'total_driving_hours': _asNum(raw['total_driving_hours']) ?? 0,
    'total_trip_hours': _asNum(raw['total_trip_hours']) ?? 0,
    'fuel_cost_estimate': fuelCostEst,
    'total_cost_estimate': _asNum(raw['total_cost_estimate']) ?? total,
    'recommended_days': _asNum(raw['recommended_days']) ?? 1,
    'timeline': timeline,
    'budget_breakdown': {'fuel': fuel, 'food': food, 'entry_fees': entryFees, 'tolls': tolls, 'total': total},
    'pros_cons': raw['pros_cons'] is Map ? Map<String, dynamic>.from(raw['pros_cons'] as Map) : null,
    'warnings': (raw['warnings'] as List<dynamic>?)?.map((e) => e.toString()).toList() ?? const <String>[],
    'pro_tips': (raw['pro_tips'] as List<dynamic>?)?.map((e) => e.toString()).toList() ?? const <String>[],
  };
}

num? _asNum(Object? value) {
  if (value == null) return null;
  if (value is num) return value;
  if (value is String) return num.tryParse(value);
  return null;
}

// ─────────────────────────────────────────────────────────────
// SQL helpers
// ─────────────────────────────────────────────────────────────

String _sqlStr(String? s) {
  if (s == null) return 'NULL';
  return "'${s.replaceAll("'", "''")}'";
}

String _sqlJsonb(Map<String, dynamic> map) {
  final json = jsonEncode(map).replaceAll("'", "''");
  return "'$json'::jsonb";
}

String _sqlStopsJsonb(List<_Place> places) {
  final stops = places
      .map((p) => {'name': p.name, 'lat': p.lat, 'lng': p.lng, 'category': p.category})
      .toList();
  final json = jsonEncode(stops).replaceAll("'", "''");
  return "'$json'::jsonb";
}

String _sqlTagsArray(List<String> tags) {
  final escaped = tags.map((t) => "'${t.replaceAll("'", "''")}'").join(', ');
  return 'ARRAY[$escaped]::text[]';
}

/// Stable natural key of a seeded plan. Must match the slug used by
/// migration 029 (lower-case, runs of non [a-z0-9] collapsed to '_').
String _seedKey(_Destination d) {
  final slug = d.hubName
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
      .replaceAll(RegExp(r'^_+|_+$'), '');
  return 'seed:$slug';
}

// ─────────────────────────────────────────────────────────────
// Cover image — fetch a real Places photo for the headline landmark
// ─────────────────────────────────────────────────────────────
// Uses the same legacy Places Photo endpoint the app uses at runtime. The URL
// is written WITHOUT the API key, exactly like PlacePhotoUrls.build in the
// app: plan_templates is readable by every user, and the app's image cache
// adds the current key at download time (so rotating the key never breaks a
// stored cover).

Future<String?> _fetchCoverImageUrl(_Destination d, String mapsKey) async {
  final query = Uri.encodeQueryComponent('${d.places.first.name}, ${d.hubName}');
  final searchUrl = Uri.parse(
    'https://maps.googleapis.com/maps/api/place/textsearch/json?query=$query&key=$mapsKey',
  );
  final client = HttpClient();
  try {
    final req = await client.getUrl(searchUrl);
    final resp = await req.close();
    final body = await resp.transform(utf8.decoder).join();
    final json = jsonDecode(body) as Map<String, dynamic>;
    final results = json['results'] as List<dynamic>?;
    if (results == null || results.isEmpty) return null;
    for (final r in results) {
      final photos = (r as Map<String, dynamic>)['photos'] as List<dynamic>?;
      if (photos != null && photos.isNotEmpty) {
        final ref = (photos.first as Map<String, dynamic>)['photo_reference'] as String?;
        if (ref != null && ref.isNotEmpty) {
          // Key-less; 1024 = PlacePhotoUrls.large.
          return Uri.https('maps.googleapis.com', '/maps/api/place/photo', {
            'maxwidth': '1024',
            'photo_reference': ref,
          }).toString();
        }
      }
    }
    return null;
  } catch (e) {
    stderr.writeln('[seed]   cover image fetch failed for ${d.title}: $e');
    return null;
  } finally {
    client.close();
  }
}

// ─────────────────────────────────────────────────────────────
// Entry point
// ─────────────────────────────────────────────────────────────

Future<void> main(List<String> args) async {
  const outFlag = '--out=';
  final outArg = args.firstWhere((a) => a.startsWith(outFlag), orElse: () => '');
  if (outArg.isEmpty) return _generate(args);

  // Route the SQL (everything print()ed) into the file; logs stay on stderr.
  final sink = File(outArg.substring(outFlag.length)).openWrite();
  try {
    await runZoned(
      () => _generate(args),
      zoneSpecification: ZoneSpecification(
        print: (self, parent, zone, line) => sink.writeln(line),
      ),
    );
  } finally {
    await sink.close();
  }
}

Future<void> _generate(List<String> args) async {
  final dryRun = args.contains('--dry-run');

  // Keys come from the environment, then `.env.direct` (git-ignored, never
  // bundled into the app). The app's `.env` is an app asset and must not hold
  // them any more; it is read last only so an old setup still works, with a
  // warning.
  final envMap = <String, String>{};
  void readEnvFile(String path) {
    final file = File(path);
    if (!file.existsSync()) return;
    for (final line in file.readAsLinesSync()) {
      final trimmed = line.trim();
      if (trimmed.isEmpty || trimmed.startsWith('#')) continue;
      final idx = trimmed.indexOf('=');
      if (idx < 0) continue;
      final name = trimmed.substring(0, idx).trim();
      final value = trimmed.substring(idx + 1).trim();
      if (value.isNotEmpty) envMap.putIfAbsent(name, () => value);
    }
  }

  for (final name in const ['GEMINI_API_KEY', 'GOOGLE_MAPS_API_KEY']) {
    final value = Platform.environment[name];
    if (value != null && value.isNotEmpty) envMap[name] = value;
  }
  readEnvFile('.env.direct');
  final before = Map.of(envMap);
  readEnvFile('.env');
  for (final name in const ['GEMINI_API_KEY', 'GOOGLE_MAPS_API_KEY']) {
    if (!before.containsKey(name) && envMap.containsKey(name)) {
      stderr.writeln('[seed] WARNING: $name was read from .env, which is bundled '
          'into the app. Move it to .env.direct and delete it from .env.');
    }
  }

  final apiKey = envMap['GEMINI_API_KEY'];
  if (apiKey == null || apiKey.isEmpty) {
    stderr.writeln('ERROR: GEMINI_API_KEY not set. Export it or put it in '
        '.env.direct (run from the project root).');
    exit(1);
  }

  final mapsKey = envMap['GOOGLE_MAPS_API_KEY'];
  if (mapsKey == null || mapsKey.isEmpty) {
    stderr.writeln('[seed] WARNING: GOOGLE_MAPS_API_KEY not found — cover images will be null.');
  }

  final seedKeys = _destinations.map(_seedKey).toList();
  if (seedKeys.toSet().length != seedKeys.length ||
      seedKeys.contains('seed:')) {
    stderr.writeln('ERROR: every destination needs a distinct, non-empty hubName '
        '(it is the upsert key): $seedKeys');
    exit(1);
  }

  stderr.writeln('[seed] Using GEMINI_API_KEY=${apiKey.substring(0, 8)}...');
  stderr.writeln('[seed] ${_destinations.length} destinations queued.');
  if (dryRun) stderr.writeln('[seed] DRY-RUN: printing prompts, skipping API calls.');

  GenerativeModel? model;
  if (!dryRun) {
    // gemini-2.5-flash: JSON mode, high throughput, low cost
    model = GenerativeModel(
      model: envMap['MODEL_PLAN'] ?? 'gemini-2.5-flash',
      apiKey: apiKey,
    );
  }

  // SQL file header
  print('-- =================================================================');
  print('-- Reseed curated plan templates');
  print('-- AI-generated single-destination itineraries for worldwide cities.');
  print('-- Generated by tool/seed_plan_templates.dart on ${DateTime.now().toUtc().toIso8601String()}');
  print('-- Review before committing.');
  print('--');
  print('-- Upserts by dedup_key, so existing seed rows keep their id and with');
  print("-- it users' ratings, saves, reviews and adopted-trip links. Never");
  print('-- DELETE seed rows: that cascades to all of the above.');
  print('-- =================================================================');
  print('');
  print('-- Retire (hide) curated rows that are no longer in the seed list.');
  print("-- 'draft' = retired by this tool; flagged/rejected rows are left to");
  print('-- moderators.');
  print('UPDATE public.plan_templates');
  print("   SET status = 'draft'");
  print(" WHERE source IN ('editorial', 'ai_generated')");
  print('   AND author_id IS NULL');
  print("   AND status = 'published'");
  print('   AND (dedup_key IS NULL');
  print("        OR (dedup_key LIKE 'seed:%'");
  print('            AND dedup_key NOT IN (${seedKeys.map(_sqlStr).join(', ')})));');
  print('');

  final random = Random();

  for (var i = 0; i < _destinations.length; i++) {
    final dest = _destinations[i];
    stderr.writeln('[seed] Processing ${i + 1}/${_destinations.length}: ${dest.title}');

    Map<String, dynamic> itinerary;

    if (dryRun) {
      stderr.writeln('--- PROMPT FOR: ${dest.title} ---');
      stderr.writeln(_buildPrompt(dest));
      stderr.writeln('---');
      itinerary = {
        'route_label': '${dest.startName} → ${dest.endName}',
        'route_summary': 'DRY RUN placeholder',
        'total_distance_km': dest.distanceKm,
        'total_driving_hours': dest.drivingMinutes / 60,
        'total_trip_hours': dest.durationDays * 12.0,
        'fuel_cost_estimate': null,
        'total_cost_estimate': 5000,
        'recommended_days': dest.durationDays,
        'timeline': [
          {'day': 1, 'time': '07:00', 'type': 'depart', 'title': 'Depart from ${dest.startName}', 'duration_minutes': 10, 'is_hidden_gem': false}
        ],
        'budget_breakdown': {'fuel': null, 'food': 2000, 'entry_fees': 1500, 'tolls': 200, 'total': 3700},
        'warnings': ['DRY RUN'],
        'pro_tips': ['DRY RUN'],
      };
    } else {
      final prompt = _buildPrompt(dest);
      Map<String, dynamic>? result;
      for (var attempt = 0; attempt < 5 && result == null; attempt++) {
        if (attempt > 0) {
          stderr.writeln('[seed] Retry $attempt for ${dest.title}...');
          await Future.delayed(Duration(seconds: 3 + attempt * 3));
        }
        try {
          final response = await model!.generateContent(
            [Content.text(prompt)],
            generationConfig: GenerationConfig(
              responseMimeType: 'application/json',
              maxOutputTokens: 8192,
              temperature: 0.7,
            ),
          );

          final text = response.text ?? '';
          if (text.isEmpty) {
            stderr.writeln('[seed] WARNING: empty response for ${dest.title}.');
            continue;
          }

          // Extract the JSON object robustly — find the outermost { ... }
          var cleaned = text.trim();
          final jsonStart = cleaned.indexOf('{');
          final jsonEnd = cleaned.lastIndexOf('}');
          if (jsonStart >= 0 && jsonEnd > jsonStart) {
            cleaned = cleaned.substring(jsonStart, jsonEnd + 1);
          }

          final decoded = jsonDecode(cleaned) as Map<String, dynamic>;
          result = _normalizePlan(decoded);
        } catch (e) {
          stderr.writeln('[seed] Attempt ${attempt + 1} failed for ${dest.title}: $e');
        }
      }
      if (result == null) {
        stderr.writeln('[seed] SKIPPING ${dest.title} after 3 attempts.');
        continue;
      }
      itinerary = result;

      // Rate-limit: 1-2s between calls to stay within quota
      if (i < _destinations.length - 1) {
        final delay = 1000 + random.nextInt(1000);
        stderr.writeln('[seed] Waiting ${delay}ms before next call...');
        await Future.delayed(Duration(milliseconds: delay));
      }
    }

    final timelineLen = (itinerary['timeline'] as List?)?.length ?? 0;
    stderr.writeln('[seed]   → $timelineLen timeline events');

    // Fetch a real cover photo for the headline landmark.
    String? coverUrl;
    if (!dryRun && mapsKey != null && mapsKey.isNotEmpty) {
      coverUrl = await _fetchCoverImageUrl(dest, mapsKey);
      stderr.writeln('[seed]   cover: ${coverUrl != null ? "OK" : "none"}');
    }

    // Build the INSERT statement
    final stopsJson = _sqlStopsJsonb(dest.places);

    print('-- ---------------------------------------------------------------');
    print('-- ${dest.title}');
    print('-- ---------------------------------------------------------------');
    print('INSERT INTO public.plan_templates (');
    print('  title, summary,');
    print('  hub_name, hub_lat, hub_lng, region,');
    print('  start_location_name, start_lat, start_lng,');
    print('  end_location_name, end_lat, end_lng,');
    print('  duration_days, distance_km, currency, tags, cover_image_url,');
    print('  ai_itinerary, stops, source, status, sort_order, dedup_key');
    print(') VALUES (');
    print('  ${_sqlStr(dest.title)}, ${_sqlStr(dest.summary)},');
    print('  ${_sqlStr(dest.hubName)}, ${dest.hubLat}, ${dest.hubLng}, ${_sqlStr(dest.region)},');
    print('  ${_sqlStr(dest.startName)}, ${dest.startLat}, ${dest.startLng},');
    print('  ${_sqlStr(dest.endName)}, ${dest.endLat}, ${dest.endLng},');
    print('  ${dest.durationDays}, ${dest.distanceKm}, ${_sqlStr(dest.currency)}, ${_sqlTagsArray(dest.tags)}, ${_sqlStr(coverUrl)},');
    print('  ${_sqlJsonb(itinerary)},');
    print('  $stopsJson,');
    print("  'ai_generated', 'published', ${dest.sortOrder}, ${_sqlStr(_seedKey(dest))}");
    print(')');
    // Content only: popularity counters, ratings and moderation history stay.
    print('ON CONFLICT (dedup_key) WHERE dedup_key IS NOT NULL DO UPDATE SET');
    print('  title = EXCLUDED.title, summary = EXCLUDED.summary,');
    print('  hub_name = EXCLUDED.hub_name, hub_lat = EXCLUDED.hub_lat, hub_lng = EXCLUDED.hub_lng, region = EXCLUDED.region,');
    print('  start_location_name = EXCLUDED.start_location_name, start_lat = EXCLUDED.start_lat, start_lng = EXCLUDED.start_lng,');
    print('  end_location_name = EXCLUDED.end_location_name, end_lat = EXCLUDED.end_lat, end_lng = EXCLUDED.end_lng,');
    print('  duration_days = EXCLUDED.duration_days, distance_km = EXCLUDED.distance_km, currency = EXCLUDED.currency, tags = EXCLUDED.tags,');
    print('  cover_image_url = COALESCE(EXCLUDED.cover_image_url, plan_templates.cover_image_url),');
    print('  ai_itinerary = EXCLUDED.ai_itinerary, stops = EXCLUDED.stops,');
    // Re-publishes live and tool-retired ('draft') rows; a row a moderator
    // flagged or rejected keeps that status.
    print("  source = EXCLUDED.source, sort_order = EXCLUDED.sort_order,");
    print("  status = CASE WHEN plan_templates.status IN ('flagged', 'rejected')");
    print("                THEN plan_templates.status ELSE 'published' END;");
    print('');
  }

  print('-- Verify');
  print("SELECT title, adoption_count, array_length(tags, 1) AS tag_count,");
  print("       jsonb_array_length(ai_itinerary->'timeline') AS timeline_events");
  print("FROM nearby_plan_templates(19.07, 72.87, 20);");
  print('');
  stderr.writeln('[seed] Done.');
}
