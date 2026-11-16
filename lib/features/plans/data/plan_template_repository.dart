import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:travelino/core/services/supabase_service.dart';
import 'package:travelino/features/plans/data/author_profile.dart';
import 'package:travelino/features/plans/data/plan_review.dart';
import 'package:travelino/features/plans/data/plan_template.dart';

/// A delete matched no row the caller may delete: the plan or review is
/// flagged or under moderation, which authors can't remove (that would wipe
/// its reports). [message] is user-facing.
class ContentUnderReviewException implements Exception {
  const ContentUnderReviewException([
    this.message =
        "This plan is under review and can't be deleted right now.",
  ]);

  final String message;

  @override
  String toString() => 'ContentUnderReviewException: $message';
}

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

  /// Searchable/sortable/paginated catalog of published plans for the discovery
  /// screen, via the `search_plan_templates` RPC. Each row is enriched with the
  /// author's name + avatar.
  Future<List<PlanTemplate>> searchTemplates({
    String? query,
    List<String>? tags,
    String? source,
    String sort = 'popular',
    double? lat,
    double? lng,
    int limit = 20,
    int offset = 0,
  }) async {
    final data = await _client.rpc('search_plan_templates', params: {
      'p_query': query,
      'p_tags': tags,
      'p_source': source,
      'p_sort': sort,
      'p_lat': lat,
      'p_lng': lng,
      'p_limit': limit,
      'p_offset': offset,
    });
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

  /// Publishes the caller's trip into the shared "Trending near you" carousel
  /// as a community template (idempotent per trip). Returns the template id.
  Future<String?> publishCommunityTemplate({
    required String tripId,
    required String title,
    String? summary,
    required String hubName,
    required double hubLat,
    required double hubLng,
    required String startLocationName,
    required double startLat,
    required double startLng,
    required String endLocationName,
    required double endLat,
    required double endLng,
    int? durationDays,
    double? distanceKm,
    String? currency,
    required List<String> tags,
    String? coverImageUrl,
    Map<String, dynamic>? aiItinerary,
    required List<Map<String, dynamic>> stops,
  }) async {
    final id = await _client.rpc('publish_community_template', params: {
      'p_trip_id': tripId,
      'p_title': title,
      'p_summary': summary,
      'p_hub_name': hubName,
      'p_hub_lat': hubLat,
      'p_hub_lng': hubLng,
      'p_start_location_name': startLocationName,
      'p_start_lat': startLat,
      'p_start_lng': startLng,
      'p_end_location_name': endLocationName,
      'p_end_lat': endLat,
      'p_end_lng': endLng,
      'p_duration_days': durationDays,
      'p_distance_km': distanceKm,
      'p_currency': currency,
      'p_tags': tags,
      'p_cover_image_url': coverImageUrl,
      'p_ai_itinerary': aiItinerary,
      'p_stops': stops,
    });
    return id as String?;
  }

  /// Reports a community template for review. Repeated distinct reports
  /// auto-hide the plan server-side.
  Future<void> reportTemplate(String templateId, {String? reason}) async {
    await _client.rpc('report_plan_template', params: {
      'p_template_id': templateId,
      'p_reason': reason,
    });
  }

  /// Reports AI-generated content that is not a `plan_templates` row — home
  /// teaser ideas, generated itineraries — for moderation, via the
  /// `report_ai_content` RPC. [kind] is `teaser` or `itinerary`; [subject]
  /// identifies it (city key / trip id); [content] is a snapshot of exactly
  /// what the user saw, since teasers and itineraries can change afterwards.
  Future<void> reportAiContent({
    required String kind,
    required String subject,
    required Map<String, dynamic> content,
    String? reason,
  }) async {
    await _client.rpc('report_ai_content', params: {
      'p_kind': kind,
      'p_subject': subject,
      'p_content': content,
      'p_reason': reason,
    });
  }

  /// Removes a community template the caller authored. RLS enforces that only
  /// the author of a live (published/draft) `community` row can delete it;
  /// a flagged or rejected plan can't be, and the delete then matches no row.
  /// Throws [ContentUnderReviewException] in that case. A plan that is
  /// already gone (double tap, stale screen) counts as deleted.
  Future<void> deleteMyTemplate(String templateId) async {
    final deleted = await _client
        .from('plan_templates')
        .delete()
        .eq('id', templateId)
        .select('id');
    if (deleted.isNotEmpty) return;
    // Authors can read their own rows in any status, so a row that is still
    // there was kept by the moderation rule.
    final remaining = await _client
        .from('plan_templates')
        .select('id')
        .eq('id', templateId)
        .maybeSingle();
    if (remaining != null) throw const ContentUnderReviewException();
  }

  // ── Ratings ────────────────────────────────────────────────
  /// Upserts the caller's 1-5 star rating for a plan. A trigger recomputes the
  /// plan's rating_avg/rating_count.
  Future<void> rateTemplate(String templateId, int rating) async {
    final uid = _client.auth.currentUser?.id;
    if (uid == null) return;
    await _client.from('plan_template_ratings').upsert({
      'template_id': templateId,
      'user_id': uid,
      'rating': rating,
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    });
  }

  /// The caller's own rating for a plan (1-5), or null if they haven't rated.
  Future<int?> myRating(String templateId) async {
    final uid = _client.auth.currentUser?.id;
    if (uid == null) return null;
    final row = await _client
        .from('plan_template_ratings')
        .select('rating')
        .eq('template_id', templateId)
        .eq('user_id', uid)
        .maybeSingle();
    return row?['rating'] as int?;
  }

  // ── Saves ("Want to go") ───────────────────────────────────
  /// Saves or unsaves a plan for the caller; returns the new saved state.
  Future<bool> toggleSave(String templateId, {required bool save}) async {
    final uid = _client.auth.currentUser?.id;
    if (uid == null) return false;
    if (save) {
      await _client.from('plan_template_saves').upsert({
        'template_id': templateId,
        'user_id': uid,
      });
    } else {
      await _client
          .from('plan_template_saves')
          .delete()
          .eq('template_id', templateId)
          .eq('user_id', uid);
    }
    return save;
  }

  /// IDs of all plans the caller has saved — for hydrating save toggles.
  Future<Set<String>> mySavedTemplateIds() async {
    final uid = _client.auth.currentUser?.id;
    if (uid == null) return {};
    final rows = await _client
        .from('plan_template_saves')
        .select('template_id')
        .eq('user_id', uid);
    return (rows as List)
        .map((e) => (e as Map)['template_id'] as String)
        .toSet();
  }

  /// The caller's saved plans ("Want to go"), newest first, author-enriched.
  Future<List<PlanTemplate>> mySavedTemplates({
    int limit = 50,
    int offset = 0,
  }) async {
    final data = await _client.rpc('my_saved_plan_templates', params: {
      'p_limit': limit,
      'p_offset': offset,
    });
    return (data as List)
        .map((e) => PlanTemplate.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  // ── Author profiles ────────────────────────────────────────
  /// Public profile + aggregate stats for a creator (/u/:id).
  Future<AuthorProfile?> authorProfile(String userId) async {
    final data =
        await _client.rpc('author_profile', params: {'p_user_id': userId});
    if (data == null) return null;
    return AuthorProfile.fromJson(data as Map<String, dynamic>);
  }

  /// A creator's published plans.
  Future<List<PlanTemplate>> authorTemplates(
    String userId, {
    int limit = 30,
    int offset = 0,
  }) async {
    final data = await _client.rpc('author_published_templates', params: {
      'p_user_id': userId,
      'p_limit': limit,
      'p_offset': offset,
    });
    return (data as List)
        .map((e) => PlanTemplate.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  // ── Follows ────────────────────────────────────────────────
  /// Follow or unfollow a creator. Returns the new following state.
  Future<bool> toggleFollow(String authorId, {required bool follow}) async {
    final uid = _client.auth.currentUser?.id;
    if (uid == null || uid == authorId) return false;
    if (follow) {
      await _client.from('plan_author_follows').upsert({
        'follower_id': uid,
        'author_id': authorId,
      });
    } else {
      await _client
          .from('plan_author_follows')
          .delete()
          .eq('follower_id', uid)
          .eq('author_id', authorId);
    }
    return follow;
  }

  /// Published plans by creators the caller follows, newest first.
  Future<List<PlanTemplate>> followingFeed({
    int limit = 30,
    int offset = 0,
  }) async {
    final data = await _client.rpc('following_feed', params: {
      'p_limit': limit,
      'p_offset': offset,
    });
    return (data as List)
        .map((e) => PlanTemplate.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  // ── Reviews ────────────────────────────────────────────────
  /// Visible reviews for a plan, newest first, with reviewer identity + their
  /// own star rating co-located.
  Future<List<PlanReview>> reviewsForTemplate(
    String templateId, {
    int limit = 30,
    int offset = 0,
  }) async {
    final data = await _client.rpc('reviews_for_template', params: {
      'p_template_id': templateId,
      'p_limit': limit,
      'p_offset': offset,
    });
    return (data as List)
        .map((e) => PlanReview.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// Writes (or rewrites) the caller's review for a plan. One review per user
  /// per plan — the unique (template_id, user_id) drives the upsert.
  Future<void> upsertReview(String templateId, String body) async {
    final uid = _client.auth.currentUser?.id;
    if (uid == null) return;
    await _client.from('plan_template_reviews').upsert({
      'template_id': templateId,
      'user_id': uid,
      'body': body.trim(),
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    }, onConflict: 'template_id,user_id');
  }

  /// The caller's own review for a plan, or null if they haven't written one.
  Future<PlanReview?> myReview(String templateId) async {
    final uid = _client.auth.currentUser?.id;
    if (uid == null) return null;
    final row = await _client
        .from('plan_template_reviews')
        .select()
        .eq('template_id', templateId)
        .eq('user_id', uid)
        .maybeSingle();
    if (row == null) return null;
    return PlanReview.fromJson(row);
  }

  /// Deletes the caller's review for a plan. RLS only lets authors delete a
  /// visible review; throws [ContentUnderReviewException] when nothing was
  /// deleted but the review still exists (it is flagged or removed). A
  /// review that is already gone counts as deleted.
  Future<void> deleteMyReview(String templateId) async {
    final uid = _client.auth.currentUser?.id;
    if (uid == null) return;
    final deleted = await _client
        .from('plan_template_reviews')
        .delete()
        .eq('template_id', templateId)
        .eq('user_id', uid)
        .select('id');
    if (deleted.isNotEmpty) return;
    // Authors always see their own reviews, whatever their status.
    final remaining = await _client
        .from('plan_template_reviews')
        .select('id')
        .eq('template_id', templateId)
        .eq('user_id', uid)
        .limit(1);
    if (remaining.isNotEmpty) {
      throw const ContentUnderReviewException(
        "This review is being moderated and can't be deleted right now.",
      );
    }
  }

  /// Reports a review. Repeated distinct reports auto-hide it server-side.
  Future<void> reportReview(String reviewId, {String? reason}) async {
    await _client.rpc('report_plan_review', params: {
      'p_review_id': reviewId,
      'p_reason': reason,
    });
  }
}

final planTemplateRepositoryProvider = Provider<PlanTemplateRepository>((ref) {
  return PlanTemplateRepository(ref.watch(supabaseClientProvider));
});
