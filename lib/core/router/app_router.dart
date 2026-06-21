import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:posthog_flutter/posthog_flutter.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:travelino/core/router/main_shell.dart';
import 'package:travelino/features/auth/presentation/screens/forgot_password_screen.dart';
import 'package:travelino/features/onboarding/presentation/screens/onboarding_screen.dart';
import 'package:travelino/features/plans/data/plan_template.dart';
import 'package:travelino/features/plans/data/plan_teaser.dart';
import 'package:travelino/features/plans/presentation/screens/author_profile_screen.dart';
import 'package:travelino/features/plans/presentation/screens/following_feed_screen.dart';
import 'package:travelino/features/plans/presentation/screens/plan_builder_screen.dart';
import 'package:travelino/features/plans/presentation/screens/plan_discover_screen.dart';
import 'package:travelino/features/plans/presentation/screens/plan_saved_screen.dart';
import 'package:travelino/features/plans/presentation/screens/plan_template_detail_screen.dart';
import 'package:travelino/features/plans/presentation/screens/teaser_generate_screen.dart';
import 'package:travelino/features/auth/presentation/screens/login_screen.dart';
import 'package:travelino/features/auth/presentation/screens/signup_screen.dart';
import 'package:travelino/features/explore/presentation/screens/explore_screen.dart';
import 'package:travelino/features/profile/presentation/screens/add_vehicle_screen.dart';
import 'package:travelino/features/profile/presentation/screens/edit_vehicle_screen.dart';
import 'package:travelino/features/profile/presentation/screens/profile_screen.dart';
import 'package:travelino/features/profile/presentation/screens/vehicle_list_screen.dart';
import 'package:travelino/features/home/presentation/screens/home_screen.dart';
import 'package:travelino/features/trip/presentation/screens/new_trip_screen.dart';
import 'package:travelino/features/trip/presentation/screens/trip_detail_screen.dart';
import 'package:travelino/features/trip/presentation/screens/trip_preferences_screen.dart';
import 'package:travelino/features/trip/presentation/screens/trips_screen.dart';
import 'package:travelino/features/trip/presentation/screens/plan_view_screen.dart';
import 'package:travelino/features/map/presentation/screens/map_view_screen.dart';
import 'package:travelino/features/ai/data/route_discovery_models.dart';
import 'package:travelino/features/ai/presentation/screens/plan_generator_screen.dart';
import 'package:travelino/features/ai/presentation/screens/route_discovery_screen.dart';
import 'package:travelino/features/ai/presentation/screens/vibe_match_screen.dart';
import 'package:travelino/features/ai/presentation/screens/landmark_qa_screen.dart';
import 'package:travelino/features/navigation/presentation/screens/drive_mode_screen.dart';
import 'package:travelino/features/collaboration/presentation/screens/collaboration_screen.dart';
import 'package:travelino/features/collaboration/presentation/screens/join_trip_screen.dart';
import 'package:travelino/features/journal/presentation/screens/journal_screen.dart';
import 'package:travelino/features/journal/presentation/screens/memories_screen.dart';
import 'package:travelino/features/journal/presentation/screens/post_trip_reel_screen.dart';
import 'package:travelino/features/trip/presentation/screens/trip_summary_screen.dart';
import 'package:travelino/shared/models/trip.dart';
import 'package:travelino/shared/models/stop.dart';
import 'package:travelino/shared/models/vehicle.dart';

/// Slide + fade transition for a travel-app feel.
CustomTransitionPage<void> _slideFadePage({
  required GoRouterState state,
  required Widget child,
}) {
  return CustomTransitionPage<void>(
    key: state.pageKey,
    child: child,
    transitionDuration: const Duration(milliseconds: 300),
    reverseTransitionDuration: const Duration(milliseconds: 250),
    transitionsBuilder: (context, animation, secondaryAnimation, child) {
      final curve = CurveTween(curve: Curves.easeOutCubic);
      final fade = animation.drive(curve);
      final slide = Tween<Offset>(
        begin: const Offset(0.04, 0),
        end: Offset.zero,
      ).animate(animation.drive(curve));

      return FadeTransition(
        opacity: fade,
        child: SlideTransition(position: slide, child: child),
      );
    },
  );
}

