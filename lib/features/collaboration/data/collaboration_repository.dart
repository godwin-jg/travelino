import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import 'package:travelino/core/services/supabase_service.dart';
import 'package:travelino/shared/models/profile.dart';
import 'package:travelino/shared/models/trip.dart';
import 'package:travelino/shared/models/trip_collaborator.dart';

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

  Future<TripCollaborator> addCollaborator(
    String tripId,
    String userId,
    String role,
  ) async {
    final data = {
      'trip_id': tripId,
      'user_id': userId,
      'role': role,
    };
    final response =
        await _client.from(_table).insert(data).select().single();
    return TripCollaborator.fromJson(response);
  }

  Future<void> updateCollaboratorRole(String id, String role) async {
    await _client.from(_table).update({'role': role}).eq('id', id);
  }

  Future<void> removeCollaborator(String id) async {
    await _client.from(_table).delete().eq('id', id);
  }

  Future<String> generateShareCode(String tripId) async {
    final code = const Uuid().v4().replaceAll('-', '').substring(0, 8);
    await _client.from('trips').update({
      'share_code': code,
      'updated_at': DateTime.now().toIso8601String(),
    }).eq('id', tripId);
    return code;
  }

  Future<Trip?> findTripByShareCode(String code) async {
    final response = await _client
        .from('trips')
        .select()
        .eq('share_code', code)
        .maybeSingle();
    if (response == null) return null;
    return Trip.fromJson(response);
  }

  Future<TripCollaborator> joinTrip(String tripId) async {
    final userId = _client.auth.currentUser?.id;
    if (userId == null) throw StateError('Not authenticated');
    return addCollaborator(tripId, userId, 'editor');
  }

  Future<Map<String, Profile>> getCollaboratorProfiles(
    List<TripCollaborator> collaborators,
  ) async {
    if (collaborators.isEmpty) return {};
    final userIds = collaborators.map((c) => c.userId).toList();
    final response =
        await _client.from('profiles').select().inFilter('id', userIds);
    final profiles = response.map((e) => Profile.fromJson(e)).toList();
    return {for (final p in profiles) p.id: p};
  }
}

final collaborationRepositoryProvider = Provider<CollaborationRepository>((ref) {
  return CollaborationRepository(ref.watch(supabaseClientProvider));
});
