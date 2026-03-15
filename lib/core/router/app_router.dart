import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:travelino/features/auth/presentation/screens/forgot_password_screen.dart';
import 'package:travelino/features/auth/presentation/screens/login_screen.dart';
import 'package:travelino/features/auth/presentation/screens/signup_screen.dart';
import 'package:travelino/features/profile/presentation/screens/add_vehicle_screen.dart';
import 'package:travelino/features/profile/presentation/screens/edit_vehicle_screen.dart';
import 'package:travelino/features/profile/presentation/screens/profile_screen.dart';
import 'package:travelino/features/profile/presentation/screens/vehicle_list_screen.dart';
import 'package:travelino/features/home/presentation/screens/home_screen.dart';
import 'package:travelino/features/trip/presentation/screens/new_trip_screen.dart';
import 'package:travelino/features/trip/presentation/screens/trip_detail_screen.dart';
import 'package:travelino/features/trip/presentation/screens/plan_view_screen.dart';
import 'package:travelino/features/map/presentation/screens/map_view_screen.dart';
import 'package:travelino/features/ai/data/route_discovery_models.dart';
import 'package:travelino/features/ai/presentation/screens/plan_generator_screen.dart';
import 'package:travelino/features/ai/presentation/screens/route_discovery_screen.dart';
import 'package:travelino/features/ai/presentation/screens/plan_confirm_screen.dart';
import 'package:travelino/features/ai/presentation/screens/vibe_match_screen.dart';
import 'package:travelino/features/ai/presentation/screens/landmark_qa_screen.dart';
import 'package:travelino/features/navigation/presentation/screens/drive_mode_screen.dart';
import 'package:travelino/features/collaboration/presentation/screens/collaboration_screen.dart';
import 'package:travelino/features/collaboration/presentation/screens/join_trip_screen.dart';
import 'package:travelino/features/journal/presentation/screens/journal_screen.dart';
import 'package:travelino/features/journal/presentation/screens/post_trip_reel_screen.dart';
import 'package:travelino/shared/models/trip.dart';
import 'package:travelino/shared/models/stop.dart';
import 'package:travelino/shared/models/vehicle.dart';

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
    initialLocation: '/login',
    refreshListenable: authNotifier,
    redirect: (context, state) {
      final session = Supabase.instance.client.auth.currentSession;
      final isLoggedIn = session != null;

      final currentPath = state.matchedLocation;

      const publicPaths = ['/login', '/signup', '/forgot-password'];
      final isJoinPath = currentPath.startsWith('/trip/join/');
      final isPublicPath = publicPaths.contains(currentPath) || isJoinPath;

      if (!isLoggedIn && !isPublicPath) {
        return '/login';
      }

      if (isLoggedIn &&
          (currentPath == '/login' || currentPath == '/signup')) {
        return '/home';
      }

      return null;
    },
    routes: [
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
        path: '/home',
        builder: (context, state) => const HomeScreen(),
      ),
      GoRoute(
        path: '/profile',
        builder: (context, state) => const ProfileScreen(),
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
      GoRoute(
        path: '/trip/new',
        builder: (context, state) => const NewTripScreen(),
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
        path: '/trip/:id',
        builder: (context, state) {
          final id = state.pathParameters['id']!;
          return TripDetailScreen(tripId: id);
        },
        routes: [
          GoRoute(
            path: 'map',
            builder: (context, state) {
              final id = state.pathParameters['id']!;
              return MapViewScreen(tripId: id);
            },
          ),
          GoRoute(
            path: 'plan',
            builder: (context, state) {
              final id = state.pathParameters['id']!;
              return PlanViewScreen(tripId: id);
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
              return PostTripReelScreen(trip: extra?['trip'] as Trip);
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
            path: 'discover',
            builder: (context, state) {
              final extra = state.extra as Map<String, dynamic>? ?? {};
              return RouteDiscoveryScreen(
                trip: extra['trip'] as Trip,
                stops: extra['stops'] as List<Stop>,
                vehicle: extra['vehicle'] as Vehicle?,
              );
            },
          ),
          GoRoute(
            path: 'generate',
            builder: (context, state) {
              final extra = state.extra as Map<String, dynamic>? ?? {};
              return PlanGeneratorScreen(
                trip: extra['trip'] as Trip,
                stops: extra['stops'] as List<Stop>,
                vehicle: extra['vehicle'] as Vehicle?,
                discoveryResult: extra['discoveryResult'] as RouteDiscoveryResult?,
                selectedPlaces: extra['selectedPlaces'] as List<DiscoveredPlace>?,
                selectedRouteIndex: extra['selectedRouteIndex'] as int?,
                vibeTags: (extra['vibeTags'] as List<String>?) ?? const [],
              );
            },
          ),
          GoRoute(
            path: 'confirm',
            builder: (context, state) {
              final extra = state.extra as Map<String, dynamic>? ?? {};
              return PlanConfirmScreen(
                trip: extra['trip'] as Trip,
                plan: extra['plan'] as Map<String, dynamic>,
                stopsAdded: extra['stopsAdded'] as int? ?? 0,
              );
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
        ],
      ),
    ],
  );
});
