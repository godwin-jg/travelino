import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:travelino/core/services/location_service.dart';
import 'package:travelino/features/plans/data/author_profile.dart';
import 'package:travelino/features/plans/data/plan_adoption_service.dart';
import 'package:travelino/features/plans/data/plan_review.dart';
import 'package:travelino/features/plans/data/plan_template.dart';
import 'package:travelino/features/plans/data/plan_template_repository.dart';

typedef LatLngPair = ({double lat, double lng});

/// Best-effort current location for ranking nearby plans and showing city-based
/// teasers. Requests permission on first run (shows the system dialog once;
/// subsequent calls return the cached result without prompting). Returns null
/// on denial or GPS failure — callers fall back gracefully.
final userLocationProvider = FutureProvider<LatLngPair?>((ref) async {
  final service = ref.watch(locationServiceProvider);
  try {
    final granted = await service.requestLocationPermission();
    if (!granted) return null;
    final pos = await service.getCurrentLocation()
        .timeout(const Duration(seconds: 10));
    return (lat: pos.latitude, lng: pos.longitude);
  } catch (_) {
    return null;
  }
});

/// Curated plans for the home carousel, ranked by distance from the user (or
/// by popularity when location is unavailable).
final nearbyPlanTemplatesProvider =
    FutureProvider<List<PlanTemplate>>((ref) async {
  final location = await ref.watch(userLocationProvider.future);
  final repo = ref.watch(planTemplateRepositoryProvider);
  return repo.nearbyTemplates(
    lat: location?.lat,
    lng: location?.lng,
    limit: 10,
  );
});

/// A single template by id — used by the preview screen when opened via a deep
/// link (no template passed through navigation `extra`).
final planTemplateByIdProvider =
    FutureProvider.family<PlanTemplate?, String>((ref, id) async {
  return ref.watch(planTemplateRepositoryProvider).getTemplate(id);
});

// ---------------------------------------------------------------------------
// Discovery — searchable / sortable / paginated catalog of community plans
// ---------------------------------------------------------------------------

enum TemplateSort {
  popular,
  newest,
  nearby;

  String get rpcValue => switch (this) {
        TemplateSort.popular => 'popular',
        TemplateSort.newest => 'newest',
        TemplateSort.nearby => 'nearby',
      };

  String get label => switch (this) {
        TemplateSort.popular => 'Popular',
        TemplateSort.newest => 'Newest',
        TemplateSort.nearby => 'Nearby',
      };
}

/// Active filters for the discovery catalog.
class TemplateDiscoveryFilters {
  const TemplateDiscoveryFilters({
    this.query = '',
    this.sort = TemplateSort.popular,
    this.source,
    this.lat,
    this.lng,
    this.locationLabel,
  });

  final String query;
  final TemplateSort sort;
  final String? source;
  final double? lat;
  final double? lng;
  final String? locationLabel;

  TemplateDiscoveryFilters copyWith({
    String? query,
    TemplateSort? sort,
    String? source,
    double? lat,
    double? lng,
    String? locationLabel,
  }) {
    return TemplateDiscoveryFilters(
      query: query ?? this.query,
      sort: sort ?? this.sort,
      source: source ?? this.source,
      lat: lat ?? this.lat,
      lng: lng ?? this.lng,
      locationLabel: locationLabel ?? this.locationLabel,
    );
  }
}

enum DiscoveryStatus { loading, ready, error }

class PaginatedTemplatesState {
  const PaginatedTemplatesState({
    this.templates = const [],
    this.status = DiscoveryStatus.loading,
    this.isLoadingMore = false,
    this.hasMore = true,
    this.filters = const TemplateDiscoveryFilters(),
  });

  final List<PlanTemplate> templates;
  final DiscoveryStatus status;
  final bool isLoadingMore;
  final bool hasMore;
  final TemplateDiscoveryFilters filters;

  PaginatedTemplatesState copyWith({
    List<PlanTemplate>? templates,
    DiscoveryStatus? status,
    bool? isLoadingMore,
    bool? hasMore,
    TemplateDiscoveryFilters? filters,
  }) {
    return PaginatedTemplatesState(
      templates: templates ?? this.templates,
      status: status ?? this.status,
      isLoadingMore: isLoadingMore ?? this.isLoadingMore,
      hasMore: hasMore ?? this.hasMore,
      filters: filters ?? this.filters,
    );
  }
}

