import 'package:travelino/core/utils/geo_utils.dart';

/// Privacy rules for anything copied into the shared, world-readable
/// `plan_templates` table (Share to Trending, auto-pilot promotion) or cloned
/// back out of it (adoption).
class PlanPrivacy {
  PlanPrivacy._();

  /// Labels the app gives a trip start taken from the device GPS instead of
  /// one picked from search.
  static const _gpsLabels = {'current location', 'my location'};
  static final _gpsLabelPattern =
      RegExp(r'\b(current|my) location\b', caseSensitive: false);

  /// Top-level itinerary keys that may be published. Everything else — the
  /// author's hand-written `custom_narrative`, or any private key added
  /// later — is dropped.
  static const _publicItineraryKeys = {
    'route_label',
    'route_summary',
    'total_distance_km',
    'total_driving_hours',
    'total_trip_hours',
    'fuel_cost_estimate',
    'total_cost_estimate',
    'recommended_days',
    'timeline',
    'budget_breakdown',
    'pros_cons',
    'warnings',
    'pro_tips',
    'stops', // legacy itinerary shape
  };

  /// Event fields that may be published. `place_id` is handled separately
  /// (see [_publicPlaceId]).
  static const _publicEventKeys = {
    'day',
    'time',
    'end_time',
    'title',
    'subtitle',
    'type',
    'duration_minutes',
    'distance_km',
    'cost_estimate',
    'lat',
    'lng',
    'road_info',
    'tip',
    'is_hidden_gem',
  };

  /// Prefix route discovery gives the author's own stops in place of a
  /// Google place_id (`existing_<stopId>`).
  static const _existingStopPrefix = 'existing_';

  /// What a Google place_id looks like (URL-safe base64). Anything else the
  /// model put in the field (free text, coordinates) is dropped.
  static final _placeIdPattern = RegExp(r'^[A-Za-z0-9_-]{1,512}$');

  /// Public places — these keep their coordinates even near the origin.
  static const _placeTypes = {
    'attraction',
    'viewpoint',
    'hidden_gem',
    'photo_op',
    'hotel',
  };

  /// Non-place events this close to a private origin lose their coordinates.
  static const double _originRadiusKm = 2;

  /// Starts closer than this to the destination are treated as the same
  /// place: the published start is simply the destination.
  static const double _sameAsEndKm = 5;

  /// Points this close to a position the app knows the user is at are
  /// treated as that position.
  static const double _userPositionKm = 3;

  /// Whether [name] is a GPS label (or empty) rather than a searched place.
  static bool isGpsLabel(String name) =>
      _gpsLabels.contains(name.trim().toLowerCase()) || name.trim().isEmpty;

  /// Rounds a coordinate to 0.1° (~11 km): city-level, never a street.
  static double coarse(double value) => (value * 10).round() / 10;

  /// Rounds a coordinate to a 0.05° (~5 km) grid point.
  static double grid(double value) =>
      double.parse(((value / 0.05).round() * 0.05).toStringAsFixed(2));

  /// Whether ([lat], [lng]) may be the user's own position rather than a
  /// geocoded place. Trips and teasers carry no reliable provenance, so this
  /// errs on the private side: a point on the ~1 km grid currentCityProvider
  /// rounds GPS fixes to (Explore's "Plan a day" builds start = end = that
  /// point; geocoded places carry full precision), or one within a few km of
  /// any of [userPositions] (positions the app already knows the user is
  /// at), counts. Gridding a city hub by mistake costs nothing.
  static bool mayBeUserPosition(
    double lat,
    double lng, {
    Iterable<({double lat, double lng})> userPositions = const [],
  }) =>
      (_onCentiGrid(lat) && _onCentiGrid(lng)) ||
      userPositions.any(
          (p) => haversineKm(p.lat, p.lng, lat, lng) <= _userPositionKm);

  /// Whether [value] has at most two decimals.
  static bool _onCentiGrid(double value) =>
      ((value * 100).round() / 100 - value).abs() < 1e-9;

  /// The destination (and hub) point to publish for a trip ending at
  /// ([endName], [endLat], [endLng]). A searched destination is a public
  /// place and is published as is; one that may be the user's own position
  /// (see [mayBeUserPosition], or [fromUserPosition] when the caller knows)
  /// is snapped to a ~5 km grid point.
  static ({double lat, double lng}) publicEnd({
    required String endName,
    required double endLat,
    required double endLng,
    bool fromUserPosition = false,
    Iterable<({double lat, double lng})> userPositions = const [],
  }) {
    final private = fromUserPosition ||
        isGpsLabel(endName) ||
        mayBeUserPosition(endLat, endLng, userPositions: userPositions);
    return private
        ? (lat: grid(endLat), lng: grid(endLng))
        : (lat: endLat, lng: endLng);
  }

