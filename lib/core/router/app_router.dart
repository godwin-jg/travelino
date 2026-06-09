import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:travelino/core/router/main_shell.dart';
import 'package:travelino/features/auth/presentation/screens/forgot_password_screen.dart';
import 'package:travelino/features/onboarding/presentation/screens/onboarding_screen.dart';
import 'package:travelino/features/plans/data/plan_template.dart';
import 'package:travelino/features/plans/data/plan_teaser.dart';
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
        child: SlideTransition(
          position: slide,
          child: child,
        ),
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

final routerProvider = Provider<GoRouter>((ref) {
  final authNotifier = _AuthNotifier();
  ref.onDispose(() => authNotifier.dispose());

  return GoRouter(
    initialLocation: '/home',
    refreshListenable: authNotifier,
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

      if (isLoggedIn &&
          (currentPath == '/login' || currentPath == '/signup')) {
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
      GoRoute(
        path: '/login',
        builder: (context, state) => const LoginScreen(),
      ),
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
                pageBuilder: (context, state) => _slideFadePage(
                  state: state,
                  child: const HomeScreen(),
                ),
              ),
            ],
          ),

          // Tab 1: Trips
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/trips',
                pageBuilder: (context, state) => _slideFadePage(
                  state: state,
                  child: const TripsScreen(),
                ),
              ),
            ],
          ),

          // Tab 2: Explore
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/explore',
                pageBuilder: (context, state) => _slideFadePage(
                  state: state,
                  child: const ExploreScreen(),
                ),
              ),
            ],
          ),

          // Tab 3: Profile
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/profile',
                pageBuilder: (context, state) => _slideFadePage(
                  state: state,
                  child: const ProfileScreen(),
                ),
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
        path: '/trip/new',
        builder: (context, state) => const NewTripScreen(),
      ),
      // Auto-pilot: build a full trip from a dynamic teaser. Must precede
      // '/plans/:id' so the literal 'teaser' segment isn't captured as an id.
      GoRoute(
        path: '/plans/teaser',
        builder: (context, state) =>
            TeaserGenerateScreen(teaser: state.extra as PlanTeaser),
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
            startLat: extra?['startLat'] as double?,
            startLng: extra?['startLng'] as double?,
            endName: extra?['endName'] as String?,
            endLat: extra?['endLat'] as double?,
            endLng: extra?['endLng'] as double?,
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
          return LandmarkQAScreen(
            stop: extra['stop'] as Stop,
          );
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
          GoRoute(
            path: 'drive',
            builder: (context, state) {
              final id = state.pathParameters['id']!;
              return DriveModeScreen(tripId: id);
            },
          ),
          GoRoute(
            path: 'journal',
            builder: (context, state) {
              final id = state.pathParameters['id']!;
              return JournalScreen(tripId: id);
            },
          ),
          GoRoute(
            path: 'reel',
            builder: (context, state) {
              final extra = state.extra as Map<String, dynamic>?;
              final tripData = extra?['trip'];
              return PostTripReelScreen(
                trip: tripData is Trip ? tripData : Trip.fromJson(tripData as Map<String, dynamic>),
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
              return VibeMatchScreen(
                places: extra['places'] as List<Map<String, dynamic>>,
                onAddPlace:
                    extra['onAddPlace'] as void Function(Map<String, dynamic>)?,
              );
            },
          ),
          GoRoute(
            path: 'landmark-qa',
            builder: (context, state) {
              final extra = state.extra as Map<String, dynamic>? ?? {};
              return LandmarkQAScreen(
                stop: extra['stop'] as Stop,
              );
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
          final id = state.pathParameters['id']!;
          final extra = state.extra as Map<String, dynamic>? ?? {};
          final tripData = extra['trip'];
          final stopsData = extra['stops'] as List<dynamic>?;
          final vehicleData = extra['vehicle'];

          return TripPreferencesScreen(
            trip: tripData is Trip ? tripData : Trip.fromJson((tripData ?? {'id': id}) as Map<String, dynamic>),
            stops: stopsData?.map((e) => e is Stop ? e : Stop.fromJson(e as Map<String, dynamic>)).toList() ?? [],
            vehicle: vehicleData == null
              ? null
              : (vehicleData is Vehicle ? vehicleData : Vehicle.fromJson(vehicleData as Map<String, dynamic>)),
          );
        },
      ),
      GoRoute(
        path: '/trip/:id/discover',
        builder: (context, state) {
          final id = state.pathParameters['id']!;
          final extra = state.extra as Map<String, dynamic>? ?? {};
          final tripData = extra['trip'];
          final stopsData = extra['stops'] as List<dynamic>?;
          final vehicleData = extra['vehicle'];

          return RouteDiscoveryScreen(
            trip: tripData is Trip ? tripData : Trip.fromJson((tripData ?? {'id': id}) as Map<String, dynamic>),
            stops: stopsData?.map((e) => e is Stop ? e : Stop.fromJson(e as Map<String, dynamic>)).toList() ?? [],
            vehicle: vehicleData == null
              ? null
              : (vehicleData is Vehicle ? vehicleData : Vehicle.fromJson(vehicleData as Map<String, dynamic>)),
          );
        },
      ),
      GoRoute(
        path: '/trip/:id/generate',
        builder: (context, state) {
          final id = state.pathParameters['id']!;
          final extra = state.extra as Map<String, dynamic>? ?? {};
          final tripData = extra['trip'];
          final stopsData = extra['stops'] as List<dynamic>?;
          final vehicleData = extra['vehicle'];
          final discoveryResultData = extra['discoveryResult'];
          final selectedPlacesData = extra['selectedPlaces'] as List<dynamic>?;

          return PlanGeneratorScreen(
            trip: tripData is Trip ? tripData : Trip.fromJson((tripData ?? {'id': id}) as Map<String, dynamic>),
            stops: stopsData?.map((e) => e is Stop ? e : Stop.fromJson(e as Map<String, dynamic>)).toList() ?? [],
            vehicle: vehicleData == null
              ? null
              : (vehicleData is Vehicle ? vehicleData : Vehicle.fromJson(vehicleData as Map<String, dynamic>)),
            discoveryResult: discoveryResultData == null
              ? null
              : (discoveryResultData is RouteDiscoveryResult ? discoveryResultData : RouteDiscoveryResult.fromJson((discoveryResultData ?? {}) as Map<String, dynamic>)),
            selectedPlaces: selectedPlacesData?.map((e) => e is DiscoveredPlace ? e : DiscoveredPlace.fromJson(e as Map<String, dynamic>)).toList(),
            selectedRouteIndex: extra['selectedRouteIndex'] as int?,
            vibeTags: (extra['vibeTags'] as List<dynamic>?)?.map((e) => e as String).toList() ?? const [],
          );
        },
      ),
    ],
  );
});
