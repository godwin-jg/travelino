/// A written review of a plan template, enriched with the reviewer's identity
/// and (if present) the star rating they gave the same plan. Backs the reviews
/// section on the plan detail screen.
class PlanReview {
  const PlanReview({
    required this.id,
    required this.templateId,
    required this.userId,
    required this.body,
    required this.createdAt,
    this.updatedAt,
    this.authorName,
    this.authorAvatarUrl,
    this.rating,
  });

  final String id;
  final String templateId;
  final String userId;
  final String body;
  final DateTime createdAt;
  final DateTime? updatedAt;
  final String? authorName;
  final String? authorAvatarUrl;
  final int? rating;

  String get name =>
      (authorName != null && authorName!.isNotEmpty) ? authorName! : 'Traveller';

  factory PlanReview.fromJson(Map<String, dynamic> json) {
    return PlanReview(
      id: json['id'] as String,
      templateId: json['template_id'] as String,
      userId: json['user_id'] as String,
      body: json['body'] as String? ?? '',
      createdAt: DateTime.parse(json['created_at'] as String).toLocal(),
      updatedAt: json['updated_at'] != null
          ? DateTime.tryParse(json['updated_at'] as String)?.toLocal()
          : null,
      authorName: json['author_name'] as String?,
      authorAvatarUrl: json['author_avatar'] as String?,
      rating: (json['rating'] as num?)?.toInt(),
    );
  }
}
