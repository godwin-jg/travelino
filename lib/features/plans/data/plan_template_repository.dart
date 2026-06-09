import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:travelino/core/services/supabase_service.dart';
import 'package:travelino/features/plans/data/plan_template.dart';

class PlanTemplateRepository {
  PlanTemplateRepository(this._client);

  final SupabaseClient _client;

  /// Published templates ranked by distance from [lat]/[lng] (popularity
  /// fallback when location is null), via the `nearby_plan_templates` RPC.
  Future<List<PlanTemplate>> nearbyTemplates({
    double? lat,
    double? lng,
    int limit = 10,
  }) async {
    final data = await _client.rpc(
      'nearby_plan_templates',
      params: {'p_lat': lat, 'p_lng': lng, 'p_limit': limit},
    );

    return (data as List)
        .map((e) => PlanTemplate.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<PlanTemplate?> getTemplate(String id) async {
    final data = await _client
        .from('plan_templates')
        .select()
        .eq('id', id)
        .maybeSingle();
    if (data == null) return null;
    return PlanTemplate.fromJson(data);
  }
}

final planTemplateRepositoryProvider = Provider<PlanTemplateRepository>((ref) {
  return PlanTemplateRepository(ref.watch(supabaseClientProvider));
});
