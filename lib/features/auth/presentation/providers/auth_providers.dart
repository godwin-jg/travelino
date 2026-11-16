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
      } else if (msg.contains('invalid login') ||
          msg.contains('invalid credentials') ||
          msg.contains('wrong password') ||
          msg.contains('user not found') ||
          e.statusCode == '400' ||
          e.statusCode == '422') {
        state = const AuthState(
          status: AuthStatus.error,
          error: 'Incorrect email or password.',
        );
      } else if (msg.contains('too many') || msg.contains('rate limit')) {
        state = const AuthState(
          status: AuthStatus.error,
          error: 'Too many attempts. Please wait a moment and try again.',
        );
      } else {
        state = const AuthState(
          status: AuthStatus.error,
          error: 'Sign-in failed. Please try again.',
        );
      }
    } catch (e) {
      state = const AuthState(
        status: AuthStatus.error,
        error: 'Something went wrong. Please check your connection.',
      );
    }
  }

  Future<void> signUp(
    String email,
    String password,
    String displayName,
  ) async {
    state = const AuthState(status: AuthStatus.loading);
    try {
      final response = await _repository
          .signUp(email, password, displayName)
          .timeout(const Duration(seconds: 25));
      if (response.session == null) {
        // Email confirmation required — no session yet.
        state = const AuthState(
          status: AuthStatus.emailConfirmationRequired,
        );
      } else {
        // Session returned immediately; auth stream fires → router redirects.
        state = const AuthState(status: AuthStatus.success);
      }
    } on AuthException catch (e) {
      final msg = e.message.toLowerCase();
      if (msg.contains('already registered') || msg.contains('already exists') || msg.contains('duplicate')) {
        state = const AuthState(status: AuthStatus.error, error: 'An account with this email already exists.');
      } else if (msg.contains('password') && (msg.contains('weak') || msg.contains('short') || msg.contains('length'))) {
        state = const AuthState(status: AuthStatus.error, error: 'Password is too weak. Use at least 6 characters.');
      } else {
        state = const AuthState(status: AuthStatus.error, error: 'Could not create account. Please try again.');
      }
    } catch (e) {
      state = const AuthState(status: AuthStatus.error, error: 'Something went wrong. Please check your connection.');
    }
  }

  /// Drops everything cached for the previous user so the next account on
  /// this device starts fresh.
  void _clearUserCaches() {
    _ref.invalidate(recentTripsProvider);
    _ref.invalidate(vehiclesProvider);
    _ref.invalidate(currentProfileProvider);

    // Static API caches
    PlacesService.clearAllCaches();
    DirectionsService.clearCache();
    GeminiService.clearCache();

    // In-memory trip cache
    _ref.read(tripCacheServiceProvider).clear();
  }

  Future<void> signOut() async {
    state = const AuthState(status: AuthStatus.loading);
    try {
      await _repository.signOut();
      state = const AuthState(status: AuthStatus.success);
    } catch (e) {
      // gotrue clears the local session before its network call, so a
      // failure there (e.g. offline) still leaves the user signed out here.
      state = _repository.getCurrentUser() == null
          ? const AuthState(status: AuthStatus.success)
          : const AuthState(
              status: AuthStatus.error,
              error: 'Could not sign out. Please try again.',
            );
    } finally {
      if (_repository.getCurrentUser() == null) _clearUserCaches();
    }
  }

  /// Deletes the account. Rethrows on failure so the caller can tell the
  /// user; the account and session are untouched then.
  Future<void> deleteAccount() async {
    state = const AuthState(status: AuthStatus.loading);
    try {
      await _repository.deleteAccount();
      _clearUserCaches();
      state = const AuthState(status: AuthStatus.success);
    } catch (e) {
      state = const AuthState(
        status: AuthStatus.error,
        error: 'Could not delete your account. Please check your connection '
            'and try again.',
      );
      rethrow;
    }
  }

  Future<void> resetPassword(String email) async {
    state = const AuthState(status: AuthStatus.loading);
    try {
      await _repository.resetPassword(email);
      state = const AuthState(status: AuthStatus.success);
    } catch (e) {
      state = const AuthState(
        status: AuthStatus.error,
        error: 'Could not send reset email. Please check your address and try again.',
      );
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
      state = const AuthState(
        status: AuthStatus.error,
        error: 'Could not resend email. Please try again.',
      );
      return false;
    }
  }

  void clearState() {
    state = const AuthState();
  }
}
