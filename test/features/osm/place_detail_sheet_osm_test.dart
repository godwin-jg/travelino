import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:travelino/core/services/osm_places_service.dart';
import 'package:travelino/core/services/places_service.dart';
import 'package:travelino/features/ai/data/route_discovery_models.dart';
import 'package:travelino/features/ai/presentation/widgets/place_detail_sheet.dart'
    as discover;
import 'package:travelino/features/explore/presentation/widgets/place_detail_sheet.dart'
    as explore;

import 'osm_fakes.dart';

/// Fails the test on any Google call.
class _NoGooglePlaces extends PlacesService {
  var calls = 0;

  @override
  Future<Map<String, dynamic>> getPlaceDetails({
    required String placeId,
    String fields = PlaceFields.full,
    String? sessionToken,
  }) async {
    calls++;
    throw StateError('Place Details must not be called for $placeId');
  }
}

Widget _host(PlacesService places, Widget child) => ProviderScope(
      overrides: [placesServiceProvider.overrideWithValue(places)],
      child: MaterialApp(home: Scaffold(body: SingleChildScrollView(child: child))),
    );

void main() {
  setUpAll(() {
    dotenv.testLoad(fileInput: 'GOOGLE_MAPS_API_KEY=test\n');
  });

  // No photo here: image loading needs the platform cache; the photo and
  // credit paths are covered by the model tests.
  final row = OsmPlace.fromRow(osmRow(
    'osm:w656323590',
    'ಮೈಸೂರು ಅರಮನೆ',
    12.3052,
    76.6560,
    nameEn: 'Mysore Palace',
    category: 'viewpoint',
    kind: 'palace',
    sitelinks: 29,
    importance: 0.86,
    description: 'palace in Mysore, India',
    wikipedia: 'https://en.wikipedia.org/wiki/Mysore_Palace',
  ))!;

  testWidgets('Discover detail sheet: OSM data, no Google Details call',
      (tester) async {
    final places = _NoGooglePlaces();
    final DiscoveredPlace place = row.toDiscoveredPlace(
      onRouteIndices: const [0],
      distanceFromRouteKm: 2.5,
    );

    await tester.pumpWidget(
        _host(places, discover.PlaceDetailSheet(place: place)));
    await tester.pump();

    expect(places.calls, 0);
    expect(find.text('Mysore Palace'), findsOneWidget);
    expect(find.text('ಮೈಸೂರು ಅರಮನೆ'), findsOneWidget);
    expect(find.text('Palace in Mysore, India'), findsOneWidget);
    expect(find.text('Palace · Heritage & Landmarks'), findsOneWidget);
    expect(find.text('MUST VISIT'), findsOneWidget);
    expect(find.text('Wikipedia'), findsOneWidget);
    expect(find.text('Google Maps'), findsOneWidget);
    expect(find.text('© OpenStreetMap contributors'), findsOneWidget);
    // No Google rating / reviews / hours to show.
    expect(find.byIcon(Icons.star_rounded), findsNothing);
    expect(find.textContaining('reviews'), findsNothing);
  });

  testWidgets('Explore detail sheet: OSM data, links and attribution',
      (tester) async {
    final places = _NoGooglePlaces();

    await tester.pumpWidget(
        _host(places, explore.PlaceDetailSheet(place: row.toPlaceMap())));
    await tester.pump();

    expect(places.calls, 0);
    expect(find.text('Mysore Palace'), findsOneWidget);
    expect(find.text('ಮೈಸೂರು ಅರಮನೆ'), findsOneWidget);
    expect(find.text('Heritage'), findsOneWidget);
    expect(find.text('Palace in Mysore, India'), findsOneWidget);
    expect(find.text('Read on Wikipedia'), findsOneWidget);
    expect(find.text('Open in Google Maps'), findsOneWidget);
    expect(find.text('© OpenStreetMap contributors'), findsOneWidget);
  });

  testWidgets('A Google place keeps the old sheet (no OSM credit)',
      (tester) async {
    final places = _NoGooglePlaces();

    await tester.pumpWidget(_host(
      places,
      explore.PlaceDetailSheet(
        place: googlePlace('ChIJx', 'Lalbagh', 12.95, 77.58,
            rating: 4.5, reviews: 90000, types: ['park']),
      ),
    ));
    await tester.pump();

    expect(find.text('Lalbagh'), findsOneWidget);
    expect(find.text('4.5'), findsOneWidget);
    expect(find.text('© OpenStreetMap contributors'), findsNothing);
    expect(find.text('Open in Google Maps'), findsNothing);
  });
}
