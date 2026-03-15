import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:travelino/core/services/gemini_service.dart';
import 'package:travelino/core/services/places_service.dart';
import 'package:travelino/core/services/supabase_service.dart';
import 'package:travelino/core/services/trip_cache_service.dart';
import 'package:travelino/features/auth/data/auth_repository.dart';
import 'package:travelino/features/home/presentation/providers/home_providers.dart';
import 'package:travelino/features/map/data/directions_service.dart';
import 'package:travelino/features/profile/presentation/providers/profile_providers.dart';
import 'package:travelino/shared/models/profile.dart';

final currentUserProvider = Provider<User?>((ref) {
  final authState = ref.watch(authStateProvider);
  final streamUser = authState.whenOrNull(
    data: (state) => state.session?.user,
  );
  return streamUser ?? Supabase.instance.client.auth.currentUser;
});

final currentProfileProvider = FutureProvider<Profile?>((ref) {
  ref.keepAlive();
  final user = ref.watch(currentUserProvider);
  if (user == null) return Future.value(null);
  return ref.watch(authRepositoryProvider).getProfile();
});

enum AuthStatus { idle, loading, success, emailConfirmationRequired, error }

class AuthState {
  const AuthState({
    this.status = AuthStatus.idle,
    this.error,
  });

  final AuthStatus status;
  final String? error;

  bool get isLoading => status == AuthStatus.loading;
  bool get hasError => status == AuthStatus.error;
  bool get needsEmailConfirmation =>
      status == AuthStatus.emailConfirmationRequired;

  AuthState copyWith({AuthStatus? status, String? error}) {
    return AuthState(
      status: status ?? this.status,
      error: error,
    );
  }
}

final authNotifierProvider =
    StateNotifierProvider<AuthNotifier, AuthState>((ref) {
  return AuthNotifier(ref.watch(authRepositoryProvider), ref);
});

class AuthNotifier extends StateNotifier<AuthState> {
  AuthNotifier(this._repository, this._ref) : super(const AuthState());

  final AuthRepository _repository;
  final Ref _ref;

  Future<void> signIn(String email, String password) async {
    state = const AuthState(status: AuthStatus.loading);
    try {
      await _repository
          .signIn(email, password)
          .timeout(const Duration(seconds: 25));
      state = const AuthState(status: AuthStatus.success);
    } on AuthException catch (e) {
      final msg = e.message.toLowerCase();
      if (msg.contains('email not confirmed') ||
          msg.contains('email_not_confirmed') ||
          msg.contains('not confirmed')) {
        state = AuthState(
          status: AuthStatus.emailConfirmationRequired,
          error: 'Please confirm your email before signing in. '
              'Check your inbox (and spam folder) for the confirmation link.',
        );
      } else {
        state = AuthState(status: AuthStatus.error, error: e.message);
      }
    } catch (e) {
      state = AuthState(status: AuthStatus.error, error: e.toString());
    }
  }

  Future<void> signUp(
    String email,
    String password,
    String displayName,
  ) async {
    state = const AuthState(status: AuthStatus.loading);
    try {
      await _repository
          .signUp(email, password, displayName)
          .timeout(const Duration(seconds: 25));
      // With email confirmation disabled, signup returns a session
      // and the auth stream fires, so the router redirects to /home.
      state = const AuthState(status: AuthStatus.success);
    } on AuthException catch (e) {
      state = AuthState(status: AuthStatus.error, error: e.message);
    } catch (e) {
      state = AuthState(status: AuthStatus.error, error: e.toString());
    }
  }

  Future<void> signOut() async {
    state = const AuthState(status: AuthStatus.loading);
    try {
      await _repository.signOut();

      // Clear all keepAlive providers so next user starts fresh
      _ref.invalidate(recentTripsProvider);
      _ref.invalidate(vehiclesProvider);
      _ref.invalidate(currentProfileProvider);

      // Clear static API caches
      PlacesService.clearAllCaches();
      DirectionsService.clearCache();
      GeminiService.clearCache();

      // Clear in-memory trip cache
      _ref.read(tripCacheServiceProvider).clear();

      state = const AuthState(status: AuthStatus.success);
    } catch (e) {
      state = AuthState(status: AuthStatus.error, error: e.toString());
    }
  }

  Future<void> resetPassword(String email) async {
    state = const AuthState(status: AuthStatus.loading);
    try {
      await _repository.resetPassword(email);
      state = const AuthState(status: AuthStatus.success);
    } catch (e) {
      state = AuthState(status: AuthStatus.error, error: e.toString());
    }
  }

  Future<bool> resendConfirmationEmail(String email) async {
    state = const AuthState(status: AuthStatus.loading);
    try {
      await _repository
          .resendConfirmationEmail(email)
          .timeout(const Duration(seconds: 15));
      state = const AuthState(status: AuthStatus.emailConfirmationRequired);
      return true;
    } catch (e) {
      state = AuthState(status: AuthStatus.error, error: e.toString());
      return false;
    }
  }

  void clearState() {
    state = const AuthState();
  }
}
