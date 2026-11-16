import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:travelino/core/services/supabase_service.dart';
import 'package:travelino/features/journal/data/photo_sanitizer.dart';
import 'package:travelino/shared/models/profile.dart';

class ProfileRepository {
  ProfileRepository(this._client);

  final SupabaseClient _client;

  Future<Profile?> getProfile(String userId) async {
    final data = await _client
        .from('profiles')
        .select()
        .eq('id', userId)
        .maybeSingle();
    if (data == null) return null;
    return Profile.fromJson(data);
  }

  /// Writes the user-editable profile fields (never id/created_at).
  Future<Profile> updateProfile(Profile profile) async {
    final data = await _client
        .from('profiles')
        .update({
          'display_name': profile.displayName,
          'avatar_url': profile.avatarUrl,
          'preferred_vehicle_id': profile.preferredVehicleId,
          'updated_at': profile.updatedAt.toUtc().toIso8601String(),
        })
        .eq('id', profile.id)
        .select()
        .single();
    return Profile.fromJson(data);
  }

  static const _avatarBucket = 'avatars';

  /// Uploads a new avatar under a unique name in the user's folder.
  ///
  /// Avatars are public (other users see them on community plans), so the
  /// photo's metadata (EXIF GPS etc.) is stripped first; the picker doesn't
  /// do it on Android. The extension follows the uploaded bytes, since
  /// storage infers the content type from it.
  ///
  /// A fresh path per upload gives a fresh public URL, so image caches and
  /// the storage CDN can't keep serving the previous photo. Call
  /// [removeOtherAvatars] once the profile points at the new file.
  Future<({String path, String publicUrl})> uploadAvatar(
    String userId,
    Uint8List bytes,
  ) async {
    final photo = await sanitizePhoto(bytes);
    final path = '$userId/avatar_${DateTime.now().millisecondsSinceEpoch}'
        '.${photo.extension}';
    final bucket = _client.storage.from(_avatarBucket);
    await bucket.uploadBinary(path, photo.bytes);
    return (path: path, publicUrl: bucket.getPublicUrl(path));
  }

  Future<void> removeAvatar(String path) async {
    await _client.storage.from(_avatarBucket).remove([path]);
  }

  /// Deletes every file in the user's avatar folder except [keepPath].
  Future<void> removeOtherAvatars(
    String userId, {
    required String keepPath,
  }) async {
    final bucket = _client.storage.from(_avatarBucket);
    final files = await bucket.list(path: userId);
    final stale = [
      for (final f in files)
        // Entries without an id are folder placeholders, not objects.
        if (f.id != null && '$userId/${f.name}' != keepPath) '$userId/${f.name}',
    ];
    if (stale.isNotEmpty) await bucket.remove(stale);
  }

  Future<void> updatePreferredVehicle(String vehicleId) async {
    final userId = _client.auth.currentUser?.id;
    if (userId == null) throw StateError('Not authenticated');
    await _client.from('profiles').update({
      'preferred_vehicle_id': vehicleId,
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    }).eq('id', userId);
  }
}

final profileRepositoryProvider = Provider<ProfileRepository>((ref) {
  return ProfileRepository(ref.watch(supabaseClientProvider));
});
