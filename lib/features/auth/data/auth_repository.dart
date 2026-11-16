import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:travelino/core/services/supabase_service.dart';
import 'package:travelino/shared/models/profile.dart';

class AuthRepository {
  AuthRepository(this._client);

  final SupabaseClient _client;

  /// Where links in auth emails (sign-up confirmation, password reset) send
  /// the user. supabase_flutter catches this deep link and exchanges its code
  /// for a session; the PKCE verifier for that exchange lives on this device,
  /// so a web page could not complete it. Must be listed in Supabase Auth >
  /// URL Configuration > Redirect URLs.
  static const authCallbackUrl = 'travelino://auth-callback';

  Future<void> resendConfirmationEmail(String email) async {
    await _client.auth.resend(
      email: email,
      type: OtpType.signup,
      emailRedirectTo: authCallbackUrl,
    );
  }

  Future<AuthResponse> signUp(
    String email,
    String password,
    String displayName,
  ) async {
    final response = await _client.auth.signUp(
      email: email,
      password: password,
      emailRedirectTo: authCallbackUrl,
      data: {'display_name': displayName},
    );

    if (response.session != null && response.user != null) {
      try {
        await _client.from('profiles').update({
          'display_name': displayName,
          'updated_at': DateTime.now().toUtc().toIso8601String(),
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

  /// Permanently deletes the current user's account and all associated data
  /// (rows and storage objects) via the `public.delete_user()` RPC, then
  /// signs out locally. Throws if the RPC fails; the account is untouched then.
  Future<void> deleteAccount() async {
    await _client.rpc('delete_user');
    try {
      await _client.auth.signOut();
    } catch (_) {
      // signOut clears the local session before its network call, and the
      // server-side user no longer exists, so a failure here changes nothing.
    }
  }

  Future<void> resetPassword(String email) async {
    await _client.auth.resetPasswordForEmail(
      email,
      redirectTo: authCallbackUrl,
    );
    await _setResetRequestedAt(DateTime.now());
  }

  /// When this device last requested a reset link, so a failed auth link can
  /// be told apart: a reset link sends the user back to request a new one.
  static const _resetRequestedAtKey = 'auth_password_reset_requested_at';

  /// Recovery links are valid for at most 24 hours (Supabase's upper limit).
  static const _resetLinkLifetime = Duration(hours: 24);

  static Future<void> _setResetRequestedAt(DateTime? at) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (at == null) {
        await prefs.remove(_resetRequestedAtKey);
      } else {
        await prefs.setInt(_resetRequestedAtKey, at.millisecondsSinceEpoch);
      }
    } catch (_) {
      // Best effort: only picks where a failed link sends the user.
    }
  }

  /// Whether this device requested a password-reset link recently enough
  /// that a failing auth link is probably that reset link.
  static Future<bool> passwordResetRecentlyRequested() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final ms = prefs.getInt(_resetRequestedAtKey);
      if (ms == null) return false;
      final at = DateTime.fromMillisecondsSinceEpoch(ms);
      return DateTime.now().difference(at) < _resetLinkLifetime;
    } catch (_) {
      return false;
    }
  }

  /// Called once the new password is set.
  static Future<void> clearPasswordResetRequest() => _setResetRequestedAt(null);

  /// Sets a new password for the signed-in user. After a reset link, this
  /// runs inside the recovery session that link created.
  Future<void> updatePassword(String password) async {
    await _client.auth.updateUser(UserAttributes(password: password));
    await clearPasswordResetRequest();
  }

  User? getCurrentUser() {
    return _client.auth.currentUser;
  }

  /// The signed-in user's profile, or null when there is no user or no row.
  /// Network and permission errors propagate so callers can show a retry
  /// instead of caching a blank profile.
  Future<Profile?> getProfile() async {
    final user = getCurrentUser();
    if (user == null) return null;

    final data =
        await _client.from('profiles').select().eq('id', user.id).maybeSingle();
    if (data == null) return null;
    return Profile.fromJson(data);
  }
}

final authRepositoryProvider = Provider<AuthRepository>((ref) {
  return AuthRepository(ref.watch(supabaseClientProvider));
});