class _AuthNotifier extends ChangeNotifier {
  _AuthNotifier() {
    _sub = Supabase.instance.client.auth.onAuthStateChange.listen((_) {
      notifyListeners();
    });
  }

  late final StreamSubscription<AuthState> _sub;

  @override
  void dispose() {
    _sub.cancel();
    super.dispose();
  }
}

class _RouteErrorScreen extends StatelessWidget {
  const _RouteErrorScreen({required this.title, required this.message});

  final String title;
  final String message;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.info_outline_rounded,
                size: 48,
                color: Theme.of(context).colorScheme.primary,
              ),
              const SizedBox(height: 16),
              Text(
                title,
                style: Theme.of(context).textTheme.titleLarge,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              Text(
                message,
                style: Theme.of(context).textTheme.bodyMedium,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 20),
              FilledButton(
                onPressed: () => context.go('/home'),
                child: const Text('Go home'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

double? _asDouble(Object? value) {
  return value is num ? value.toDouble() : null;
}

final routerProvider = Provider<GoRouter>((ref) {
  final authNotifier = _AuthNotifier();
  ref.onDispose(() => authNotifier.dispose());

  return GoRouter(
    initialLocation: '/home',
    refreshListenable: authNotifier,
    observers: [PosthogObserver()],
    redirect: (context, state) {
      final session = Supabase.instance.client.auth.currentSession;
      final isLoggedIn = session != null;

      final currentPath = state.matchedLocation;

      const publicPaths = ['/login', '/signup', '/forgot-password'];
      final isJoinPath = currentPath.startsWith('/trip/join/');
      final isPublicPath = publicPaths.contains(currentPath) || isJoinPath;

      if (!isLoggedIn && !isPublicPath) {
        return '/login?returnTo=${Uri.encodeComponent(state.uri.toString())}';
      }

      if (isLoggedIn && (currentPath == '/login' || currentPath == '/signup')) {
        final returnTo = state.uri.queryParameters['returnTo'];
        if (returnTo != null && returnTo.isNotEmpty) {
          return Uri.decodeComponent(returnTo);
        }
        return '/home';
      }

      return null;
    },
    routes: [
      // -----------------------------------------------------------------------
      // Auth (no bottom nav)
      // -----------------------------------------------------------------------
      GoRoute(path: '/login', builder: (context, state) => const LoginScreen()),
      GoRoute(
        path: '/signup',
        builder: (context, state) => const SignupScreen(),
      ),
      GoRoute(
        path: '/forgot-password',
        builder: (context, state) => const ForgotPasswordScreen(),
      ),
      GoRoute(
        path: '/onboarding',
        builder: (context, state) => const OnboardingScreen(),
      ),

      // -----------------------------------------------------------------------
      // Main shell — 4 tabs: Home, Trips, Explore, Profile
      // -----------------------------------------------------------------------
      StatefulShellRoute.indexedStack(
        builder: (context, state, navigationShell) =>
            MainShell(navigationShell: navigationShell),
        branches: [
          // Tab 0: Home (trip planner)
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/home',
                pageBuilder: (context, state) =>
                    _slideFadePage(state: state, child: const HomeScreen()),
              ),
            ],
          ),

          // Tab 1: Trips
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/trips',
                pageBuilder: (context, state) =>
                    _slideFadePage(state: state, child: const TripsScreen()),
              ),
            ],
          ),

          // Tab 2: Explore
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/explore',
                pageBuilder: (context, state) =>
                    _slideFadePage(state: state, child: const ExploreScreen()),
              ),
            ],
          ),

          // Tab 3: Profile
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/profile',
                pageBuilder: (context, state) =>
                    _slideFadePage(state: state, child: const ProfileScreen()),
              ),
              GoRoute(
                path: '/vehicles',
                builder: (context, state) => const VehicleListScreen(),
                routes: [
                  GoRoute(
                    path: 'add',
                    builder: (context, state) => const AddVehicleScreen(),
                  ),
                  GoRoute(
                    path: ':id/edit',
                    builder: (context, state) {
                      final id = state.pathParameters['id']!;
                      return EditVehicleScreen(vehicleId: id);
                    },
                  ),
                ],
              ),
            ],
          ),
        ],
      ),

      // -----------------------------------------------------------------------
      // Full-screen routes (no bottom nav)
      // -----------------------------------------------------------------------
      GoRoute(
        path: '/memories',
        pageBuilder: (context, state) =>
            _slideFadePage(state: state, child: const MemoriesScreen()),
      ),
      GoRoute(
        path: '/trip/new',
        builder: (context, state) => const NewTripScreen(),
      ),
      // Auto-pilot: build a full trip from a dynamic teaser. Must precede
      // '/plans/:id' so the literal 'teaser' segment isn't captured as an id.
      GoRoute(
        path: '/plans/teaser',
        builder: (context, state) {
          final teaser = state.extra;
          if (teaser is! PlanTeaser) {
            return const _RouteErrorScreen(
              title: 'Plan unavailable',
              message: 'Open this idea from the home or explore screen.',
            );
          }
          return TeaserGenerateScreen(teaser: teaser);
        },
      ),
      // Browse/search all published plans. Must precede '/plans/:id' so the
      // literal 'discover' segment isn't captured as an id.
      GoRoute(
        path: '/plans/discover',
        builder: (context, state) => const PlanDiscoverScreen(),
      ),
      // The user's "Want to go" saved list. Also precedes '/plans/:id'.
      GoRoute(
        path: '/plans/saved',
        builder: (context, state) => const PlanSavedScreen(),
      ),
      // Public creator profile.
      GoRoute(
        path: '/u/:id',
        builder: (context, state) =>
            AuthorProfileScreen(userId: state.pathParameters['id']!),
      ),
      // Feed of plans from creators the user follows.
      GoRoute(
        path: '/plans/following',
        builder: (context, state) => const FollowingFeedScreen(),
      ),
      // Curated plan preview (pushed above the shell → back pops to home).
      GoRoute(
        path: '/plans/:id',
        builder: (context, state) => PlanTemplateDetailScreen(
          templateId: state.pathParameters['id']!,
          template: state.extra as PlanTemplate?,
        ),
      ),
      GoRoute(
        path: '/trip/create',
        builder: (context, state) {
          final extra = state.extra as Map<String, dynamic>?;
          return NewTripScreen(
            startName: extra?['startName'] as String?,
            startLat: _asDouble(extra?['startLat']),
            startLng: _asDouble(extra?['startLng']),
            endName: extra?['endName'] as String?,
            endLat: _asDouble(extra?['endLat']),
            endLng: _asDouble(extra?['endLng']),
            waypoints: extra?['waypoints'] as List<dynamic>?,
          );
        },
      ),
      GoRoute(
        path: '/trip/join/:shareCode',
        builder: (context, state) {
          final code = state.pathParameters['shareCode']!;
          return JoinTripScreen(shareCode: code);
        },
      ),
      GoRoute(
        path: '/landmark-qa',
        builder: (context, state) {
          final extra = state.extra as Map<String, dynamic>? ?? {};
          final stop = extra['stop'];
          if (stop is! Stop) {
            return const _RouteErrorScreen(
              title: 'Place unavailable',
              message: 'Open landmark questions from a place or stop.',
            );
          }
          return LandmarkQAScreen(stop: stop);
        },
      ),
      GoRoute(
        path: '/trip/:id',
        pageBuilder: (context, state) {
          final id = state.pathParameters['id']!;
          return _slideFadePage(
            state: state,
            child: PlanViewScreen(tripId: id),
          );
        },
        routes: [
          GoRoute(
            path: 'map',
            builder: (context, state) {
              final id = state.pathParameters['id']!;
              return MapViewScreen(tripId: id);
            },
          ),
          // Stops editor — reached via the "Edit" action on the plan page.
          GoRoute(
            path: 'edit',
            pageBuilder: (context, state) {
              final id = state.pathParameters['id']!;
              return _slideFadePage(
                state: state,
                child: TripDetailScreen(tripId: id),
              );
            },
          ),
          // Manual plan builder — craft/edit the day-by-day itinerary by hand.
          GoRoute(
            path: 'build',
            pageBuilder: (context, state) {
              final id = state.pathParameters['id']!;
              return _slideFadePage(
                state: state,
                child: PlanBuilderScreen(tripId: id),
              );
            },
          ),
          GoRoute(
            path: 'drive',
            builder: (context, state) {
              final id = state.pathParameters['id']!;
              final extra = state.extra as Map<String, dynamic>?;
              return DriveModeScreen(
                tripId: id,
                loopOriginLat: extra?['loopOriginLat'] as double?,
                loopOriginLng: extra?['loopOriginLng'] as double?,
                loopOriginLabel: extra?['loopOriginLabel'] as String?,
              );
            },
          ),
          GoRoute(
            path: 'journal',
            builder: (context, state) {
              final id = state.pathParameters['id']!;
              return JournalScreen(
                tripId: id,
                focusStopId: state.uri.queryParameters['stop'],
              );
            },
          ),
          GoRoute(
            path: 'reel',
            builder: (context, state) {
              final extra = state.extra as Map<String, dynamic>?;
              final tripData = extra?['trip'];
              if (tripData == null) {
                return const _RouteErrorScreen(
                  title: 'Memory reel unavailable',
                  message: 'Open the reel from a completed trip summary.',
                );
              }
              return PostTripReelScreen(
                trip: tripData is Trip
                    ? tripData
                    : Trip.fromJson(tripData as Map<String, dynamic>),
              );
            },
          ),
          GoRoute(
            path: 'collaborate',
            builder: (context, state) {
              final id = state.pathParameters['id']!;
              return CollaborationScreen(tripId: id);
            },
          ),
          GoRoute(
            path: 'vibe',
            builder: (context, state) {
              final extra = state.extra as Map<String, dynamic>? ?? {};
              final places = extra['places'];
              if (places is! List) {
                return const _RouteErrorScreen(
                  title: 'Vibe match unavailable',
                  message: 'Open vibe match from route discovery.',
                );
              }
              return VibeMatchScreen(
                places: places.cast<Map<String, dynamic>>(),
                onAddPlace:
                    extra['onAddPlace'] as void Function(Map<String, dynamic>)?,
              );
            },
          ),
          GoRoute(
            path: 'landmark-qa',
            builder: (context, state) {
              final extra = state.extra as Map<String, dynamic>? ?? {};
              final stop = extra['stop'];
              if (stop is! Stop) {
                return const _RouteErrorScreen(
                  title: 'Place unavailable',
                  message: 'Open landmark questions from a place or stop.',
                );
              }
              return LandmarkQAScreen(stop: stop);
            },
          ),
          GoRoute(
            path: 'summary',
            pageBuilder: (context, state) {
              final id = state.pathParameters['id']!;
              return _slideFadePage(
                state: state,
                child: TripSummaryScreen(tripId: id),
              );
            },
          ),
        ],
      ),
      // AI flow — top-level so navigating here never pushes TripDetailScreen
      GoRoute(
        path: '/trip/:id/preferences',
        builder: (context, state) {
          final extra = state.extra as Map<String, dynamic>? ?? {};
          final tripData = extra['trip'];
          final stopsData = extra['stops'] as List<dynamic>?;
          final vehicleData = extra['vehicle'];
          if (tripData == null) {
            return const _RouteErrorScreen(
              title: 'Trip setup unavailable',
              message: 'Open preferences from a trip plan.',
            );
          }

          return TripPreferencesScreen(
            trip: tripData is Trip
                ? tripData
                : Trip.fromJson(tripData as Map<String, dynamic>),
            stops:
                stopsData
                    ?.map(
                      (e) => e is Stop
                          ? e
                          : Stop.fromJson(e as Map<String, dynamic>),
                    )
                    .toList() ??
                [],
            vehicle: vehicleData == null
                ? null
                : (vehicleData is Vehicle
                      ? vehicleData
                      : Vehicle.fromJson(vehicleData as Map<String, dynamic>)),
          );
        },
      ),
      GoRoute(
        path: '/trip/:id/discover',
        builder: (context, state) {
          final extra = state.extra as Map<String, dynamic>? ?? {};
          final tripData = extra['trip'];
          final stopsData = extra['stops'] as List<dynamic>?;
          final vehicleData = extra['vehicle'];
          if (tripData == null) {
            return const _RouteErrorScreen(
              title: 'Discovery unavailable',
              message: 'Open discovery from a trip plan.',
            );
          }

          return RouteDiscoveryScreen(
            trip: tripData is Trip
                ? tripData
                : Trip.fromJson(tripData as Map<String, dynamic>),
            stops:
                stopsData
                    ?.map(
                      (e) => e is Stop
                          ? e
                          : Stop.fromJson(e as Map<String, dynamic>),
                    )
                    .toList() ??
                [],
            vehicle: vehicleData == null
                ? null
                : (vehicleData is Vehicle
                      ? vehicleData
                      : Vehicle.fromJson(vehicleData as Map<String, dynamic>)),
          );
        },
      ),
      GoRoute(
        path: '/trip/:id/generate',
        builder: (context, state) {
          final extra = state.extra as Map<String, dynamic>? ?? {};
          final tripData = extra['trip'];
          final stopsData = extra['stops'] as List<dynamic>?;
          final vehicleData = extra['vehicle'];
          final discoveryResultData = extra['discoveryResult'];
          final selectedPlacesData = extra['selectedPlaces'] as List<dynamic>?;
          if (tripData == null) {
            return const _RouteErrorScreen(
              title: 'Plan generation unavailable',
              message: 'Open plan generation from route discovery.',
            );
          }

          return PlanGeneratorScreen(
            trip: tripData is Trip
                ? tripData
                : Trip.fromJson(tripData as Map<String, dynamic>),
            stops:
                stopsData
                    ?.map(
                      (e) => e is Stop
                          ? e
                          : Stop.fromJson(e as Map<String, dynamic>),
                    )
                    .toList() ??
                [],
            vehicle: vehicleData == null
                ? null
                : (vehicleData is Vehicle
                      ? vehicleData
                      : Vehicle.fromJson(vehicleData as Map<String, dynamic>)),
            discoveryResult: discoveryResultData == null
                ? null
                : (discoveryResultData is RouteDiscoveryResult
                      ? discoveryResultData
                      : RouteDiscoveryResult.fromJson(
                          (discoveryResultData ?? {}) as Map<String, dynamic>,
                        )),
            selectedPlaces: selectedPlacesData
                ?.map(
                  (e) => e is DiscoveredPlace
                      ? e
                      : DiscoveredPlace.fromJson(e as Map<String, dynamic>),
                )
                .toList(),
            selectedRouteIndex: extra['selectedRouteIndex'] as int?,
            vibeTags:
                (extra['vibeTags'] as List<dynamic>?)
                    ?.map((e) => e as String)
                    .toList() ??
                const [],
          );
        },
      ),
    ],
  );
});