  /// The start point to publish for a trip whose real start is
  /// ([startName], [startLat], [startLng]). The exact start is never
  /// published: a start near the destination collapses onto the published
  /// destination ([publicEnd], given the same [userPositions]), a GPS start
  /// is renamed to its city via [cityLookup], and coordinates are coarsened.
  static Future<({String name, double lat, double lng})> publicStart({
    required String startName,
    required double startLat,
    required double startLng,
    required String endName,
    required double endLat,
    required double endLng,
    required Future<String?> Function(double lat, double lng) cityLookup,
    Iterable<({double lat, double lng})> userPositions = const [],
  }) async {
    final endPoint = publicEnd(
      endName: endName,
      endLat: endLat,
      endLng: endLng,
      userPositions: userPositions,
    );
    final end = (name: endName, lat: endPoint.lat, lng: endPoint.lng);
    if (haversineKm(startLat, startLng, endLat, endLng) < _sameAsEndKm) {
      return end;
    }
    var name = startName.trim();
    if (isGpsLabel(name)) {
      String? city;
      try {
        city = await cityLookup(startLat, startLng);
      } catch (_) {
        city = null;
      }
      if (city == null || city.trim().isEmpty) return end;
      name = city.trim();
    }
    return (name: name, lat: coarse(startLat), lng: coarse(startLng));
  }

  /// Returns a publishable copy of [itinerary]: only public keys and event
  /// fields survive. When [privateOrigin] is given (the author's real start),
  /// the depart event — and any other non-place event at that origin — loses
  /// its coordinates, and in every published string (timeline text, route
  /// label/summary, tips, warnings, pros/cons) GPS labels are replaced by
  /// [publicStartName] and echoed coordinate pairs — the origin's at any
  /// precision — are removed.
  ///
  /// Events keep their Google `place_id` (public data, and how adoption
  /// turns a meal at a selected restaurant into a stop). An
  /// `existing_<stopId>` reference to one of the author's own stops is
  /// replaced by that stop's place_id from [stopPlaceIds] (stop id ->
  /// place_id), or dropped: nobody else can resolve it.
  static Map<String, dynamic>? itinerary(
    Map<String, dynamic>? itinerary, {
    ({double lat, double lng})? privateOrigin,
    String? publicStartName,
    Map<String, String> stopPlaceIds = const {},
  }) {
    if (itinerary == null) return null;
    final out = <String, dynamic>{
      for (final e in itinerary.entries)
        if (_publicItineraryKeys.contains(e.key)) e.key: e.value,
    };
    if (privateOrigin != null) {
      // Free text anywhere outside the timeline (route label/summary,
      // pro_tips, warnings, pros_cons, legacy stops...) may name or echo
      // the origin.
      for (final key in out.keys.toList()) {
        if (key == 'timeline') continue;
        out[key] = _scrubDeep(out[key], publicStartName, privateOrigin);
      }
    }
    final timeline = itinerary['timeline'];
    if (timeline is List) {
      out['timeline'] = [
        for (final raw in timeline)
          if (raw is Map)
            _event(raw, privateOrigin, publicStartName, stopPlaceIds),
      ];
    }
    return out;
  }

  static Map<String, dynamic> _event(
    Map raw,
    ({double lat, double lng})? origin,
    String? publicStartName,
    Map<String, String> stopPlaceIds,
  ) {
    final e = <String, dynamic>{
      for (final entry in raw.entries)
        if (_publicEventKeys.contains(entry.key.toString()))
          entry.key.toString(): entry.value,
    };
    final placeId = _publicPlaceId(raw['place_id'], stopPlaceIds);
    if (placeId != null) e['place_id'] = placeId;
    if (origin == null) return e;

    final type = e['type']?.toString();
    final lat = _toDouble(e['lat']);
    final lng = _toDouble(e['lng']);
    final atOrigin = lat != null &&
        lng != null &&
        haversineKm(lat, lng, origin.lat, origin.lng) <= _originRadiusKm;

    if (type == 'depart' || (atOrigin && !_placeTypes.contains(type))) {
      e
        ..remove('lat')
        ..remove('lng');
    }
    if (type == 'depart') {
      // Free text on the depart event tends to describe the origin, and its
      // place (if any) is the origin.
      e
        ..remove('subtitle')
        ..remove('tip')
        ..remove('place_id')
        ..['title'] = publicStartName == null
            ? 'Depart'
            : 'Depart from $publicStartName';
      return e;
    }
    for (final key in const ['title', 'subtitle', 'tip', 'road_info']) {
      final v = e[key];
      if (v is String) e[key] = _scrubLabel(v, publicStartName, origin);
    }
    return e;
  }

  /// The publishable form of an event's `place_id`: a Google place_id as is,
  /// an `existing_<stopId>` reference resolved through [stopPlaceIds], and
  /// null for anything else.
  static String? _publicPlaceId(Object? raw, Map<String, String> stopPlaceIds) {
    var id = raw is String ? raw.trim() : null;
    if (id == null || id.isEmpty) return null;
    if (id.startsWith(_existingStopPrefix)) {
      id = stopPlaceIds[id.substring(_existingStopPrefix.length)]?.trim();
      if (id == null || id.startsWith(_existingStopPrefix)) return null;
    }
    return _placeIdPattern.hasMatch(id) ? id : null;
  }

