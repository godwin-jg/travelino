// Fakes for the OSM places tests: no network, no Supabase.
import 'dart:async';

import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:travelino/core/services/osm_places_service.dart';
import 'package:travelino/core/services/places_service.dart';
import 'package:travelino/features/map/data/directions_service.dart';

/// One recorded RPC call.
typedef RpcCall = ({String function, Map<String, dynamic> params});

/// Stands in for `supabase.rpc`: records calls and answers with [respond].
class FakeOsmRpc {
  FakeOsmRpc(this.respond);

  /// Rows for every call.
  FakeOsmRpc.rows(List<Map<String, dynamic>> rows) : respond = ((_, _) => rows);

  /// Every call fails.
  FakeOsmRpc.failing([Object error = const _RpcDown()])
      : respond = ((_, _) => throw error);

  final FutureOr<Object?> Function(String function, Map<String, dynamic> params)
      respond;
  final calls = <RpcCall>[];

  Future<Object?> call(String function, Map<String, dynamic> params) async {
    calls.add((function: function, params: params));
    return respond(function, params);
  }

  OsmPlacesService service({DateTime Function()? clock}) =>
      OsmPlacesService(rpc: call, clock: clock);
}

class _RpcDown implements Exception {
  const _RpcDown();
  @override
  String toString() => 'PostgrestException(function not found)';
}

/// One `osm_places_*` row as the contract lists its columns.
Map<String, dynamic> osmRow(
  String id,
  String name,
  double lat,
  double lng, {
  String? nameEn,
  String category = 'other',
  String? kind,
  int sitelinks = 0,
  double importance = 0.1,
  String? description,
  String? imageUrl,
  String? imageAuthor,
  String? imageLicense,
  String? wikipedia,
  double? distanceM,
  int? routeIndex,
}) =>
    {
      'id': id,
      'name': name,
      'name_en': nameEn,
      'lat': lat,
      'lng': lng,
      'category': category,
      'kind': kind,
      'sitelinks': sitelinks,
      'importance': importance,
      'description': description,
      'image_url': imageUrl,
      'image_page_url': imageUrl == null
          ? null
          : 'https://commons.wikimedia.org/wiki/File:Example.jpg',
      'image_author': imageAuthor,
      'image_license': imageLicense,
      'image_license_url': imageLicense == null
          ? null
          : 'https://creativecommons.org/licenses/by-sa/4.0',
      'wikipedia': wikipedia,
      'distance_m': distanceM,
      'route_index': routeIndex,
    };

/// A Google Nearby Search result.
Map<String, dynamic> googlePlace(
  String id,
  String name,
  double lat,
  double lng, {
  double? rating = 4.3,
  int? reviews = 300,
  List<String> types = const ['tourist_attraction'],
  String? photoRef,
  bool? openNow,
}) =>
    {
      'place_id': id,
      'name': name,
      'geometry': {
        'location': {'lat': lat, 'lng': lng},
      },
      'types': types,
      'rating': ?rating,
      'user_ratings_total': ?reviews,
      if (photoRef != null)
        'photos': [
          {'photo_reference': photoRef},
        ],
      if (openNow != null) 'opening_hours': {'open_now': openNow},
    };

/// Directions that return a fixed result.
class FakeDirectionsService extends DirectionsService {
  FakeDirectionsService(this.result);

  final DirectionsResult result;

  @override
  Future<DirectionsResult> getDirections({
    required LatLng origin,
    required LatLng destination,
    List<LatLng>? waypoints,
    bool alternatives = true,
  }) async =>
      result;
}

/// One recorded Nearby Search request.
typedef NearbyCall = ({
  double lat,
  double lng,
  double radius,
  String? category,
  List<String>? types,
});

/// Places whose Nearby Search answers come from [respond]; records every
/// request.
class RecordingPlacesService extends PlacesService {
  RecordingPlacesService([this.respond]);

  final List<Map<String, dynamic>> Function(NearbyCall call)? respond;
  final calls = <NearbyCall>[];

  @override
  Future<List<Map<String, dynamic>>> searchNearby({
    required double lat,
    required double lng,
    required double radius,
    String? category,
    List<String>? types,
    int maxPages = 1,
  }) async {
    final call = (
      lat: lat,
      lng: lng,
      radius: radius,
      category: category,
      types: types,
    );
    calls.add(call);
    return respond?.call(call) ?? const [];
  }
}

/// A straight east-west road at latitude [lat] from [fromLng] to [toLng],
/// with a vertex every [stepDeg] degrees.
List<LatLng> straightRoad({
  double lat = 12.0,
  double fromLng = 76.0,
  double toLng = 78.0,
  double stepDeg = 0.05,
}) {
  final n = ((toLng - fromLng) / stepDeg).round();
  return [for (var i = 0; i <= n; i++) LatLng(lat, fromLng + i * stepDeg)];
}
