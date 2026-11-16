import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:travelino/core/services/supabase_service.dart';
import 'package:travelino/shared/models/profile.dart';
import 'package:travelino/shared/models/trip_collaborator.dart';

/// What an invitee sees of a trip before joining it, as returned by the
/// `trip_preview_by_share_code` RPC. Every field but [id] is optional so the
/// RPC can return as little of the trip as it wants.
class TripInvitePreview {
  const TripInvitePreview({
    required this.id,
    this.ownerId,
    this.title,
    this.startLocationName,
    this.endLocationName,
    this.status,
    this.vibeTags = const [],
  });

  factory TripInvitePreview.fromJson(Map<String, dynamic> json) {
    return TripInvitePreview(
      id: json['id'].toString(),
      ownerId: json['user_id']?.toString(),
      title: json['title']?.toString(),
      startLocationName: json['start_location_name']?.toString(),
      endLocationName: json['end_location_name']?.toString(),
      status: json['status']?.toString(),
      vibeTags: (json['vibe_tags'] as List<dynamic>?)
              ?.map((e) => e.toString())
              .toList() ??
          const [],
    );
  }

  final String id;
  final String? ownerId;
  final String? title;
  final String? startLocationName;
  final String? endLocationName;
  final String? status;
  final List<String> vibeTags;
}

class CollaborationRepository {
  CollaborationRepository(this._client);

  final SupabaseClient _client;
  static const _table = 'trip_collaborators';

  Future<List<TripCollaborator>> getCollaborators(String tripId) async {
    final response = await _client
        .from(_table)
        .select()
        .eq('trip_id', tripId)
        .order('created_at');
    return response.map((e) => TripCollaborator.fromJson(e)).toList();
  }

  Future<void> updateCollaboratorRole(String id, String role) async {
    await _client.from(_table).update({'role': role}).eq('id', id);
  }

  Future<void> removeCollaborator(String id) async {
    // RLS turns a disallowed delete into "0 rows", not an error.
    final deleted = await _client.from(_table).delete().eq('id', id).select('id');
    if (deleted.isEmpty) {
      throw StateError('Collaborator $id could not be removed');
    }
  }

  /// Deletes the signed-in user's own membership of [tripId].
  Future<void> leaveTrip(String tripId) async {
    final userId = _client.auth.currentUser?.id;
    if (userId == null) throw StateError('Not authenticated');
    // RLS turns a disallowed delete into "0 rows", not an error.
    final deleted = await _client
        .from(_table)
        .delete()
        .eq('trip_id', tripId)
        .eq('user_id', userId)
        .select('id');
    if (deleted.isEmpty) {
      throw StateError('Could not leave trip $tripId');
    }
  }

  /// Gives the trip a new random invite code (server-generated, owner only)
  /// and returns it. The previous code stops working immediately.
  Future<String> rotateShareCode(String tripId) async {
    final code = await _client.rpc(
      'rotate_trip_share_code',
      params: {'p_trip_id': tripId},
    );
    if (code is String && code.isNotEmpty) return code;
    throw StateError('rotate_trip_share_code returned no code');
  }

  Future<TripInvitePreview?> findTripByShareCode(String code) async {
    final response = await _client.rpc(
      'trip_preview_by_share_code',
      params: {'p_share_code': normalizeShareCode(code)},
    );
    if (response is List && response.isNotEmpty) {
      return TripInvitePreview.fromJson(
        response.first as Map<String, dynamic>,
      );
    }
    if (response is Map<String, dynamic>) {
      return TripInvitePreview.fromJson(response);
    }
    return null;
  }

  Future<TripCollaborator> joinTripByShareCode(String code) async {
    final userId = _client.auth.currentUser?.id;
    if (userId == null) throw StateError('Not authenticated');
    final response = await _client.rpc(
      'join_trip_by_share_code',
      params: {'p_share_code': normalizeShareCode(code)},
    );
    if (response is Map<String, dynamic>) {
      return TripCollaborator.fromJson(response);
    }
    throw StateError('Could not join trip');
  }

  Future<Map<String, Profile>> getCollaboratorProfiles(
    List<TripCollaborator> collaborators,
  ) async {
    if (collaborators.isEmpty) return {};
    final userIds = collaborators.map((c) => c.userId).toList();
    final response = await _client
        .from('profiles')
        .select()
        .inFilter('id', userIds);
    final profiles = response.map((e) => Profile.fromJson(e)).toList();
    return {for (final p in profiles) p.id: p};
  }

  /// Codes are lowercase; people may type them with capitals, spaces or the
  /// dashes [formatShareCode] adds.
  static String normalizeShareCode(String raw) =>
      raw.toLowerCase().replaceAll(RegExp(r'[\s-]'), '');

  static final _codePattern = RegExp(r'^[a-z0-9]{6,32}$');

  /// Pulls an invite code out of what someone typed or pasted: the bare code,
  /// a `.../join/<code>` link, or the whole invite message. Returns null when
  /// nothing code-like is found.
  static String? parseShareCode(String input) {
    final text = input.trim();
    if (text.isEmpty) return null;

    String candidate = text;
    final link = RegExp(r'/join/([A-Za-z0-9-]+)').firstMatch(text);
    final labelled = RegExp(
      r'code:\s*([A-Za-z0-9]+(?:-[A-Za-z0-9]+)*)',
      caseSensitive: false,
    ).firstMatch(text);
    if (link != null) {
      candidate = link.group(1)!;
    } else if (labelled != null) {
      candidate = labelled.group(1)!;
    }

    final code = normalizeShareCode(candidate);
    return _codePattern.hasMatch(code) ? code : null;
  }

  /// Groups a 12-character code as `abcd-efgh-jkmn` for reading aloud or
  /// typing. Other lengths (older codes) are shown as they are.
  static String formatShareCode(String code) {
    if (code.length != 12) return code;
    return '${code.substring(0, 4)}-${code.substring(4, 8)}-${code.substring(8)}';
  }
}

final collaborationRepositoryProvider = Provider<CollaborationRepository>((
  ref,
) {
  return CollaborationRepository(ref.watch(supabaseClientProvider));
});