  static double? _toDouble(Object? v) =>
      v is num ? v.toDouble() : (v is String ? double.tryParse(v) : null);

  /// Scrubs every string inside [value] (strings, lists and maps of them);
  /// numbers and other values pass through.
  static Object? _scrubDeep(
    Object? value,
    String? replacement,
    ({double lat, double lng}) origin, [
    int depth = 0,
  ]) {
    if (value is String) return _scrubLabel(value, replacement, origin);
    if (depth >= 6) return value;
    if (value is List) {
      return [
        for (final v in value) _scrubDeep(v, replacement, origin, depth + 1),
      ];
    }
    if (value is Map) {
      return <String, dynamic>{
        for (final e in value.entries)
          e.key.toString(): _scrubDeep(e.value, replacement, origin, depth + 1),
      };
    }
    return value;
  }

  /// Coordinate pairs the model may echo in free text: it is given the
  /// start as "Name (lat, lng)". Any parenthesised pair, and any precise
  /// (3+ decimals) pair, is dropped; pairs matching the private origin are
  /// handled by [_removeOriginPairs] whatever their precision.
  static final _coordinatePairPattern = RegExp(
    r'\(\s*-?\d{1,3}\.\d+\s*°?\s*[NSns]?\s*,\s*-?\d{1,3}\.\d+\s*°?\s*[EWew]?\s*\)'
    r'|-?\d{1,3}\.\d{3,}\s*,\s*-?\d{1,3}\.\d{3,}',
  );

  /// A number that could be a coordinate: not part of a longer number.
  static final _numberPattern = RegExp(r'(?<![\d.])-?\d{1,3}(?:\.\d+)?(?!\d)');

  /// What may sit between a latitude and a longitude ("12.97, 77.59",
  /// "12.97°N, 77.59°E", "12.97 N 77.59 E").
  static final _pairGapPattern = RegExp(r'^\s*°?\s*[NSns]?\s*,?\s*$');

  /// What may follow a longitude ("°", "° E").
  static final _pairTailPattern = RegExp(r'(?:\s*°)?(?:\s*[EWew](?![A-Za-z]))?');

  /// Degrees within which a number is taken to be the origin's coordinate
  /// (covers re-rounding such as 12.97 -> 12.970 or 12.9716 -> 12.97).
  static const double _originTolerance = 0.01;

  static bool _nearCoordinate(String number, double coordinate) {
    final v = double.tryParse(number);
    return v != null &&
        (v.abs() - coordinate.abs()).abs() <= _originTolerance;
  }

  /// Removes every "lat, lng" pair in [text] that matches [origin] — at any
  /// precision, in either order, with or without parentheses or degree /
  /// hemisphere marks.
  static String _removeOriginPairs(
    String text,
    ({double lat, double lng}) origin,
  ) {
    final numbers = _numberPattern.allMatches(text).toList();
    if (numbers.length < 2) return text;
    final cuts = <(int, int)>[];
    var i = 0;
    while (i < numbers.length - 1) {
      final a = numbers[i];
      final b = numbers[i + 1];
      final isPair = _pairGapPattern.hasMatch(text.substring(a.end, b.start));
      final isOrigin = isPair &&
          ((_nearCoordinate(a[0]!, origin.lat) &&
                  _nearCoordinate(b[0]!, origin.lng)) ||
              (_nearCoordinate(a[0]!, origin.lng) &&
                  _nearCoordinate(b[0]!, origin.lat)));
      if (!isOrigin) {
        i++;
        continue;
      }
      var start = a.start;
      var end = _pairTailPattern.matchAsPrefix(text, b.end)?.end ?? b.end;
      // Take the surrounding parentheses too when both are there.
      var l = start - 1;
      while (l >= 0 && text[l] == ' ') {
        l--;
      }
      var r = end;
      while (r < text.length && text[r] == ' ') {
        r++;
      }
      if (l >= 0 && text[l] == '(' && r < text.length && text[r] == ')') {
        start = l;
        end = r + 1;
      }
      cuts.add((start, end));
      i += 2;
    }
    if (cuts.isEmpty) return text;
    final out = StringBuffer();
    var from = 0;
    for (final (start, end) in cuts) {
      out.write(text.substring(from, start));
      from = end;
    }
    out.write(text.substring(from));
    return out.toString();
  }

  static String _scrubLabel(
    String text,
    String? replacement,
    ({double lat, double lng}) origin,
  ) {
    final labelled =
        text.replaceAll(_gpsLabelPattern, replacement ?? 'the start');
    final stripped = _removeOriginPairs(labelled, origin)
        .replaceAll(_coordinatePairPattern, '');
    if (stripped == labelled) return labelled;
    // Close the gap a removed pair leaves:
    // "Return to Pune (18.52, 73.86)." -> "Return to Pune."
    return stripped
        .replaceAll(RegExp(r' {2,}'), ' ')
        .replaceAllMapped(RegExp(r' +([.,;:!?])'), (m) => m[1]!)
        .trim();
  }
}