class PaginatedTemplatesNotifier
    extends StateNotifier<PaginatedTemplatesState> {
  PaginatedTemplatesNotifier(this._repo)
      : super(const PaginatedTemplatesState()) {
    loadInitial();
  }

  final PlanTemplateRepository _repo;
  static const int _pageSize = 20;

  /// When the user is searching, relevance ranking is most useful; otherwise
  /// honour the chosen sort chip.
  String _effectiveSort(TemplateDiscoveryFilters f) =>
      f.query.trim().isNotEmpty ? 'relevance' : f.sort.rpcValue;

  Future<void> loadInitial() async {
    state = state.copyWith(status: DiscoveryStatus.loading);
    final f = state.filters;
    try {
      final page = await _repo.searchTemplates(
        query: f.query,
        source: f.source,
        sort: _effectiveSort(f),
        lat: f.lat,
        lng: f.lng,
        limit: _pageSize,
        offset: 0,
      );
      state = state.copyWith(
        templates: page,
        status: DiscoveryStatus.ready,
        hasMore: page.length == _pageSize,
      );
    } catch (_) {
      state = state.copyWith(
        status: DiscoveryStatus.error,
        hasMore: false,
      );
    }
  }

  Future<void> loadMore() async {
    if (state.isLoadingMore ||
        !state.hasMore ||
        state.status != DiscoveryStatus.ready) {
      return;
    }
    state = state.copyWith(isLoadingMore: true);
    final f = state.filters;
    try {
      final page = await _repo.searchTemplates(
        query: f.query,
        source: f.source,
        sort: _effectiveSort(f),
        lat: f.lat,
        lng: f.lng,
        limit: _pageSize,
        offset: state.templates.length,
      );
      state = state.copyWith(
        templates: [...state.templates, ...page],
        isLoadingMore: false,
        hasMore: page.length == _pageSize,
      );
    } catch (_) {
      state = state.copyWith(isLoadingMore: false);
    }
  }

  /// Replaces the active filters and reloads from the first page.
  void setFilters(TemplateDiscoveryFilters filters) {
    state = state.copyWith(filters: filters);
    loadInitial();
  }
}

final paginatedTemplatesProvider = StateNotifierProvider.autoDispose<
    PaginatedTemplatesNotifier, PaginatedTemplatesState>((ref) {
  return PaginatedTemplatesNotifier(ref.watch(planTemplateRepositoryProvider));
});

// ---------------------------------------------------------------------------
// Social — ratings + saves ("Want to go")
// ---------------------------------------------------------------------------

/// IDs of every plan the current user has saved. Save toggles invalidate this.
/// Watches identity so it refetches (not serves a stale user's saves) on
/// sign in/out/account switch.
final mySavedTemplateIdsProvider = FutureProvider<Set<String>>((ref) {
  ref.watch(supabaseUserIdProvider);
  return ref.watch(planTemplateRepositoryProvider).mySavedTemplateIds();
});

/// The current user's own star rating for a plan (null if unrated).
final myTemplateRatingProvider =
    FutureProvider.family<int?, String>((ref, templateId) {
  ref.watch(supabaseUserIdProvider);
  return ref.watch(planTemplateRepositoryProvider).myRating(templateId);
});

/// The current user's saved plans ("Want to go" screen).
final mySavedTemplatesProvider = FutureProvider<List<PlanTemplate>>((ref) {
  // Re-fetch when the saved set changes.
  ref.watch(mySavedTemplateIdsProvider);
  return ref.watch(planTemplateRepositoryProvider).mySavedTemplates();
});

// ---------------------------------------------------------------------------
// Author profiles (/u/:id)
// ---------------------------------------------------------------------------

final authorProfileProvider =
    FutureProvider.family<AuthorProfile?, String>((ref, userId) {
  // Identity-dependent: `is_following` reflects the caller.
  ref.watch(supabaseUserIdProvider);
  return ref.watch(planTemplateRepositoryProvider).authorProfile(userId);
});

final authorTemplatesProvider =
    FutureProvider.family<List<PlanTemplate>, String>((ref, userId) {
  return ref.watch(planTemplateRepositoryProvider).authorTemplates(userId);
});

/// Published plans by creators the current user follows ("Following" feed).
final followingFeedProvider = FutureProvider<List<PlanTemplate>>((ref) {
  ref.watch(supabaseUserIdProvider);
  return ref.watch(planTemplateRepositoryProvider).followingFeed();
});

// ---------------------------------------------------------------------------
// Reviews
// ---------------------------------------------------------------------------

/// Visible reviews for a plan, newest first.
final reviewsForTemplateProvider =
    FutureProvider.family<List<PlanReview>, String>((ref, templateId) {
  return ref.watch(planTemplateRepositoryProvider).reviewsForTemplate(templateId);
});

/// The current user's own review for a plan (null if none).
final myReviewProvider =
    FutureProvider.family<PlanReview?, String>((ref, templateId) {
  ref.watch(supabaseUserIdProvider);
  return ref.watch(planTemplateRepositoryProvider).myReview(templateId);
});
