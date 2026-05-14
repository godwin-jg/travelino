import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:travelino/core/services/supabase_service.dart';
import 'package:travelino/shared/models/profile.dart';

class AuthRepository {
  AuthRepository(this._client);

  final SupabaseClient _client;

  Future<void> resendConfirmationEmail(String email) async {
    await _client.auth.resend(email: email, type: OtpType.signup);
  }

  Future<AuthResponse> signUp(
    String email,
    String password,
    String displayName,
  ) async {
    final response = await _client.auth.signUp(
      email: email,
      password: password,
      data: {'display_name': displayName},
    );

    if (response.session != null && response.user != null) {
      try {
        await _client.from('profiles').update({
          'display_name': displayName,
          'updated_at': DateTime.now().toIso8601String(),
        }).eq('id', response.user!.id);
      } catch (_) {
        // Profile update may fail if email confirmation is required
        // (no active session). The display_name from user metadata
        // will be used by the handle_new_user trigger instead.
      }
    }

    return response;
  }

  Future<AuthResponse> signIn(String email, String password) {
    return _client.auth.signInWithPassword(
      email: email,
      password: password,
    );
  }

  Future<void> signOut() {
    return _client.auth.signOut();
  }

  /// Permanently deletes the current user's account and all associated data.
  /// Requires a `delete_user` SQL function in Supabase that deletes the caller's row
  /// from auth.users (using `auth.uid()`), which cascades to all related tables.
  Future<void> deleteAccount() async {
    await _client.rpc('delete_user');
    await _client.auth.signOut();
  }

  Future<void> resetPassword(String email) {
    return _client.auth.resetPasswordForEmail(email);
  }

  User? getCurrentUser() {
    return _client.auth.currentUser;
  }

  Future<Profile?> getProfile() async {
    final user = getCurrentUser();
    if (user == null) return null;

    try {
      final data =
          await _client.from('profiles').select().eq('id', user.id).single();
      return Profile.fromJson(data);
    } catch (_) {
      return null;
    }
  }

  Future<Profile> updateProfile(Profile profile) async {
    final data = await _client
        .from('profiles')
        .update(profile.toJson())
        .eq('id', profile.id)
        .select()
        .single();
    return Profile.fromJson(data);
  }
}

final authRepositoryProvider = Provider<AuthRepository>((ref) {
  return AuthRepository(ref.watch(supabaseClientProvider));
});
