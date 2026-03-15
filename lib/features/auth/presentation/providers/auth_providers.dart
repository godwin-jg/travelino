import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:travelino/core/services/supabase_service.dart';
import 'package:travelino/features/auth/data/auth_repository.dart';
import 'package:travelino/shared/models/profile.dart';

final currentUserProvider = Provider<User?>((ref) {
  final authState = ref.watch(authStateProvider);
  final streamUser = authState.whenOrNull(
    data: (state) => state.session?.user,
  );
  return streamUser ?? Supabase.instance.client.auth.currentUser;
});

final currentProfileProvider = FutureProvider<Profile?>((ref) {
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
  return AuthNotifier(ref.watch(authRepositoryProvider));
});

class AuthNotifier extends StateNotifier<AuthState> {
  AuthNotifier(this._repository) : super(const AuthState());

  final AuthRepository _repository;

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
