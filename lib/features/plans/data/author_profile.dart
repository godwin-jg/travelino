/// Public profile of a plan author, with aggregate stats — backs the `/u/:id`
/// creator page.
class AuthorProfile {
  const AuthorProfile({
    required this.id,
    this.displayName,
    this.avatarUrl,
    this.planCount = 0,
    this.totalAdoptions = 0,
    this.avgRating,
    this.followerCount = 0,
    this.isFollowing = false,
  });

  final String id;
  final String? displayName;
  final String? avatarUrl;
  final int planCount;
  final int totalAdoptions;
  final double? avgRating;
  final int followerCount;
  final bool isFollowing;

  String get name =>
      (displayName != null && displayName!.isNotEmpty) ? displayName! : 'Traveller';

  factory AuthorProfile.fromJson(Map<String, dynamic> json) {
    return AuthorProfile(
      id: json['id'] as String,
      displayName: json['display_name'] as String?,
      avatarUrl: json['avatar_url'] as String?,
      planCount: json['plan_count'] as int? ?? 0,
      totalAdoptions: json['total_adoptions'] as int? ?? 0,
      avgRating: (json['avg_rating'] as num?)?.toDouble(),
      followerCount: json['follower_count'] as int? ?? 0,
      isFollowing: json['is_following'] as bool? ?? false,
    );
  }
}
